import AppKit
import Combine
import CryptoKit
import KeylaneCore
import SwiftUI

/// One visit to one signed command. Native controls only send typed input to
/// the revision they represent, never JavaScript or an arbitrary host action.
@MainActor
final class MacOSLauncherExtensionPage: ObservableObject {
    private typealias Snapshot = MacOSReviewedViewSession.Detail
    private typealias Event = MacOSReviewedViewSession.Event

    @Published private var frame: Frame?
    @Published private var failed = false
    @Published private var rememberConfirmation = false
    typealias FieldValue = MacOSReviewedViewSession.FieldValue
    @Published private var draft: [String: FieldValue] = [:]
    @Published private var picking: Snapshot.Action?
    private enum FieldEventKind { case edit, blur, focus }
    private var fieldEvents: [(id: String, value: FieldValue, kind: FieldEventKind)] = []
    @Published private var focusedFormField: String?
    @Published private var formPickerOpen = false
    @Published private var formPickerDismissal = 0
    @Published private var formErrorRevealRequest = 0
    @Published private var submitID: String?
    @Published private var sentFormRevision: Int?
    private var externalSelection = MacOSReviewedFileSelection()
    private var reviewedBrowser = MacOSReviewedBrowserSession()
    private var safariConsent: MacOSLauncherSafariConsent?
    private var safariReady = false
    private var reviewedWindows = SystemNavigation.ReviewedWindowScope()
    private var windowQueryTarget: NSRunningApplication?
    private var fileSelection = MacOSReviewedFileSelection()
    @Published private var selectedFiles: [String: [String]] = [:]
    private var desktopSheet: (id: UUID, window: NSWindow)?
    private var chooser: (panel: NSOpenPanel, field: String)?
    private var formEditTask: Task<Void, Never>?
    @Published private var list: ListState?
    private var savedLists: [Int: ListState] = [:]
    private var artwork: MacOSReviewedViewSession.ArtworkAccess?
    private let images = ExtensionPageImageCache()
    private var listQueryTask: Task<Void, Never>?

    private struct ListState {
        var id: Int
        var query = ""
        var controlledQuery: String?
        var sections: [SnapshotSection] = []
        var rowIDs: [String] = []
        var selected: String?
        var currentDropdown: String?
        var queuedQuery: String?
        var queuedDropdown: String?
        var queuedDropdownQuery: String?
        var queuedMore = false
        var selectionPending = false
        var lastPaginationEnd: String?
        var paginationStartCount: Int?
    }
    private typealias List = MacOSReviewedViewSession.ListSnapshot
    private typealias SnapshotSection = List.Section
    private struct Frame {
        let detail: Snapshot
        let revision: Int
        let id: UUID
        let mailbox: MacOSReviewedViewSession.Mailbox
    }

    private let installation: RaycastStoreInstallation
    private let command: RaycastExtensionManifest.Command
    private let backend: RaycastStoreInstallCoordinator
    private let makeAIRequest: ((AIToolApprovalBroker) -> AIReviewedExtensionRequest?)?
    private let aiApproval = AIToolApprovalBroker()
    private var aiRequest: AIReviewedExtensionRequest?
    private weak var delegate: Delegate?
    private var visit: UUID?
    private var pendingSearch: (id: String, query: String)?
    private var searchTask: Task<Void, Never>?
    private var invocation = MacOSReviewedCommandLifecycle.Input()
    private var arguments: [String: String] = [:]
    private var parent: PageID = .root

    init(installation: RaycastStoreInstallation, command: RaycastExtensionManifest.Command,
         backend: RaycastStoreInstallCoordinator, delegate: Delegate,
         makeAIRequest: ((AIToolApprovalBroker) -> AIReviewedExtensionRequest?)? = nil) {
        self.installation = installation
        self.command = command
        self.backend = backend
        self.delegate = delegate
        self.makeAIRequest = makeAIRequest
    }

    private var id: PageID {
        .init(rawValue: "extension-view:" + installation.id.uuidString + ":" + command.id)
    }

    func open(origin: LauncherCommandOrigin, arguments: [String: String] = [:]) {
        guard let model = delegate?.model, model.pageID != id else { return }
        invocation = MacOSExtensionInvocation.input
        self.arguments = arguments
        parent = model.pageID
        model.openPage(id, origin: origin)
    }

    var page: LauncherPage {
        var result = LauncherPage(id: id, placeholder: "")
        result.badge = (command.title, "puzzlepiece.extension")
        result.contentPlacement = .underChrome
        result.content = { AnyView(Content(state: self, approval: self.aiApproval)) }
        result.headerInput = .backOnly
        result.searchInput = {
            guard self.aiApproval.pending == nil, self.frame?.detail.confirmation == nil, let list = self.frame?.detail.list else { return nil }
            return .init(text: Binding(get: { self.list?.query ?? "" }, set: { self.changeQuery($0) }),
                         placeholder: list.placeholder ?? "搜索…")
        }
        result.typeFilterVisible = { self.aiApproval.pending == nil && self.frame?.detail.confirmation == nil && self.frame?.detail.list?.dropdown?.options.isEmpty == false }
        result.typeFilter = { AnyView(self.dropdown(open: $0)) }
        result.move = { self.move($0) }
        result.moveHorizontal = { self.move($0, vertical: false) }
        result.navigateWhileTyping = true
        result.actionSelectionID = { self.list?.selected }
        result.back = { self.back() }
        result.dismissTransientUI = { self.dismissTransientUI() }
        result.parent = .root
        result.leave = {
            self.aiRequest?.retire()
            self.aiRequest = nil
            self.searchTask?.cancel()
            self.searchTask = nil
            self.pendingSearch = nil
            self.listQueryTask?.cancel()
            self.listQueryTask = nil
            self.list = nil
            self.savedLists.removeAll()
            self.artwork = nil
            self.images.reset()
            self.clearForm()
            self.visit = nil
            self.arguments = [:]
            self.reviewedWindows.retire()
            self.reviewedWindows = .init()
            self.windowQueryTarget = nil
            self.retireReviewedBrowser()
            self.frame = nil
        }
        result.badgeTitle = { self.frame?.detail.navigationTitle ?? self.command.title }
        result.updates = objectWillChange.merge(with: aiApproval.objectWillChange).map { _ in () }.eraseToAnyPublisher()
        result.actionShortcutsEnabled = true
        result.actionSnapshot = { self.actionSnapshot() }
        result.returnBindings.primary = .plain
        result.textInputOwnsPlainReturn = { self.focusedTextKind != nil || self.formPickerOpen }
        result.returnBindings.alternates[.command] = .init { self.leafActions.dropFirst().first?.id ?? "" }
        result.startSession = { self.start($0) }
        return result
    }

    private var leafActions: [LauncherAction] { actions.filter { $0.submenu == nil } }
    private var focusedTextKind: MacOSReviewedViewSession.FormSnapshot.Field.Kind? {
        guard aiApproval.pending == nil, picking == nil, let detail = frame?.detail, detail.confirmation == nil,
              let kind = detail.form?.fields.first(where: { $0.id == focusedFormField })?.kind else { return nil }
        switch kind {
        case .text, .password, .area: return kind
        default: return nil
        }
    }

    private func actionSnapshot() -> LauncherPage.ActionSnapshot {
        if aiApproval.pending == nil, picking == nil, let frame, let confirmation = frame.detail.confirmation {
            return .init(primary: confirmationAction(confirmation, frame: frame))
        }
        let items = actions
        let primary = items.first(where: { $0.submenu == nil })
            ?? LauncherAction(id: "extension-unavailable", title: "操作", icon: "circle", enabled: false)
        return .init(primary: primary, items: items)
    }

    private func confirmationAction(_ confirmation: Snapshot.Confirmation, frame: Frame) -> LauncherAction {
        LauncherAction(id: "extension-confirm:r\(frame.revision)", title: confirmation.acceptTitle,
            icon: "checkmark", destructive: confirmation.destructive == true, perform: { [weak self] in
                guard let self, self.aiApproval.pending == nil, self.picking == nil else { return }
                self.answerConfirmation(true, frame: frame)
            })
    }

    private func start(_ owner: LauncherPageSession) {
        failed = false
        frame = nil
        let id = UUID()
        visit = id
        reviewedWindows = .init()
        windowQueryTarget = delegate?.previousApplication
        aiRequest?.retire()
        aiRequest = makeAIRequest?(aiApproval)
        let mailbox = MacOSReviewedViewSession.Mailbox()
        let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox, isActive: { [weak self] in
            guard let self, let delegate = self.delegate else { return false }
            return self.visit == id && delegate.model.pageID == self.id && delegate.window?.isVisible == true
        }, artwork: { [weak self] artwork in self?.artwork = artwork },
           prepareSQLite: { [weak self] token in self?.fileSelection.prepareSQLite(token: token) },
           isSQLiteSelectionCurrent: { [weak self] token in
               guard let self, self.visit == id, self.delegate?.window?.isVisible == true,
                     self.delegate?.model.pageID == self.id else { return false }
               return self.fileSelection.resolve(token: token) != nil
           },
           prepareFileRead: { [weak self] token in
               self?.fileSelection.prepareRead(token: token) ?? self?.externalSelection.prepareRead(token: token)
           },
           resolveFile: { [weak self] token in self?.resolveDesktopFile(token) },
           desktop: { [weak self] action, url, current in self?.performDesktop(action, url: url, current: current) },
           desktopInteraction: { [weak self] action, current in
               await self?.performDesktopInteraction(action, current: current)
           },
           desktopQuery: { [weak self] query, url in self?.desktopQuery(query, url: url) }, aiAsk: aiRequest?.bridge) { [weak self] detail, revision in
            guard let self else { return }
            let frame = Frame(detail: detail, revision: revision, id: id, mailbox: mailbox)
            self.receive(frame)
            if let pending = self.pendingSearch, self.searchTask == nil { self.flushSearch(pending) }
        }
        let input = invocation
        let arguments = self.arguments
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await MacOSReviewedViewSession.$presentation.withValue(presentation) {
                    try await MacOSExtensionInvocation.run(self.backend, installation: self.installation, commandID: self.command.id, arguments: arguments, input: input)
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.visit == id else { return }
                self.frame = nil
                self.list = nil
                self.images.reset()
                self.clearForm()
                self.failed = true
            }
        }
        // A signed effect can synchronously hide the Launcher while holding
        // its lease. Retire UI state immediately, then cancel outside that commit.
        owner.onEnd { Task { @MainActor in task.cancel() } }
    }

    private func dismissTransientUI() -> Bool {
        if formPickerOpen {
            formPickerOpen = false
            formPickerDismissal &+= 1
            return true
        }
        if aiApproval.pending != nil { aiApproval.cancel(); return true }
        if picking != nil { picking = nil; return true }
        if let frame, frame.detail.confirmation != nil {
            answerConfirmation(false, frame: frame, persist: false)
            return true
        }
        return false
    }

    private func back() {
        if dismissTransientUI() { return }
        if let frame, (frame.detail.depth ?? 0) > 0 {
            send(.back, frame: frame)
            return
        }
        guard let model = delegate?.model else { return }
        model.pageID = parent == id || model.launcherModules?.page(parent) == nil ? .root : parent
    }

    private func send(_ event: Event, frame: Frame) {
        guard aiApproval.pending == nil, visit == frame.id, self.frame?.revision == frame.revision else { return }
        frame.mailbox.submit(.action(event), revision: frame.revision)
    }

    private var confirmationPreference: String { "extensions.confirmations." + installation.id.uuidString }
    private func confirmationKey(_ confirmation: Snapshot.Confirmation) -> String? {
        guard confirmation.rememberUserChoice == true,
              let payload = try? JSONEncoder().encode([
                command.id, String(installation.generation), confirmation.title, confirmation.message ?? "", confirmation.acceptTitle,
                confirmation.cancelTitle ?? "", confirmation.destructive == true ? "destructive" : "regular",
            ]) else { return nil }
        return SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    }

    private func answerConfirmation(_ accepted: Bool, frame: Frame, persist: Bool = true) {
        guard visit == frame.id, self.frame?.revision == frame.revision,
              let confirmation = frame.detail.confirmation,
              frame.mailbox.submit(.action(accepted ? .confirm : .dismiss), revision: frame.revision) else { return }
        guard persist, rememberConfirmation, let key = confirmationKey(confirmation) else { return }
        var values = UserDefaults.standard.dictionary(forKey: confirmationPreference) as? [String: Bool] ?? [:]
        if values.count >= 64, values[key] == nil { values.removeValue(forKey: values.keys.sorted().first ?? "") }
        values[key] = accepted
        UserDefaults.standard.set(values, forKey: confirmationPreference)
    }

    private var actions: [LauncherAction] {
        guard aiApproval.pending == nil, picking == nil, !formPickerOpen,
              let frame, frame.detail.confirmation == nil else { return [] }
        if let snapshot = frame.detail.list {
            guard let list, snapshot.selectedID == list.selected, !list.selectionPending, list.queuedQuery == nil,
                  list.queuedDropdown == nil else { return [] }
        }
        return frame.detail.actions.map { action($0, frame: frame) }
    }

    private func search(id: String, query: String, visit idAtRender: UUID) {
        guard visit == idAtRender, query.utf8.count <= 256 else { return }
        pendingSearch = (id, query)
        searchTask?.cancel()
        searchTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            guard let self, self.visit == idAtRender else { return }
            self.searchTask = nil
            if let pending = self.pendingSearch { self.flushSearch(pending) }
        }
    }

    private func flushSearch(_ pending: (id: String, query: String)) {
        guard let frame, frame.detail.confirmation == nil else { pendingSearch = nil; return }
        func contains(_ action: Snapshot.Action) -> Bool {
            (action.id == pending.id && action.searchable == true) || action.children?.contains(where: contains) == true
        }
        guard frame.detail.actions.contains(where: contains) else { pendingSearch = nil; return }
        if frame.mailbox.submit(.action(.search(pending.id, query: pending.query)), revision: frame.revision) {
            pendingSearch = nil
        }
    }

    private func action(_ descriptor: Snapshot.Action, frame: Frame) -> LauncherAction {
        let submenu = descriptor.children.map { children in
            LauncherAction.Submenu(title: descriptor.title, items: children.map { action($0, frame: frame) },
                search: descriptor.searchable == true ? { self.search(id: descriptor.id, query: $0, visit: frame.id) } : nil)
        }
        return LauncherAction(id: "extension-action:" + descriptor.id + (submenu == nil ? ":r\(frame.revision)" : ""), title: descriptor.title,
            icon: submenu == nil ? "arrow.turn.down.left" : "list.bullet",
            shortcut: descriptor.shortcut.flatMap(Self.keyboardShortcut), submenu: submenu, group: descriptor.group ?? 0,
            enabled: descriptor.submitsForm != true || self.canQueueFormSubmission(frame),
            destructive: descriptor.style == .destructive, perform: {
                guard self.aiApproval.pending == nil, self.picking == nil, !self.formPickerOpen, self.visit == frame.id,
                      self.frame?.revision == frame.revision, self.actionsReady(frame) else { return }
                if descriptor.submitsForm == true {
                    guard self.canQueueFormSubmission(frame) else { return }
                    self.submitID = descriptor.id
                    self.formEditTask?.cancel()
                    self.formEditTask = nil
                    self.flushForm()
                } else if descriptor.date != nil { self.picking = descriptor }
                else { self.send(.action(descriptor.id), frame: frame) }
            })
    }

    private static func keyboardShortcut(_ value: Snapshot.Action.Shortcut) -> KeyboardShortcut? {
        let special: [String: KeyEquivalent] = [
            "return": .return, "enter": .return, "escape": .escape, "delete": .delete,
            "deleteForward": .deleteForward, "tab": .tab, "space": .space,
            "arrowUp": .upArrow, "arrowDown": .downArrow, "arrowLeft": .leftArrow, "arrowRight": .rightArrow,
            "pageUp": .pageUp, "pageDown": .pageDown, "home": .home, "end": .end
        ]
        guard let key = special[value.key] ?? (value.key.count == 1 ? value.key.first.map { KeyEquivalent($0) } : nil) else { return nil }
        let modifiers: [String: EventModifiers] = ["cmd": .command, "ctrl": .control, "opt": .option, "shift": .shift]
        return .init(key, modifiers: value.modifiers.reduce(into: []) { if let modifier = modifiers[$1] { $0.insert(modifier) } })
    }

    private func actionsReady(_ frame: Frame) -> Bool {
        guard let snapshot = frame.detail.list else { return true }
        guard let list else { return false }
        return snapshot.selectedID == list.selected && !list.selectionPending && list.queuedQuery == nil && list.queuedDropdown == nil
    }

    private func receive(_ newFrame: Frame) {
        let current = frame
        let pageID = newFrame.detail.pageID
        if pageID != current?.detail.pageID {
            retireReviewedBrowser()
            reviewedWindows.retire()
            reviewedWindows = .init()
            clearForm()
            listQueryTask?.cancel()
            listQueryTask = nil
            if var previous = list {
                previous.queuedQuery = nil
                previous.queuedDropdown = nil
                previous.queuedDropdownQuery = nil
                previous.queuedMore = false
                previous.paginationStartCount = nil
                previous.selectionPending = false
                savedLists[previous.id] = previous
            }
            // IDs are monotonic on push; a returned-to page keeps its query.
            if let pageID, (newFrame.detail.depth ?? 0) < (current?.detail.depth ?? 0) {
                savedLists = savedLists.filter { $0.key <= pageID }
            }
        }
        if current?.detail.confirmation != newFrame.detail.confirmation { rememberConfirmation = false }
        frame = newFrame
        if pageID == current?.detail.pageID, let submitted = sentFormRevision,
           submitted == current?.revision, newFrame.revision != submitted,
           newFrame.detail.confirmation == nil,
           newFrame.detail.form?.fields.contains(where: { $0.input && $0.error != nil }) == true {
            formErrorRevealRequest &+= 1
        }
        if let confirmation = newFrame.detail.confirmation, let key = confirmationKey(confirmation),
           let choice = UserDefaults.standard.dictionary(forKey: confirmationPreference)?[key] as? Bool,
           newFrame.mailbox.submit(.action(.rememberedChoice(choice)), revision: newFrame.revision) { return }
        if let date = picking {
            func contains(_ action: Snapshot.Action) -> Bool {
                action == date || action.children?.contains(where: contains) == true
            }
            if !newFrame.detail.actions.contains(where: contains) { picking = nil }
        }
        if let form = newFrame.detail.form {
            let previousFields = Dictionary(uniqueKeysWithValues: (current?.detail.form?.fields ?? []).map { ($0.id, $0) })
            let resets = Set(form.fields.filter { field in
                guard let request = field.resetRequest else { return false }
                return pageID != current?.detail.pageID || (previousFields[field.id]?.resetRequest ?? 0) < request
            }.map(\.id))
            let fields = Set(form.fields.filter { field in
                guard let options = field.filePicker, !resets.contains(field.id) else { return false }
                return previousFields[field.id]?.filePicker == options
            }.map(\.id))
            if let chooser, !fields.contains(chooser.field) || newFrame.detail.confirmation != nil {
                self.chooser = nil
                chooser.panel.cancel(nil)
            }
            fileSelection.retainFields(fields)
            let invalid = Set(form.fields.filter { $0.kind == .file && !fields.contains($0.id) }.map(\.id))
            fieldEvents.removeAll { invalid.contains($0.id) || resets.contains($0.id) }
            let names = selectedFiles.filter { fields.contains($0.key) }
            if names != selectedFiles { selectedFiles = names }
            draft = Dictionary(uniqueKeysWithValues: form.fields.filter(\.input).map { field in
                if resets.contains(field.id) { return (field.id, field.initial) }
                let existing = draft[field.id]
                let isPending = fieldEvents.contains { $0.id == field.id && $0.kind == .edit }
                return (field.id, (field.kind == .password || (field.filePicker != nil && fields.contains(field.id)) || (isPending && field.kind != .file)) ? existing ?? field.initial : field.initial)
            })
            flushForm()
        } else if current?.detail.form != nil { clearForm() }
        guard let snapshot = newFrame.detail.list, let pageID else { list = nil; return }
        var next = (list?.id == pageID ? list : savedLists.removeValue(forKey: pageID)) ?? ListState(id: pageID)
        if next.controlledQuery != snapshot.searchText {
            next.controlledQuery = snapshot.searchText
            if let requested = snapshot.searchText, next.queuedQuery == nil { next.query = requested }
        }
        if current?.detail.list?.sections != snapshot.sections || current?.detail.list?.filtering != snapshot.filtering ||
            current?.detail.pageID != pageID || next.query != list?.query {
            filter(snapshot, state: &next)
        }
        let requested = current?.detail.pageID == pageID && current?.detail.list?.requestedSelection != snapshot.requestedSelection
            ? snapshot.requestedSelection : nil
        if let requested, next.rowIDs.contains(requested) { next.selected = requested }
        if !next.selectionPending || !next.rowIDs.contains(next.selected ?? "") {
            next.selected = snapshot.selectedID.flatMap { next.rowIDs.contains($0) ? $0 : nil } ?? next.rowIDs.first
        }
        if next.currentDropdown == nil || next.queuedDropdown == nil { next.currentDropdown = snapshot.dropdown?.value }
        if !snapshot.hasMore || next.paginationStartCount != next.rowIDs.count { next.paginationStartCount = nil }
        list = next
        flushList()
    }

    private func filter(_ snapshot: List, state: inout ListState) {
        state.sections = snapshot.matchingSections(state.query)
        state.rowIDs = state.sections.flatMap { $0.rows.map(\.id) }
    }

    private func changeQuery(_ query: String) {
        guard let frame, let snapshot = frame.detail.list, var next = list, query != next.query,
              query.utf8.count <= 256 else { return }
        next.query = query
        next.lastPaginationEnd = nil
        next.paginationStartCount = nil
        next.queuedMore = false
        filter(snapshot, state: &next)
        if !next.rowIDs.contains(next.selected ?? "") { next.selected = next.rowIDs.first }
        next.selectionPending = next.selected != snapshot.selectedID
        if snapshot.observesQuery {
            next.queuedQuery = query
            listQueryTask?.cancel()
            listQueryTask = nil
            if snapshot.throttle == true {
                listQueryTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
                    guard let self, self.visit == frame.id else { return }
                    self.listQueryTask = nil
                    self.flushList()
                }
            }
        }
        list = next
        flushList()
    }

    private func select(_ id: String) {
        guard var next = list, next.rowIDs.contains(id), next.selected != id else { return }
        next.selected = id
        next.selectionPending = true
        list = next
        flushList()
    }

    private let gridInsets: [String: CGFloat] = ["zero": 0, "sm": 4, "md": 8, "lg": 16]

    private func gridSections(_ list: ListState) -> [ResultGridSection<List.Row>] {
        list.sections.enumerated().map { index, section in
            .init(id: String(index), title: section.title ?? "", items: section.rows, columns: section.grid?.columns,
                  inset: section.grid.flatMap { gridInsets[$0.inset] }, aspectRatio: section.grid.map { CGFloat($0.aspectRatio) })
        }
    }

    private func gridSelection(_ list: ListState, sections: [ResultGridSection<List.Row>]) -> ResultGridSelection<String>? {
        guard let row = list.selected, let section = sections.first(where: { $0.items.contains { $0.id == row } }) else { return nil }
        return .init(sectionID: section.id, itemID: row)
    }

    private func move(_ delta: Int, vertical: Bool = true) {
        guard frame?.detail.confirmation == nil, let list,
              let id = list.selected, let i = list.rowIDs.firstIndex(of: id) else { return }
        if let grid = frame?.detail.list?.grid {
            let sections = gridSections(list)
            if let selection = gridSelection(list, sections: sections) {
                let target = selection.moving(delta, vertical: vertical, columns: grid.columns, in: sections)
                if target != selection { select(target.itemID) }
                else if delta > 0, i == list.rowIDs.count - 1 { loadMore(endingAt: id) }
            }
            return
        }
        guard vertical else { return }
        let index = NavigationBounds.move(i, by: delta, count: list.rowIDs.count)
        if index != i { select(list.rowIDs[index]) }
        if i == list.rowIDs.count - 1, delta > 0 { loadMore(endingAt: id) }
    }

    private func loadMore(endingAt id: String) {
        guard let frame, frame.detail.list?.hasMore == true, var next = list,
              next.rowIDs.last == id, next.lastPaginationEnd != id else { return }
        next.queuedMore = true
        list = next
        flushList()
    }

    private func flushList() {
        guard let frame, frame.detail.confirmation == nil, let snapshot = frame.detail.list, var next = list else { return }
        let event: Event
        if let option = next.queuedDropdown {
            guard snapshot.dropdown?.options.contains(where: { $0.value == option }) == true else {
                next.queuedDropdown = nil; list = next; return
            }
            event = .listDropdown(option)
            next.queuedDropdown = nil
        } else if let query = next.queuedQuery {
            guard listQueryTask == nil else { return }
            event = .listQuery(query)
            next.queuedQuery = nil
        } else if let query = next.queuedDropdownQuery, snapshot.dropdown?.observesQuery == true {
            event = .listDropdownQuery(query)
            next.queuedDropdownQuery = nil
        } else if next.selected != snapshot.selectedID {
            event = .listSelect(next.selected)
            // Keep the optimistic selection until the guest acknowledges it.
            next.selectionPending = true
        } else if next.queuedMore, snapshot.hasMore, frame.detail.isLoading != true,
                  let last = next.rowIDs.last, next.lastPaginationEnd != last {
            event = .listMore
            next.lastPaginationEnd = last
            next.paginationStartCount = next.rowIDs.count
            next.queuedMore = false
        } else {
            if next.selectionPending { next.selectionPending = false; list = next }
            return
        }
        if frame.mailbox.submit(.action(event), revision: frame.revision) { list = next }
    }

    @ViewBuilder private func dropdown(open: Binding<Bool>) -> some View {
        if let dropdown = frame?.detail.list?.dropdown {
            let options = dropdown.sections.flatMap { section in
                section.options.map { option in
                    ResultFilterOption(id: option.value, title: option.title,
                        symbol: ExtensionPageIcon.symbol(option.icon?.source) ?? "line.3.horizontal.decrease",
                        keywords: section.title.map { [$0] } ?? [],
                        sectionTitle: section.title)
                }
            }
            ResultTypeFilter(selection: Binding(get: { self.list?.currentDropdown ?? "" }, set: { value in
                guard var next = self.list, value != next.currentDropdown else { return }
                next.queuedDropdown = value
                next.currentDropdown = value
                next.lastPaginationEnd = nil
                next.paginationStartCount = nil
                next.queuedMore = false
                self.list = next
                self.flushList()
            }), options: options, open: open, navigation: delegate?.model.navigation ?? "arrows",
            searchPlaceholder: dropdown.placeholder ?? "搜索选项…", shortcut: "p",
            filtersLocally: dropdown.filtering != false, showsProgress: dropdown.isLoading == true,
            onQueryChanged: { query in
                guard dropdown.observesQuery == true, query.utf8.count <= 256, var next = self.list else { return }
                next.queuedDropdownQuery = query
                self.list = next
                self.flushList()
            })
            .help(dropdown.tooltip ?? "筛选")
        }
    }

    private func openLink(_ target: String, frame: Frame) -> Bool {
        guard visit == frame.id, self.frame?.revision == frame.revision, self.frame?.detail.confirmation == nil,
              actionsReady(frame), delegate?.window?.isVisible == true, let url = artwork?.link(target) else { return false }
        NSWorkspace.shared.open(url)
        return true
    }

    private func clearForm() {
        dismissDesktopSheet()
        formEditTask?.cancel()
        formEditTask = nil
        if let chooser {
            self.chooser = nil
            chooser.panel.cancel(nil)
        }
        if let visit { FilePreview.shared.dismiss(owner: .extensionActivation(visit)) }
        if let visit { FileActionsWindow.shared.dismiss(owner: .extensionActivation(visit)) }
        externalSelection.retire()
        externalSelection = MacOSReviewedFileSelection()
        fileSelection.retire()
        fileSelection = MacOSReviewedFileSelection()
        selectedFiles.removeAll()
        draft.removeAll()
        fieldEvents.removeAll()
        submitID = nil
        sentFormRevision = nil
        focusedFormField = nil
        formPickerOpen = false
        picking = nil
    }

    private func resolveDesktopFile(_ token: String) -> URL? {
        fileSelection.resolve(token: token) ?? externalSelection.resolve(token: token)
    }

    private func desktopQuery(_ query: MacOSReviewedDesktopAction.Query, url: URL?) -> Data? {
        guard let delegate, delegate.window?.isVisible == true else { return nil }
        return delegate.extensionDesktopQuery(query, url: url, target: delegate.previousApplication, selection: &externalSelection)
    }

    private func dismissDesktopSheet(id: UUID? = nil) {
        guard let sheet = desktopSheet, id == nil || id == sheet.id else { return }
        desktopSheet = nil
        sheet.window.sheetParent?.endSheet(sheet.window, returnCode: .cancel)
    }

    private func confirmDesktop(_ alert: NSAlert, in window: NSWindow) async -> Bool {
        guard desktopSheet == nil, window.attachedSheet == nil, !Task.isCancelled else { return false }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, window.isVisible else { continuation.resume(returning: false); return }
                desktopSheet = (id, alert.window)
                alert.beginSheetModal(for: window) { [weak self] response in
                    let active = self?.desktopSheet?.id == id
                    if active { self?.desktopSheet = nil }
                    continuation.resume(returning: active && response == .alertFirstButtonReturn)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.dismissDesktopSheet(id: id) }
        }
    }

    private func retireReviewedBrowser() {
        safariConsent?.retire()
        safariConsent = nil
        safariReady = false
        let previous = reviewedBrowser
        reviewedBrowser = .init()
        Task { await previous.revoke() }
    }

    private func prepareReviewedSafari(_ capability: String, in window: NSWindow,
                                       current: @escaping @MainActor () -> Bool) async -> Bool {
        guard let review = MacOSReviewedRaycastCommand.entry(forCommandID: command.id),
              review.permitsSafari(source: installation.source, capability: capability), current() else { return false }
        if safariConsent != nil { return safariReady && safariConsent?.active == true }
        guard let consent = MacOSLauncherSafariConsent() else { return false }
        safariConsent = consent
        let outcome = await consent.pair(in: window, current: current)
        guard case .paired(let session) = outcome, current(), consent.active, safariConsent === consent else {
            consent.retire()
            if safariConsent === consent { safariConsent = nil }
            if case .unavailable = outcome, current() {
                delegate?.showLauncherFeedback("Safari 连接未启动，请检查系统的登录项与后台项目。", style: .failure)
            }
            return false
        }
        reviewedBrowser = session
        safariReady = true
        return true
    }

    private func performDesktopInteraction(_ action: MacOSReviewedDesktopAction.Interaction,
                                           current: @escaping @Sendable () -> Bool) async -> Data? {
        guard let visit, let frame, let delegate, let window = delegate.window, window.isVisible else { return nil }
        let pageID = frame.detail.pageID
        func active() -> Bool {
            !Task.isCancelled && current() && self.visit == visit && self.frame?.detail.pageID == pageID &&
                self.delegate?.model.pageID == self.id && window.isVisible
        }
        guard active() else { return nil }
        switch action {
        case .creation(let draft):
            let model = delegate.model
            let opened: Bool
            switch draft {
            case .quicklink(let name, let link, let applicationID):
                var quicklink = Quicklink(title: name ?? "", template: link)
                quicklink.openingApplicationID = applicationID
                opened = QuicklinksModule.presentExtensionDraft(quicklink, returningTo: id, model: model)
            case .snippet(let name, let text, let keyword):
                let snippet = Snippet(title: name ?? "", text: text, keyword: keyword ?? "")
                opened = SnippetsModule.presentExtensionDraft(snippet, returningTo: id, model: model)
            case .mcpServer(let server):
                let alert = NSAlert()
                alert.messageText = "登记 MCP 服务配置？"
                alert.informativeText = [
                    "来源：\(installation.manifest.title) · \(command.title)",
                    "服务：\(server.name)",
                    "地址：\(server.endpoint.absoluteString)",
                    "登记后可在扩展详情中查看或移除，服务保持未连接。"
                ].joined(separator: "\n")
                alert.addButton(withTitle: "保存配置")
                alert.addButton(withTitle: "取消")
                guard await confirmDesktop(alert, in: window), active() else { return nil }
                guard model.extensionStore.registerMCPDeclaration(server, installation: installation, commandID: command.id) else {
                    delegate.showLauncherFeedback("无法登记 MCP 服务配置。", style: .failure)
                    return nil
                }
                delegate.showLauncherFeedback("已登记 MCP 服务配置", style: .success)
                return Data(#"{"registered":true}"#.utf8)
            }
            return opened ? Data(#"{"opened":true}"#.utf8) : nil
        case .query(let query, nil) where query.readsWindows:
            return await delegate.extensionDesktopWindows(query, target: windowQueryTarget, scope: reviewedWindows, current: active)
        case .query: return nil
        case .browserTabs, .browserText:
            let capability: String
            if case .browserTabs = action { capability = MacOSReviewedBrowserSession.tabsCapability }
            else { capability = MacOSReviewedBrowserSession.contentCapability }
            guard await prepareReviewedSafari(capability, in: window, current: active) else { return nil }
            let result = await delegate.extensionDesktopBrowser(action, session: reviewedBrowser, lease: current, current: active)
            if result == nil, active() { retireReviewedBrowser() }
            return result
        case .setWindowBounds(let change):
            return await delegate.extensionDesktopWindowChange(change, target: windowQueryTarget, scope: reviewedWindows,
                                                               lease: current, current: active)
        case .operation(let operation):
            let url = operation.target.flatMap { operation.kind == .browser ? URL(string: $0) : resolveDesktopFile($0) }
            guard operation.target == nil || url != nil else { return nil }
            if [.openWith, .preview].contains(operation.kind), let url, let token = operation.target {
                return await delegate.extensionSelectedFilePresentation(operation.kind, url: url, owner: .extensionActivation(visit)) {
                    active() && self.resolveDesktopFile(token) == url
                }
            }
            return await delegate.extensionDesktopOperation(operation, url: url, target: delegate.previousApplication, current: active)
        case .clipboardHistory, .trash:
            return await delegate.extensionDesktopConsent(action, title: command.title, resolveFile: resolveDesktopFile,
                issueHistoryFile: { Delegate.issueExtensionHistoryFile($0, selection: &self.externalSelection) },
                confirm: { await self.confirmDesktop($0, in: window) }, current: active)
        }
    }

    private func performDesktop(_ action: MacOSReviewedDesktopAction, url: URL?, current: @escaping @Sendable () -> Bool) {
        guard let window = delegate?.window, window.isVisible else { return }
        let workspace = NSWorkspace.shared
        switch action.kind {
        case .copy, .paste:
            if action.kind == .paste, delegate?.model.crossAppPaste.available != true { return }
            let board = NSPasteboard.general
            let content = ExtensionClipboardContent(text: action.text, html: action.html, file: url?.path)
            guard content.write(to: board, concealed: action.concealed == true) else { return }
            if action.kind == .paste {
                delegate?.pasteIntoPreviousApplication(keepOpen: true, isFile: url != nil,
                    clipboardGeneration: board.changeCount, validation: { current() })
            }
        case .clear:
            NSPasteboard.general.clearContents()
        case .browser:
            if let url { workspace.open(url) }
        case .open:
            guard let url else { return }
            if let application = action.application {
                guard let app = workspace.urlForApplication(withBundleIdentifier: application),
                      workspace.urlsForApplications(toOpen: url).contains(app) else { return }
                workspace.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
            } else { workspace.open(url) }
        case .openWith:
            guard let url, let token = action.target, let visit else { return }
            Task { @MainActor [weak self] in
                guard let self, self.visit == visit, current(), self.resolveDesktopFile(token) == url else { return }
                FileActionsWindow.shared.show([url], page: "open", owner: .extensionActivation(visit), authorization: { [weak self] in
                    current() && self?.visit == visit && self?.resolveDesktopFile(token) == url
                })
            }
        case .reveal:
            if let url { workspace.activateFileViewerSelecting([url]) }
        case .preview:
            if let url, let visit { FilePreview.shared.toggle(url, owner: .extensionActivation(visit)) }
        case .trash:
            guard let url, let token = action.target else { return }
            let alert = NSAlert()
            alert.messageText = "将所选文件移到废纸篓？"
            alert.informativeText = url.lastPathComponent
            alert.addButton(withTitle: "移到废纸篓")
            alert.addButton(withTitle: "取消")
            alert.beginSheetModal(for: window) { [weak self] response in
                Task { @MainActor in
                    guard response == .alertFirstButtonReturn, current(), self?.resolveDesktopFile(token) == url else { return }
                    try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }
            }
        }
    }

    private func chooseFiles(_ fieldID: String) {
        guard chooser == nil, let current = frame, current.detail.confirmation == nil,
              let options = current.detail.form?.fields.first(where: { $0.id == fieldID })?.filePicker,
              let window = delegate?.window, window.isVisible else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = options.files
        panel.canChooseDirectories = options.directories
        panel.allowsMultipleSelection = options.multiple
        chooser = (panel, fieldID)
        panel.beginSheetModal(for: window) { [weak self] response in
            Task { @MainActor in
                guard let self, self.chooser?.panel === panel else { return }
                self.chooser = nil
                guard response == .OK, self.visit == current.id, self.frame?.detail.pageID == current.detail.pageID,
                      self.frame?.detail.form?.fields.first(where: { $0.id == fieldID })?.filePicker == options else { return }
                self.setFiles(fieldID, urls: panel.urls)
            }
        }
    }

    private func setFiles(_ fieldID: String, urls: [URL]) {
        guard let frame, frame.detail.confirmation == nil,
              delegate?.window?.isVisible == true,
              let options = frame.detail.form?.fields.first(where: { $0.id == fieldID })?.filePicker,
              urls.count <= (options.multiple ? 16 : 1),
              let refs = fileSelection.replace(field: fieldID, picks: urls) else { return }
        selectedFiles[fieldID] = refs.isEmpty ? nil : refs.map(\.displayName)
        editForm(fieldID, value: .tags(refs.map(\.token)))
    }

    private func fieldEvent(_ id: String, value: FieldValue, kind: FieldEventKind) -> Event {
        switch kind {
        case .edit: .formEdit(id, value: value)
        case .blur: .formEdit(id, value: value, blur: true)
        case .focus: .formFocus(id, value: value)
        }
    }

    private func editForm(_ id: String, value: FieldValue, kind: FieldEventKind = .edit) {
        guard let frame, frame.detail.confirmation == nil,
              let field = frame.detail.form?.fields.first(where: { $0.id == id }) else { return }
        if field.kind == .password {
            if kind == .edit, value.text.utf8.count <= 1024 { draft[id] = value }
            return
        }
        let event = fieldEvent(id, value: value, kind: kind)
        guard event.allowed(in: frame.detail) else { return }
        if kind == .edit {
            let prior = fieldEvents.lastIndex(where: { $0.id == id })
            if let prior, fieldEvents[prior].kind == .edit { fieldEvents.remove(at: prior) }
        }
        guard fieldEvents.count < 96 else { return }
        if kind == .edit { draft[id] = value }
        fieldEvents.append((id, value, kind))
        formEditTask?.cancel()
        formEditTask = nil
        if kind == .edit, submitID == nil, field.kind == .text || field.kind == .area {
            formEditTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
                guard let self else { return }
                self.formEditTask = nil
                self.flushForm()
            }
        } else { flushForm() }
    }

    private func formFocusChanged(from previous: String?, to current: String?, frame source: Frame) {
        guard let frame, frame.id == source.id, frame.detail.pageID == source.detail.pageID,
              let form = frame.detail.form else { return }
        focusedFormField = current
        if let previous, let field = form.fields.first(where: { $0.id == previous }), field.observesBlur {
            editForm(previous, value: draft[previous] ?? field.initial, kind: .blur)
        }
        if let current, let field = form.fields.first(where: { $0.id == current }), field.observesFocus == true {
            editForm(current, value: draft[current] ?? field.initial, kind: .focus)
        }
    }

    private func canQueueFormSubmission(_ frame: Frame) -> Bool {
        let hasErrors = frame.detail.form?.fields.contains { $0.kind != .password && $0.error != nil } == true
        return !hasErrors && submitID == nil && sentFormRevision != frame.revision
    }

    private func flushForm() {
        guard formEditTask == nil, let frame, let form = frame.detail.form, frame.detail.confirmation == nil else { return }
        while let first = fieldEvents.first {
            let event = fieldEvent(first.id, value: first.value, kind: first.kind)
            if !event.allowed(in: frame.detail) { fieldEvents.removeFirst(); continue }
            if frame.mailbox.submit(.action(event), revision: frame.revision) { fieldEvents.removeFirst() }
            return
        }
        if let id = submitID {
            let event = Event.formSubmit(id, values: draft)
            guard event.allowed(in: frame.detail) else { submitID = nil; return }
            if frame.mailbox.submit(.action(event), revision: frame.revision) {
                sentFormRevision = frame.revision
                submitID = nil
                for field in form.fields where field.kind == .password { draft[field.id] = .text("") }
            }
        }
    }

    private struct Content: View {
        @ObservedObject var state: MacOSLauncherExtensionPage
        @ObservedObject var approval: AIToolApprovalBroker

        var body: some View {
            Group {
                if approval.pending != nil {
                    reading { AIToolApprovalView(broker: approval) }
                } else if let frame = state.frame {
                    if let confirmation = frame.detail.confirmation {
                        reading {
                            VStack(alignment: .leading, spacing: 8) {
                                if let icon = confirmation.icon {
                                    ExtensionPageIcon(artwork: icon, access: state.artwork, cache: state.images, fallback: "exclamationmark.circle", size: 32)
                                }
                                Text(confirmation.title).font(.headline)
                                if let message = confirmation.message { Text(message).foregroundStyle(.secondary) }
                                if confirmation.rememberUserChoice == true {
                                    Toggle("不再显示此确认", isOn: $state.rememberConfirmation).toggleStyle(.checkbox)
                                }
                                HStack {
                                    Button(confirmation.cancelTitle ?? "取消") { state.answerConfirmation(false, frame: frame) }
                                    Button(confirmation.acceptTitle, role: confirmation.destructive == true ? .destructive : nil) {
                                        state.confirmationAction(confirmation, frame: frame).invoke()
                                    }.buttonStyle(.borderedProminent)
                                }
                            }.accessibilityAddTraits(.isModal)
                        }
                    } else if let form = frame.detail.form {
                        MacOSLauncherExtensionForm(form: form, values: state.draft,
                            change: { state.editForm($0, value: $1) },
                            focusChanged: { state.formFocusChanged(from: $0, to: $1, frame: frame) },
                            open: { _ = state.openLink($0, frame: frame) },
                            submitTextField: {
                                guard state.frame?.id == frame.id, state.frame?.detail.pageID == frame.detail.pageID,
                                      state.focusedTextKind == .text || state.focusedTextKind == .password else { return }
                                state.actionSnapshot().primary.invoke()
                            }, selectFiles: { state.chooseFiles($0) },
                            clearFiles: { state.setFiles($0, urls: []) }, selectedFiles: state.selectedFiles,
                            pickerVisibilityChanged: { isOpen in
                                guard state.frame?.id == frame.id,
                                      state.frame?.detail.pageID == frame.detail.pageID else { return }
                                state.formPickerOpen = isOpen
                            }, pickerDismissal: state.formPickerDismissal,
                            errorRevealRequest: state.formErrorRevealRequest)
                        .id(frame.detail.pageID)
                    } else if let snapshot = frame.detail.list, let list = state.list {
                        listContent(snapshot, list: list, frame: frame).id(list.id)
                    } else {
                        document(markdown: frame.detail.markdown, metadata: frame.detail.metadata ?? [],
                                 loading: frame.detail.isLoading == true, frame: frame)
                            .id(frame.detail.pageID)
                    }
                } else {
                    reading {
                        if state.failed { Text("扩展页面未能完成。").foregroundStyle(.secondary) }
                        else { ProgressView().controlSize(.small) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .popover(isPresented: Binding(get: { approval.pending == nil && state.picking != nil }, set: { if !$0 { state.picking = nil } })) {
                if let action = state.picking, let date = action.date, let frame = state.frame {
                    ExtensionDatePopover(date: date, title: action.title, submit: { value in
                        let event = Event.pickDate(action.id, value: value)
                        if event.allowed(in: frame.detail) { state.send(event, frame: frame) }
                        state.picking = nil
                    }, cancel: { state.picking = nil })
                }
            }
        }

        private func reading<Body: View>(@ViewBuilder _ body: () -> Body) -> some View {
            ScrollView {
                body().frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.bottom, VisualStyle.launcherEdgeInset)
            }.launcherScrollInsets().launcherScrollEdgeFade()
        }

        private func listContent(_ snapshot: List, list: ListState, frame: Frame) -> some View {
            VStack(spacing: 0) {
                if let grid = snapshot.grid {
                    gridContent(grid, snapshot: snapshot, list: list)
                } else if snapshot.showsDetail, !list.rowIDs.isEmpty {
                    ResultDetailLayout(hasResults: true, results: {
                        rows(snapshot, list: list)
                    }, detail: {
                        if let detail = snapshot.detail, state.actionsReady(frame) {
                            document(markdown: detail.markdown, metadata: detail.metadata,
                                     loading: detail.isLoading == true, frame: frame)
                                .id(list.selected)
                        }
                    }, emptyState: { EmptyView() })
                } else { rows(snapshot, list: list) }
            }
            .overlay(alignment: .bottomTrailing) {
                if let toast = frame.detail.toast {
                    toastView(toast, frame: frame)
                        .padding(.trailing, VisualStyle.launcherEdgeInset)
                        .padding(.bottom, VisualStyle.launcherBottomInset)
                }
            }
        }

        private func gridContent(_ grid: List.Grid, snapshot: List, list: ListState) -> some View {
            let sections = state.gridSections(list)
            let fits = Dictionary(uniqueKeysWithValues: list.sections.flatMap { section in
                section.rows.map { ($0.id, section.grid?.fit ?? grid.fit) }
            })
            return ResultGrid(sections: sections,
                selection: Binding(get: { state.gridSelection(list, sections: sections) },
                                   set: { if let id = $0?.itemID { state.select(id) } }),
                columnCount: grid.columns, showsCounts: false, contentInset: state.gridInsets[grid.inset] ?? 8,
                tileAspectRatio: grid.aspectRatio, reachedEnd: { state.loadMore(endingAt: $0.id) },
                caption: { $0.title }, itemTitle: { $0.subtitle ?? $0.title }) { row in
                    if let glyph = row.glyph { Text(glyph).font(.system(size: 36)) }
                    else if let color = ExtensionPageIcon.color(row.color) { Rectangle().fill(color) }
                    else {
                        ExtensionPageIcon(artwork: row.icon, access: state.artwork, cache: state.images, size: .infinity,
                                          fill: fits[row.id] == "fill")
                    }
                } emptyState: {
                    if state.frame?.detail.isLoading == true { ProgressView().controlSize(.small).padding(30) }
                    else {
                        ResultDetailEmptyState(title: snapshot.empty?.title ?? "没有匹配结果",
                            customIcon: snapshot.empty?.icon.map { AnyView(art($0, size: 52)) },
                            message: snapshot.empty?.description).padding(.top, 50)
                    }
                }
        }

        private func rows(_ snapshot: List, list: ListState) -> some View {
            SelectableResultList(selection: list.selected, query: list.query, firstResult: list.rowIDs.first,
                                 revealInitialSelection: true) {
                if state.frame?.detail.isLoading == true { ProgressView().controlSize(.small).padding(8) }
                if list.rowIDs.isEmpty, state.frame?.detail.isLoading != true {
                    let empty = snapshot.empty
                    ResultDetailEmptyState(title: empty?.title ?? "没有匹配结果",
                        customIcon: empty?.icon.map { icon in AnyView(art(icon, fallback: "magnifyingglass", size: 52)) },
                        message: empty?.description)
                        .frame(maxWidth: .infinity).padding(.top, 50)
                }
                ForEach(Array(list.sections.enumerated()), id: \.offset) { index, section in
                    if let title = section.title {
                        ResultListSection(title: title, isFirst: index == 0, subtitle: section.subtitle) { rowViews(section.rows, list: list) }
                    } else { rowViews(section.rows, list: list) }
                }
                if list.paginationStartCount != nil, state.frame?.detail.isLoading == true {
                    ForEach(0..<min(snapshot.pageSize ?? 1, 6), id: \.self) { _ in
                        ResultListRow(selected: false, icon: {
                            Image(systemName: "doc.text").foregroundStyle(.tertiary)
                        }, content: {
                            Text("载入中").font(VisualStyle.rowText).redacted(reason: .placeholder)
                        }).accessibilityHidden(true)
                    }
                }
            }
        }

        private func rowViews(_ rows: [List.Row], list: ListState) -> some View {
            ForEach(rows) { row in
                ResultListButton(id: row.id, action: { state.select(row.id) }) {
                    ResultListRow(selected: row.id == list.selected, icon: {
                        art(row.icon, fallback: "doc.text")
                    }, content: {
                        HStack(spacing: 8) {
                            Text(row.title).font(VisualStyle.rowText).lineLimit(1)
                            if let subtitle = row.subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            Spacer(minLength: 2)
                            ForEach(Array((row.accessories ?? []).enumerated()), id: \.offset) { _, item in
                                HStack(spacing: 3) {
                                    if let icon = item.icon { art(icon, size: 14) }
                                    if let text = item.text {
                                        Text(text).font(.caption).lineLimit(1)
                                            .foregroundStyle(ExtensionPageIcon.color(item.color) ?? .secondary)
                                    }
                                }.help(item.tooltip ?? item.text ?? "")
                            }
                        }
                    })
                }
                .onAppear { if list.rowIDs.last == row.id { state.loadMore(endingAt: row.id) } }
            }
        }

        private func art(_ image: MacOSReviewedViewSession.Artwork?, fallback: String = "photo", size: CGFloat = 20) -> some View {
            ExtensionPageIcon(artwork: image, access: state.artwork, cache: state.images, fallback: fallback, size: size)
        }

        private func document(markdown: String, metadata: [MacOSReviewedViewSession.Metadata],
                              loading: Bool, frame: Frame) -> some View {
            let body = reading {
                VStack(alignment: .leading, spacing: 12) {
                    if loading { ProgressView().controlSize(.small) }
                    if !markdown.isEmpty {
                        ExtensionPageMarkdown(markdown: markdown, access: state.artwork, cache: state.images,
                                              link: { state.openLink($0.absoluteString, frame: frame) })
                    }
                    if frame.detail.list == nil, let toast = frame.detail.toast { toastView(toast, frame: frame) }
                }
            }
            return Group {
                if metadata.isEmpty { body }
                else if markdown.isEmpty { reading { metadataRows(metadata, frame: frame) } }
                else {
                    ResultDetailLayout(hasResults: true, results: { body }, detail: {
                        reading { metadataRows(metadata, frame: frame) }
                    }, emptyState: { EmptyView() }, resultsFraction: 0.62)
                }
            }
        }

        private func metadataRows(_ rows: [MacOSReviewedViewSession.Metadata], frame: Frame) -> some View {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    if row.kind == .separator { Divider() }
                    else {
                        VStack(alignment: .leading, spacing: 5) {
                            if let title = row.title { Text(title).font(VisualStyle.sectionText).foregroundStyle(.secondary) }
                            switch row.kind {
                            case .label:
                                HStack(spacing: 4) {
                                    if let icon = row.icon { art(icon, size: 16) }
                                    if let text = row.text { Text(text).textSelection(.enabled) }
                                }
                            case .link:
                                if let target = row.target {
                                    if MacOSReviewedViewSession.ArtworkAccess.webLink(target) != nil {
                                        Button(row.text ?? target) { _ = state.openLink(target, frame: frame) }
                                            .buttonStyle(.link).help(target)
                                    } else { Text(row.text ?? target).foregroundStyle(.secondary) }
                                }
                            case .tags:
                                ViewThatFits(in: .horizontal) {
                                    HStack { tags(row.tags ?? [], frame: frame) }
                                    VStack(alignment: .leading) { tags(row.tags ?? [], frame: frame) }
                                }
                            case .separator: EmptyView()
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }

        private func tags(_ tags: [MacOSReviewedViewSession.Metadata.Tag], frame: Frame) -> some View {
            ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                let color = ExtensionPageIcon.color(tag.color) ?? .secondary
                let label = HStack(spacing: 3) {
                    if let icon = tag.icon { art(icon, size: 14) }
                    Text(tag.text).font(.caption)
                }.padding(.horizontal, 6).padding(.vertical, 3)
                    .foregroundStyle(color).background(color.opacity(0.12), in: Capsule())
                if let id = tag.actionID {
                    Button { if state.actionsReady(frame) { state.send(.tag(id), frame: frame) } } label: { label }
                        .buttonStyle(.plain)
                } else { label }
            }
        }

        private func toastView(_ toast: Snapshot.Toast, frame: Frame) -> some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if toast.style == .animated { ProgressView().controlSize(.small) }
                    if toast.style == .success { Image(systemName: "checkmark.circle").foregroundStyle(.green) }
                    if toast.style == .failure { Image(systemName: "exclamationmark.circle").foregroundStyle(.red) }
                    Text(toast.title).font(.headline)
                }
                if let message = toast.message { Text(message).foregroundStyle(.secondary) }
                HStack {
                    if let primary = toast.primary {
                        Button(primary.title) { state.send(.toastAction(primary.id), frame: frame) }
                    }
                    if let secondary = toast.secondary {
                        Button(secondary.title) { state.send(.toastAction(secondary.id), frame: frame) }
                    }
                }
            }.padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}
