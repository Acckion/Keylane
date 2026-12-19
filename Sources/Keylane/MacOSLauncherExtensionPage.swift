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

    /// Inline list details omit separator rows; standalone details keep them.
    static func listDetailMetadata(_ rows: [MacOSReviewedViewSession.Metadata]) -> [MacOSReviewedViewSession.Metadata] {
        rows.filter { $0.kind != .separator }
    }

    static func accessoryTint(_ item: MacOSReviewedViewSession.ListSnapshot.Row.Accessory, dark: Bool) -> String? {
        dark ? item.darkColor ?? item.color : item.color ?? item.darkColor
    }

    private var copyActionFeedback: LauncherCopyFeedback.Receipt?
    @Published private var frame: Frame?
    @Published private var failed = false
    @Published private var rememberConfirmation = false
    typealias FieldValue = MacOSReviewedViewSession.FieldValue
    @Published private var draft: [String: FieldValue] = [:]
    @Published private var picking: Snapshot.Action?
    private enum FieldEventKind { case edit, blur, focus }
    private var fieldEvents: [(id: String, value: FieldValue, kind: FieldEventKind)] = []
    private var submitID: String?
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
    private var listPointerActivation = ExtensionListPointerActivation()
    private var artwork: MacOSReviewedViewSession.ArtworkAccess?
    private let images = ExtensionPageImageCache()
    private var listQueryTask: Task<Void, Never>?
    private var dropdownQueryTask: Task<Void, Never>?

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
        var dropdownQueries = DropdownSearchQueue()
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
    private struct SubmenuRequest: Equatable {
        let actionID: String
        let visit: UUID
        let pageID: Int?
        let selectedID: String?
    }
    private var pendingSubmenuOpens: [SubmenuRequest] = []
    private var pendingSearch: [(origin: SubmenuRequest, query: String)] = []
    private var throttledSearchOrigin: SubmenuRequest?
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
        result.headerInput = .none
        result.searchInput = {
            guard self.aiApproval.pending == nil, self.frame?.detail.confirmation == nil, let list = self.frame?.detail.list else { return nil }
            return .init(text: Binding(get: { self.list?.query ?? "" }, set: { self.changeQuery($0) }),
                         placeholder: list.placeholder ?? "搜索…")
        }
        result.typeFilterVisible = { self.aiApproval.pending == nil && self.frame?.detail.confirmation == nil && self.frame?.detail.list?.dropdown?.options.isEmpty == false }
        result.typeFilter = { AnyView(self.dropdown(open: $0)) }
        result.headerAccessory = {
            guard self.aiApproval.pending == nil, let frame = self.frame, frame.detail.confirmation == nil,
                  let link = frame.detail.form?.linkAccessory,
                  MacOSReviewedViewSession.ArtworkAccess.webLink(link.target) != nil else { return nil }
            return AnyView(ExtensionFormLinkAccessory(link: link) {
                _ = self.openLink(link.target, frame: frame)
            })
        }
        result.move = { self.move($0) }
        result.moveHorizontal = { self.move($0, vertical: false) }
        result.navigateWhileTyping = true
        result.actionSelectionID = { self.list?.selected }
        result.back = { self.back() }
        result.parent = .root
        result.leave = {
            self.aiRequest?.retire()
            self.aiRequest = nil
            self.searchTask?.cancel()
            self.searchTask = nil
            self.pendingSearch.removeAll()
            self.throttledSearchOrigin = nil
            self.pendingSubmenuOpens.removeAll()
            self.listQueryTask?.cancel()
            self.listQueryTask = nil
            self.dropdownQueryTask?.cancel()
            self.dropdownQueryTask = nil
            self.list = nil
            self.listPointerActivation.cancel()
            self.savedLists.removeAll()
            self.artwork = nil
            self.images.reset()
            self.clearForm()
            self.copyActionFeedback = nil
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
        result.actions = { self.actions }
        result.actionMenuRequests = actionMenuRequests.eraseToAnyPublisher()
        result.primaryTitle = { self.frame?.detail.confirmation?.acceptTitle ?? self.primary?.title ?? "操作" }
        result.primaryEnabled = { self.aiApproval.pending == nil && (self.frame?.detail.confirmation != nil || self.primary != nil) }
        result.submit = {
            guard self.aiApproval.pending == nil else { return }
            self.listPointerActivation.cancel()
            if let frame = self.frame, frame.detail.confirmation != nil { self.answerConfirmation(true, frame: frame) }
            else { self.activatePrimary() }
        }
        result.returnBindings.primary = .plain
        result.returnBindings.alternates[.command] = .init { self.leafActions.dropFirst().first?.id ?? "" }
        result.startSession = { self.start($0) }
        return result
    }

    private var leafActions: [LauncherAction] { actions.filter { $0.submenu == nil } }
    private let actionMenuRequests = PassthroughSubject<String, Never>()
    private var primary: LauncherAction? { actions.first }

    private func activatePrimary() {
        guard let frame, visit == frame.id, picking == nil, delegate?.model.pageID == id,
              delegate?.window?.isVisible == true else { return }
        primary?.activatePrimary { actionMenuRequests.send($0) }
    }

    private func start(_ owner: LauncherPageSession) {
        failed = false
        frame = nil
        listPointerActivation.cancel()
        let id = UUID()
        copyActionFeedback = nil
        visit = id
        reviewedWindows = .init()
        windowQueryTarget = delegate?.previousApplication
        aiRequest?.retire()
        aiRequest = makeAIRequest?(aiApproval)
        let mailbox = MacOSReviewedViewSession.Mailbox()
        let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox, isActive: { [weak self] in
            guard let self, let delegate = self.delegate else { return false }
            return self.visit == id && delegate.model.pageID == self.id && delegate.window?.isVisible == true
        }, clearSearch: { [weak self] revision, forceScroll in
            self?.clearListSearch(visit: id, revision: revision, forceScrollToTop: forceScroll)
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
            self.flushSubmenuOpen()
            self.flushSearch()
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

    private func back() {
        listPointerActivation.cancel()
        if aiApproval.pending != nil { aiApproval.cancel(); return }
        if picking != nil { picking = nil; return }
        if let frame {
            if frame.detail.confirmation != nil { answerConfirmation(false, frame: frame, persist: false); return }
            if (frame.detail.depth ?? 0) > 0 { send(.back, frame: frame); return }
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
        guard aiApproval.pending == nil, let frame, frame.detail.confirmation == nil else { return [] }
        if let snapshot = frame.detail.list {
            guard let list, Self.listActionsReady(snapshotSelection: snapshot.selectedID, selected: list.selected,
                selectionPending: list.selectionPending, queuedQuery: list.queuedQuery, queuedDropdown: list.queuedDropdown) else { return [] }
        }
        return frame.detail.actions.map { action($0, frame: frame) }
    }

    private func search(_ request: SubmenuRequest, query: String, throttle: Bool) {
        guard let frame, submenuContextMatches(request, frame: frame), query.utf8.count <= 256,
              Event.search(request.actionID, query: query).allowed(in: frame.detail) else { return }
        if throttle {
            searchTask?.cancel()
            pendingSearch.removeAll { $0.origin == request }
            throttledSearchOrigin = request
            searchTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
                guard let self, self.throttledSearchOrigin == request else { return }
                self.searchTask = nil
                self.throttledSearchOrigin = nil
                self.enqueueSearch(request, query: query)
            }
        } else {
            enqueueSearch(request, query: query)
        }
    }

    private func enqueueSearch(_ request: SubmenuRequest, query: String) {
        guard let frame, submenuContextMatches(request, frame: frame) else { return }
        if pendingSearch.count >= 64 { pendingSearch.removeLast() }
        pendingSearch.append((request, query))
        flushSearch()
    }

    private func cancelSearch(_ request: SubmenuRequest) {
        if throttledSearchOrigin == request {
            searchTask?.cancel()
            searchTask = nil
            throttledSearchOrigin = nil
        }
        pendingSearch.removeAll { $0.origin == request }
    }

    private func submenuContextMatches(_ request: SubmenuRequest, frame: Frame) -> Bool {
        request.visit == visit && request.pageID == frame.detail.pageID
            && request.selectedID == frame.detail.list?.selectedID
    }

    private func flushSearch() {
        guard let frame, aiApproval.pending == nil, frame.detail.confirmation == nil else {
            pendingSearch.removeAll()
            return
        }
        guard pendingSubmenuOpens.isEmpty, actionsReady(frame) else { return }
        while let pending = pendingSearch.first {
            let event = Event.search(pending.origin.actionID, query: pending.query)
            guard submenuContextMatches(pending.origin, frame: frame), event.allowed(in: frame.detail) else {
                pendingSearch.removeFirst()
                continue
            }
            if frame.mailbox.submit(.action(event), revision: frame.revision) { pendingSearch.removeFirst() }
            return
        }
    }

    private func openSubmenu(_ request: SubmenuRequest) {
        guard let frame, visit == request.visit, frame.detail.pageID == request.pageID,
              frame.detail.list?.selectedID == request.selectedID,
              actionsReady(frame), Event.submenuOpen(request.actionID).allowed(in: frame.detail),
              pendingSubmenuOpens.count < 3, !pendingSubmenuOpens.contains(request) else { return }
        pendingSubmenuOpens.append(request)
        flushSubmenuOpen()
    }

    private func flushSubmenuOpen() {
        guard let frame, aiApproval.pending == nil else { pendingSubmenuOpens.removeAll(); return }
        pendingSubmenuOpens.removeAll { request in
            !submenuContextMatches(request, frame: frame)
                || !Event.submenuOpen(request.actionID).allowed(in: frame.detail)
        }
        guard actionsReady(frame), let request = pendingSubmenuOpens.first else { return }
        if frame.mailbox.submit(.action(.submenuOpen(request.actionID)), revision: frame.revision) {
            pendingSubmenuOpens.removeFirst()
        }
    }

    static func actionArtwork(_ icon: MacOSReviewedViewSession.Artwork?,
                              access: MacOSReviewedViewSession.ArtworkAccess?, cache: ExtensionPageImageCache,
                              fallback: String) -> AnyView? {
        icon.map { AnyView(ExtensionPageIcon(artwork: $0, access: access, cache: cache, fallback: fallback, size: 18)) }
    }

    private func action(_ descriptor: Snapshot.Action, frame: Frame) -> LauncherAction {
        let request = SubmenuRequest(actionID: descriptor.id, visit: frame.id, pageID: frame.detail.pageID,
                                         selectedID: frame.detail.list?.selectedID)
        let submenu = descriptor.children.map { children in
            LauncherAction.Submenu(title: descriptor.title, items: children.map { action($0, frame: frame) },
                search: descriptor.searchable == true ? { [weak self] in self?.search(request, query: $0, throttle: descriptor.throttle == true) } : nil,
                filtersLocally: descriptor.filtering,
                autoFocusIndex: children.firstIndex { $0.autoFocus == true },
                cancelSearch: descriptor.searchable == true ? { [weak self] in self?.cancelSearch(request) } : nil,
                open: descriptor.opensSubmenu == true ? { [weak self] in self?.openSubmenu(request) } : nil,
                close: { [weak self] in
                    self?.pendingSubmenuOpens.removeAll { $0 == request }
                    self?.cancelSearch(request)
                },
                isLoading: descriptor.isLoading == true)
        }
        let fallback = submenu == nil ? "arrow.turn.down.left" : "list.bullet"
        return LauncherAction(id: "extension-action:" + descriptor.id + (submenu == nil ? ":r\(frame.revision)" : ""), title: descriptor.title,
            icon: fallback, shortcut: descriptor.shortcut.flatMap(Self.keyboardShortcut),
            artworkView: Self.actionArtwork(descriptor.icon, access: artwork, cache: images, fallback: fallback),
            submenu: submenu, group: descriptor.group ?? 0, sectionTitle: descriptor.sectionTitle,
            destructive: descriptor.style == .destructive, perform: {
                guard self.frame?.revision == frame.revision, self.actionsReady(frame) else { return }
                if descriptor.submitsForm == true {
                    self.submitID = descriptor.id
                    self.formEditTask?.cancel()
                    self.formEditTask = nil
                    self.flushForm()
                } else if descriptor.date != nil { self.picking = descriptor }
                else { self.send(.action(descriptor.id), frame: frame) }
            })
    }

    static func keyboardShortcut(_ value: MacOSReviewedViewSession.Detail.Action.Shortcut) -> KeyboardShortcut? {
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
        return Self.listActionsReady(snapshotSelection: snapshot.selectedID, selected: list.selected,
                                     selectionPending: list.selectionPending, queuedQuery: list.queuedQuery, queuedDropdown: list.queuedDropdown)
    }

    private func receive(_ newFrame: Frame) {
        guard visit == newFrame.id else { return }
        let current = frame
        let pageID = newFrame.detail.pageID
        if pageID != current?.detail.pageID || newFrame.detail.confirmation != nil || newFrame.detail.list == nil {
            listPointerActivation.cancel()
        }
        if pageID != current?.detail.pageID {
            retireReviewedBrowser()
            reviewedWindows.retire()
            reviewedWindows = .init()
            clearForm()
            listQueryTask?.cancel()
            listQueryTask = nil
            dropdownQueryTask?.cancel()
            dropdownQueryTask = nil
            if var previous = list {
                previous.queuedQuery = nil
                previous.queuedDropdown = nil
                previous.dropdownQueries.clear()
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
        finishCopyAction(in: newFrame)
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
                field.resetsDraft(after: pageID == current?.detail.pageID ? previousFields[field.id] : nil)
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
                return (field.id, ((field.kind == .password && field.secure?.controlled != true) || (field.filePicker != nil && fields.contains(field.id)) || (isPending && field.kind != .file)) ? existing ?? field.initial : field.initial)
            })
            flushForm()
        } else if current?.detail.form != nil { clearForm() }
        guard let snapshot = newFrame.detail.list, let pageID else { list = nil; return }
        let previous = list?.id == pageID ? list : savedLists.removeValue(forKey: pageID)
        var next = previous ?? ListState(id: pageID)
        if let seed = invocation.initialSearchText(depth: newFrame.detail.depth ?? 0,
                                                   controlled: snapshot.searchText, isNew: previous == nil) {
            next.query = seed
            next.controlledQuery = snapshot.searchText
            if snapshot.observesQuery { next.queuedQuery = seed }
        }
        if next.controlledQuery != snapshot.searchText {
            next.controlledQuery = snapshot.searchText
            if let requested = snapshot.searchText, next.queuedQuery == nil, next.query != requested {
                listPointerActivation.cancel()
                next.query = requested
            }
        }
        if current?.detail.list?.sections != snapshot.sections || current?.detail.list?.filtering != snapshot.filtering ||
            current?.detail.pageID != pageID || next.query != list?.query {
            filter(snapshot, state: &next)
        }
        let requested = current?.detail.pageID == pageID && current?.detail.list?.requestedSelection != snapshot.requestedSelection
            ? snapshot.requestedSelection : nil
        if let requested, next.rowIDs.contains(requested), next.selected != requested {
            listPointerActivation.cancel()
            next.selected = requested
        }
        if !next.selectionPending || !next.rowIDs.contains(next.selected ?? "") {
            next.selected = snapshot.selectedID.flatMap { next.rowIDs.contains($0) ? $0 : nil } ?? next.rowIDs.first
        }
        if snapshot.dropdown?.observesQuery != true {
            dropdownQueryTask?.cancel()
            dropdownQueryTask = nil
            next.dropdownQueries.clear()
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

    static func projectListQuery(_ snapshot: MacOSReviewedViewSession.ListSnapshot, query: String, selected: String?) -> (sections: [MacOSReviewedViewSession.ListSnapshot.Section], rowIDs: [String], selected: String?) {
        let sections = snapshot.matchingSections(query)
        let rowIDs = sections.flatMap { $0.rows.map(\.id) }
        return (sections, rowIDs, selected.flatMap { rowIDs.contains($0) ? $0 : nil } ?? rowIDs.first)
    }

    static func listActionsReady(snapshotSelection: String?, selected: String?, selectionPending: Bool, queuedQuery: String?, queuedDropdown: String?) -> Bool {
        snapshotSelection == selected && !selectionPending && queuedQuery == nil && queuedDropdown == nil
    }

    private func clearListSearch(visit id: UUID, revision: Int, forceScrollToTop: Bool) {
        guard MacOSNoViewCapabilities.navigationCommitted, visit == id,
              let frame, frame.id == id, frame.revision == revision,
              frame.detail.list != nil, frame.detail.confirmation == nil,
              aiApproval.pending == nil, picking == nil, let delegate,
              delegate.model.pageID == self.id, delegate.window?.isVisible == true else { return }
        changeQuery("")
        if forceScrollToTop { delegate.model.launcherScrollTopRequest &+= 1 }
    }

    private func changeQuery(_ query: String) {
        guard let frame, let snapshot = frame.detail.list, var next = list, query != next.query,
              query.utf8.count <= 256 else { return }
        listPointerActivation.cancel()
        next.query = query
        next.lastPaginationEnd = nil
        next.paginationStartCount = nil
        next.queuedMore = false
        let projected = Self.projectListQuery(snapshot, query: query, selected: next.selected)
        next.sections = projected.sections
        next.rowIDs = projected.rowIDs
        next.selected = projected.selected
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
        listPointerActivation.cancel()
        guard var next = list, next.rowIDs.contains(id), next.selected != id else { return }
        next.selected = id
        next.selectionPending = true
        list = next
        flushList()
    }

    private func activateExtensionRow(_ rowID: String, from source: Frame?) {
        guard let source, let frame, let snapshot = frame.detail.list, var next = list,
              visit == source.id, frame.id == source.id, frame.revision == source.revision,
              frame.detail.pageID == source.detail.pageID, frame.detail.confirmation == nil,
              aiApproval.pending == nil, picking == nil, delegate?.model.pageID == id,
              delegate?.window?.isVisible == true, next.rowIDs.contains(rowID) else { return }
        listPointerActivation.request(rowID: rowID, at: frame.revision)
        if next.selected != rowID {
            next.selected = rowID
            next.selectionPending = snapshot.selectedID != rowID
            list = next
        }
        flushList()
    }

    private static let gridInsets: [String: CGFloat] = ["zero": 0, "sm": 4, "md": 8, "lg": 16]

    static func projectGridSections(_ sections: [MacOSReviewedViewSession.ListSnapshot.Section]) -> [ResultGridSection<MacOSReviewedViewSession.ListSnapshot.Row>] {
        return sections.enumerated().map { index, section in
            .init(id: String(index), title: section.title ?? "", items: section.rows, columns: section.grid?.columns,
                  inset: section.grid.flatMap { gridInsets[$0.inset] }, aspectRatio: section.grid.map { CGFloat($0.aspectRatio) },
                  subtitle: section.subtitle)
        }
    }

    private func gridSections(_ list: ListState) -> [ResultGridSection<List.Row>] {
        Self.projectGridSections(list.sections)
    }

    private func gridSelection(_ list: ListState, sections: [ResultGridSection<List.Row>]) -> ResultGridSelection<String>? {
        guard let row = list.selected, let section = sections.first(where: { $0.items.contains { $0.id == row } }) else { return nil }
        return .init(sectionID: section.id, itemID: row)
    }

    private func move(_ delta: Int, vertical: Bool = true) {
        listPointerActivation.cancel()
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
        if aiApproval.pending != nil || picking != nil { listPointerActivation.cancel() }
        let event: Event
        var sendsSelection = false
        if let option = next.queuedDropdown {
            guard snapshot.dropdown?.options.contains(where: { $0.value == option }) == true else {
                next.queuedDropdown = nil
                next.currentDropdown = snapshot.dropdown?.value
                list = next
                flushList()
                return
            }
            event = .listDropdown(option)
            next.queuedDropdown = nil
        } else if let query = next.queuedQuery {
            guard listQueryTask == nil else { return }
            event = .listQuery(query)
            next.queuedQuery = nil
        } else if let query = next.dropdownQueries.firstReady, snapshot.dropdown?.observesQuery == true {
            event = .listDropdownQuery(query)
            next.dropdownQueries.removeFirst()
        } else if next.selected != snapshot.selectedID {
            event = .listSelect(next.selected)
            sendsSelection = true
            // Keep the optimistic selection until the guest acknowledges it.
            next.selectionPending = true
        } else {
            if next.selectionPending { next.selectionPending = false; list = next }
            let canActivate = aiApproval.pending == nil && picking == nil && visit == frame.id
                && delegate?.model.pageID == id && delegate?.window?.isVisible == true
            if listPointerActivation.actionRow(acknowledgedRow: snapshot.selectedID, revision: frame.revision,
                                               ready: canActivate) != nil {
                activatePrimary()
                return
            }
            guard next.queuedMore, snapshot.hasMore, frame.detail.isLoading != true,
                  let last = next.rowIDs.last, next.lastPaginationEnd != last else { return }
            event = .listMore
            next.lastPaginationEnd = last
            next.paginationStartCount = next.rowIDs.count
            next.queuedMore = false
        }
        if frame.mailbox.submit(.action(event), revision: frame.revision) {
            if sendsSelection { listPointerActivation.didSubmitSelection(rowID: next.selected, at: frame.revision) }
            list = next
        } else if sendsSelection {
            // A busy mailbox cannot acknowledge this pointer gesture.
            listPointerActivation.cancel()
        }
    }

    @ViewBuilder private func dropdown(open: Binding<Bool>) -> some View {
        if let source = frame, let dropdown = source.detail.list?.dropdown {
            let options = dropdown.sections.flatMap { section in
                section.options.map { option in
                    ResultFilterOption(id: option.value, title: option.title,
                        symbol: ExtensionPageIcon.symbol(option.icon?.source) ?? "line.3.horizontal.decrease",
                        keywords: (option.keywords ?? []) + (section.title.map { [$0] } ?? []),
                        sectionTitle: section.title)
                }
            }
            ResultTypeFilter(selection: Binding(get: { self.list?.currentDropdown ?? "" }, set: { value in
                guard self.visit == source.id, let live = self.frame,
                      live.id == source.id, live.detail.pageID == source.detail.pageID,
                      live.detail.confirmation == nil, self.aiApproval.pending == nil,
                      Event.listDropdown(value).allowed(in: live.detail),
                      var next = self.list, value != next.currentDropdown else { return }
                self.listPointerActivation.cancel()
                self.dropdownQueryTask?.cancel()
                self.dropdownQueryTask = nil
                next.dropdownQueries.clear()
                next.queuedDropdown = value
                next.currentDropdown = value
                next.lastPaginationEnd = nil
                next.paginationStartCount = nil
                next.queuedMore = false
                self.list = next
                self.flushList()
            }), options: options, open: open, navigation: delegate?.model.navigation ?? "arrows",
            unmatchedTitle: dropdown.unmatchedTitle, searchPlaceholder: dropdown.placeholder ?? "搜索选项…", shortcut: "p",
            filtersLocally: dropdown.filtering != false, showsProgress: dropdown.isLoading == true,
            onQueryChanged: { query in
                guard open.wrappedValue, query.utf8.count <= 256, self.visit == source.id,
                      let frame = self.frame, frame.detail.pageID == source.detail.pageID,
                      let currentDropdown = frame.detail.list?.dropdown, currentDropdown.observesQuery == true,
                      frame.detail.confirmation == nil, self.aiApproval.pending == nil,
                      var next = self.list else { return }
                let throttled = currentDropdown.throttle == true
                _ = next.dropdownQueries.enqueue(query, throttled: throttled)
                self.dropdownQueryTask?.cancel()
                self.dropdownQueryTask = nil
                if throttled {
                    self.dropdownQueryTask = Task { @MainActor [weak self] in
                        do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
                        guard let self, self.visit == frame.id, self.frame?.detail.pageID == frame.detail.pageID,
                              var pending = self.list else { return }
                        self.dropdownQueryTask = nil
                        pending.dropdownQueries.release()
                        self.list = pending
                        self.flushList()
                    }
                }
                self.list = next
                self.flushList()
            }, onOpenChanged: { isOpen in
                guard !isOpen, !open.wrappedValue, self.visit == source.id,
                      self.frame?.detail.pageID == source.detail.pageID, var next = self.list else { return }
                self.dropdownQueryTask?.cancel()
                self.dropdownQueryTask = nil
                next.dropdownQueries.clear()
                self.list = next
            })
            .help(dropdown.tooltip ?? "筛选")
        }
    }

    private func openLink(_ target: String, frame: Frame) -> Bool {
        guard visit == frame.id, let current = self.frame, current.id == frame.id,
              current.revision == frame.revision, current.detail.pageID == frame.detail.pageID,
              current.detail.confirmation == nil, aiApproval.pending == nil, picking == nil,
              let delegate, delegate.model.pageID == id, delegate.window?.isVisible == true,
              actionsReady(current), let url = artwork?.link(target) else { return false }
        return NSWorkspace.shared.open(url)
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
        case .launchApplication(let path, let opener):
            func application(_ path: String) -> URL? {
                let url = URL(fileURLWithPath: path)
                guard url.resolvingSymlinksInPath().path == path,
                      Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL"
                else { return nil }
                return url
            }
            guard let url = application(path), active() else { return nil }
            do {
                if let opener {
                    guard let tool = application(opener) else { return nil }
                    let alert = NSAlert()
                    alert.messageText = "将“" + url.lastPathComponent + "”交给“" + tool.lastPathComponent + "”？"
                    alert.informativeText = command.title + "\n" + path + "\n→ " + opener
                    alert.addButton(withTitle: "继续")
                    alert.addButton(withTitle: "取消")
                    guard await confirmDesktop(alert, in: window), active(),
                          application(path) == url, application(opener) == tool else { return nil }
                    _ = try await NSWorkspace.shared.open([url], withApplicationAt: tool, configuration: .init())
                } else {
                    _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
                }
                return Data("{}".utf8)
            } catch { return nil }
        case .oauthAuthorize(let request):
            return await delegate.authorizeExtension(request, title: "\(installation.manifest.title) · \(command.title)",
                current: active, confirm: { await self.confirmDesktop($0, in: window) })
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
            if operation.copyAction == true { copyActionFeedback = nil }
            let answer = await delegate.extensionDesktopOperation(operation, url: url, target: delegate.previousApplication) {
                guard active() else { return false }
                if operation.kind == .paste, let token = operation.target { return self.resolveDesktopFile(token) == url }
                return true
            }
            guard operation.copyAction == true else { return answer }
            guard answer != nil, active() else { return nil }
            let receipt = UUID()
            copyActionFeedback = .init(id: receipt, visit: visit, page: pageID, current: current)
            struct Receipt: Encodable { let receipt: UUID }
            return try? JSONEncoder().encode(Receipt(receipt: receipt))
        case .clipboardHistory, .trash:
            return await delegate.extensionDesktopConsent(action, title: command.title, resolveFile: resolveDesktopFile,
                issueHistoryFile: { Delegate.issueExtensionHistoryFile($0, selection: &self.externalSelection) },
                confirm: { await self.confirmDesktop($0, in: window) }, current: active)
        }
    }

    private func finishCopyAction(in frame: Frame) {
        guard let pending = LauncherCopyFeedback.take(&copyActionFeedback, id: frame.detail.copyActionReceipt,
                                                     visit: frame.id) else { return }
        Task { @MainActor [weak self] in
            guard let self, let delegate = self.delegate, delegate.model.pageID == self.id,
                  let latest = self.frame,
                  pending.canPresent(visit: self.visit, page: latest.detail.pageID, revision: frame.revision,
                                     activeRevision: latest.revision, visible: delegate.window?.isVisible == true,
                                     unobstructed: latest.detail.confirmation == nil && self.aiApproval.pending == nil)
            else { return }
            delegate.completeLauncherCopy(written: true, message: "已复制到剪贴板", reason: "extensionCopyAction")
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

    private func chooseFiles(_ fieldID: String, from source: Frame) {
        guard chooser == nil, let current = frame, visit == source.id, current.id == source.id,
              current.revision == source.revision, delegate?.model.pageID == id,
              aiApproval.pending == nil, picking == nil, current.detail.confirmation == nil,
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
                guard response == .OK, !panel.urls.isEmpty, self.delegate?.window === window,
                      self.visit == current.id, self.frame?.detail.pageID == current.detail.pageID,
                      self.frame?.detail.form?.fields.first(where: { $0.id == fieldID })?.filePicker == options else { return }
                self.setFiles(fieldID, urls: panel.urls, from: current)
            }
        }
    }

    private func setFiles(_ fieldID: String, urls: [URL], from source: Frame) {
        guard let frame, visit == source.id, frame.id == source.id,
              frame.detail.pageID == source.detail.pageID, delegate?.model.pageID == id,
              aiApproval.pending == nil, picking == nil, frame.detail.confirmation == nil,
              delegate?.window?.isVisible == true,
              let options = frame.detail.form?.fields.first(where: { $0.id == fieldID })?.filePicker,
              !urls.isEmpty || frame.revision == source.revision,
              fieldEvents.count < 96 || fieldEvents.last(where: { $0.id == fieldID })?.kind == .edit,
              let refs = fileSelection.applyPickerResult(urls, field: fieldID, options: options) else { return }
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
            guard case .text(let text) = value, text.utf8.count <= 1024 else { return }
            if kind == .edit, let prior = draft[id], prior.text.utf8.elementsEqual(text.utf8) { return }
            if field.secure == nil || (kind == .edit && !field.observesChange) {
                if kind == .edit && field.secure?.controlled != true { draft[id] = value }
                return
            }
        }
        // SwiftUI can write back unchanged text during focus transitions.
        if kind == .edit, field.kind == .text, let prior = draft[id], prior.text.utf8.elementsEqual(value.text.utf8) { return }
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
        if kind == .edit, submitID == nil, field.kind == .text || field.kind == .area || field.kind == .password {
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
        if let previous, let field = form.fields.first(where: { $0.id == previous }), field.observesBlur {
            editForm(previous, value: draft[previous] ?? field.initial, kind: .blur)
        }
        if let current, let field = form.fields.first(where: { $0.id == current }), field.observesFocus == true {
            editForm(current, value: draft[current] ?? field.initial, kind: .focus)
        }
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
                submitID = nil
                for field in form.fields where field.kind == .password && field.secure == nil { draft[field.id] = .text("") }
            }
        }
    }

    private struct Content: View {
        @Environment(\.colorScheme) private var colorScheme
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
                                        state.answerConfirmation(true, frame: frame)
                                    }.buttonStyle(.borderedProminent)
                                }
                            }.accessibilityAddTraits(.isModal)
                        }
                    } else if let form = frame.detail.form {
                        MacOSLauncherExtensionForm(form: form, values: state.draft,
                            change: { state.editForm($0, value: $1) },
                            focusChanged: { state.formFocusChanged(from: $0, to: $1, frame: frame) },
                            open: { _ = state.openLink($0, frame: frame) }, submit: {
                                guard state.frame?.id == frame.id, state.frame?.revision == frame.revision else { return }
                                state.activatePrimary()
                            }, selectFiles: { state.chooseFiles($0, from: frame) },
                            clearFiles: { state.setFiles($0, urls: [], from: frame) }, selectedFiles: state.selectedFiles)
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
                            document(markdown: detail.markdown, metadata: MacOSLauncherExtensionPage.listDetailMetadata(detail.metadata),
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
            let source = state.frame
            let fits = Dictionary(uniqueKeysWithValues: list.sections.flatMap { section in
                section.rows.map { ($0.id, section.grid?.fit ?? grid.fit) }
            })
            return ResultGrid(sections: sections,
                selection: Binding(get: { state.gridSelection(list, sections: sections) },
                                   set: { if let id = $0?.itemID { state.select(id) } }),
                columnCount: grid.columns, showsCounts: false, contentInset: MacOSLauncherExtensionPage.gridInsets[grid.inset] ?? 8,
                tileAspectRatio: grid.aspectRatio, reachedEnd: { state.loadMore(endingAt: $0.id) },
                caption: { $0.gridTitle }, captionSubtitle: { $0.subtitle },
                itemTitle: { row in
                    let label = [row.gridTitle, row.subtitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
                    return label.isEmpty ? row.title : label
                },
                itemTooltip: { $0.gridTooltip }, onPointerClick: { state.activateExtensionRow($0.id, from: source) }) { row in
                    ExtensionGridItemMedia(row: row, access: state.artwork, cache: state.images,
                                           fills: fits[row.id] == "fill")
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
            let source = state.frame
            return ForEach(rows) { row in
                ResultListButton(id: row.id, action: { state.activateExtensionRow(row.id, from: source) }) {
                    ResultListRow(selected: row.id == list.selected, icon: {
                        art(row.icon, fallback: "doc.text")
                    }, content: {
                        HStack(spacing: 8) {
                            Text(row.title).font(VisualStyle.rowText).lineLimit(1)
                            if let subtitle = row.subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            Spacer(minLength: 2)
                            ForEach(Array((row.accessories ?? []).enumerated()), id: \.offset) { _, item in
                                ExtensionListAccessoryView(item: item, access: state.artwork, cache: state.images)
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
                else if markdown.isEmpty {
                    reading {
                        VStack(alignment: .leading, spacing: 12) {
                            if loading { ProgressView().controlSize(.small) }
                            metadataRows(metadata, frame: frame)
                        }
                    }
                }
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
                                    ExtensionMetadataLabelValue(row: row)
                                }
                            case .link:
                                ExtensionMetadataLinkValue(row: row) { target in
                                    _ = state.openLink(target, frame: frame)
                                }
                            case .tags:
                                ExtensionMetadataTagFlow(tags: row.tags ?? [], access: state.artwork, cache: state.images) { id in
                                    if state.actionsReady(frame) { state.send(.tag(id), frame: frame) }
                                }
                            case .separator: EmptyView()
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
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
                            .keyboardShortcut(primary.shortcut.flatMap(MacOSLauncherExtensionPage.keyboardShortcut))
                    }
                    if let secondary = toast.secondary {
                        Button(secondary.title) { state.send(.toastAction(secondary.id), frame: frame) }
                            .keyboardShortcut(secondary.shortcut.flatMap(MacOSLauncherExtensionPage.keyboardShortcut))
                    }
                }
            }.padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

/// Rendering is passive; the owning page rechecks its session and URL before opening.
struct ExtensionFormLinkAccessory: View {
    let link: MacOSReviewedViewSession.FormSnapshot.LinkAccessory
    let activate: () -> Void
    var body: some View {
        Button(action: activate) {
            Label(link.text ?? link.target, systemImage: "link").lineLimit(1)
                .padding(.horizontal, 6)
                .frame(minWidth: 32, minHeight: 28)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).frame(maxWidth: 180, alignment: .trailing).help(link.target)
    }
}

struct ExtensionListAccessoryView: View {
    let item: MacOSReviewedViewSession.ListSnapshot.Row.Accessory
    let access: MacOSReviewedViewSession.ArtworkAccess?
    let cache: ExtensionPageImageCache
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 3) {
            if let icon = item.icon { ExtensionPageIcon(artwork: icon, access: access, cache: cache, size: 14) }
            if let tag = item.tag ?? item.tagDate?.formatted(date: .abbreviated, time: .omitted) {
                let tint = colorScheme == .dark ? item.tagDarkColor ?? item.tagColor : item.tagColor ?? item.tagDarkColor
                ExtensionTagPill(color: ExtensionPageIcon.color(tint) ?? .secondary, verticalInset: 1) {
                    Text(tag).lineLimit(1)
                }
            }
            if let text = item.text {
                let tint = MacOSLauncherExtensionPage.accessoryTint(item, dark: colorScheme == .dark)
                Text(text).font(.caption).lineLimit(1)
                    .foregroundStyle(ExtensionPageIcon.color(tint) ?? .secondary)
            }
            if let date = item.date {
                Text(date, format: .relative(presentation: .numeric))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }.help(item.tooltip ?? item.text ?? item.tag ?? "")
    }
}

/// Shared passive badge used by extension list accessories and metadata.
struct ExtensionTagPill<Label: View>: View {
    let color: Color
    var verticalInset: CGFloat = 3
    @ViewBuilder let label: () -> Label

    var body: some View {
        label()
            .font(.caption)
            .padding(.horizontal, 6)
            .padding(.vertical, verticalInset)
            .foregroundStyle(color)
            .background(color.opacity(0.12), in: Capsule())
    }
}

/// Shared rendering for extension metadata tags. The caller owns action admission.
struct ExtensionMetadataTagFlow: View {
    let tags: [MacOSReviewedViewSession.Metadata.Tag]
    let access: MacOSReviewedViewSession.ArtworkAccess?
    let cache: ExtensionPageImageCache
    let action: (String) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        FocusFlowLayout {
            ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                let tint = colorScheme == .dark ? tag.darkColor ?? tag.color : tag.color ?? tag.darkColor
                let color = ExtensionPageIcon.color(tint) ?? .secondary
                let label = ExtensionTagPill(color: color) {
                    HStack(spacing: 3) {
                        if let icon = tag.icon { ExtensionPageIcon(artwork: icon, access: access, cache: cache, size: 14) }
                        Text(tag.text)
                    }
                }
                if let id = tag.actionID {
                    Button { action(id) } label: { label }.buttonStyle(.plain)
                } else { label }
            }
        }
    }
}
