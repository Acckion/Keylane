import Foundation
import os

/// The initial view wire contract is independent of the React renderer. Only
/// native host events are sent to the guest, and only bounded view data returns.
package enum MacOSReviewedViewSession {
    package static let capability = "view.render"
    package static let selectedSQLite = "data.sqlite.selection.read"
    static let supported = MacOSNoViewCapabilities.navigation.union(MacOSNoViewCapabilities.lifecycle).union(MacOSReviewedDesktopAction.capabilities).union(MacOSReviewedDesktopAction.queryCapabilities).union(MacOSReviewedDesktopAction.Creation.capabilities).union([
        capability, "oauth.authorize", MacOSNoViewCapabilities.timers, MacOSNoViewCapabilities.diagnostics, MacOSNoViewCapabilities.osMetrics,
        MacOSNoViewCapabilities.osProfile, MacOSNoViewCapabilities.osCPU, MacOSNoViewCapabilities.osInterfaces, MacOSNoViewCapabilities.processIdentity, "files.select", MacOSNoViewCapabilities.toast, MacOSNoViewCapabilities.clipboard, MacOSNoViewCapabilities.preferences, MacOSNoViewCapabilities.openPreferences, MacOSReviewedRaycastCache.capability, MacOSReviewedRaycastLocalStorage.capability,
        MacOSReviewedRaycastAssets.capability, MacOSNoViewCapabilities.sqlite, selectedSQLite, MacOSReviewedHTTP.capability, MacOSReviewedHTTP.writeCapability,
        MacOSReviewedHTTP.authenticationCapability, MacOSReviewedAIAsk.capability
    ])

    static func canRun(_ capabilities: Set<String>) -> Bool {
        #if KEYLANE_LOCAL_STORE_TEST
        var capabilities = capabilities
        capabilities.remove(TrialEditorRecents.capability)
        if capabilities.contains("desktop.applications.read") { capabilities.remove("desktop.applications.launch") }
        if capabilities.contains(MacOSNoViewCapabilities.selectedPreferences) {
            return capabilities.contains(capability) && capabilities.contains(MacOSNoViewCapabilities.preferences)
                && capabilities.subtracting([MacOSNoViewCapabilities.selectedPreferences]).isSubset(of: supported)
        }
        #endif
        return capabilities.contains(capability) && capabilities.isSubset(of: supported)
    }

    package struct Presentation: Sendable {
        package let mailbox: Mailbox
        private let isActive: @MainActor @Sendable () -> Bool
        let clearSearch: (@MainActor @Sendable (_ revision: Int, _ forceScrollToTop: Bool) -> Void)?
        private let artwork: @MainActor @Sendable (ArtworkAccess) -> Void
        let prepareSQLite: @MainActor @Sendable (String) -> (@Sendable () -> Data?)?
        let directoryAliases: @MainActor @Sendable () -> [MacOSReviewedFileSelection.DirectoryAlias]
        let sqliteVirtualReference: MacOSReviewedSQLiteReferenceController?
        let bindSQLiteVirtualScope: @MainActor @Sendable (MacOSReviewedSQLiteReferenceController.Scope) -> Bool
        let isSQLiteSelectionCurrent: @MainActor @Sendable (String) -> Bool
        let prepareFileRead: @MainActor @Sendable (String) -> (@Sendable () -> Data?)?
        let resolveFile: @MainActor @Sendable (String) -> URL?
        let desktop: @MainActor @Sendable (MacOSReviewedDesktopAction, URL?, @escaping @Sendable () -> Bool) -> Void
        let desktopInteraction: @MainActor @Sendable (MacOSReviewedDesktopAction.Interaction, @escaping @Sendable () -> Bool) async -> Data?
        let desktopQuery: @MainActor @Sendable (MacOSReviewedDesktopAction.Query, URL?) -> Data?
        let aiAsk: MacOSReviewedAIAsk?
        private let publish: @MainActor @Sendable (Detail, Int) -> Void

        package init(mailbox: Mailbox, isActive: @escaping @MainActor @Sendable () -> Bool = { true },
                     clearSearch: (@MainActor @Sendable (Int, Bool) -> Void)? = nil,
                     artwork: @escaping @MainActor @Sendable (ArtworkAccess) -> Void = { _ in },
                     prepareSQLite: @escaping @MainActor @Sendable (String) -> (@Sendable () -> Data?)? = { _ in nil },
                     directoryAliases: @escaping @MainActor @Sendable () -> [MacOSReviewedFileSelection.DirectoryAlias] = { [] },
                     sqliteVirtualReference: MacOSReviewedSQLiteReferenceController? = nil,
                     bindSQLiteVirtualScope: @escaping @MainActor @Sendable (MacOSReviewedSQLiteReferenceController.Scope) -> Bool = { _ in false },
                     isSQLiteSelectionCurrent: @escaping @MainActor @Sendable (String) -> Bool = { _ in false },
                     prepareFileRead: @escaping @MainActor @Sendable (String) -> (@Sendable () -> Data?)? = { _ in nil },
                     resolveFile: @escaping @MainActor @Sendable (String) -> URL? = { _ in nil },
                     desktop: @escaping @MainActor @Sendable (MacOSReviewedDesktopAction, URL?, @escaping @Sendable () -> Bool) -> Void = { _, _, _ in },
                     desktopInteraction: @escaping @MainActor @Sendable (MacOSReviewedDesktopAction.Interaction, @escaping @Sendable () -> Bool) async -> Data? = { _, _ in nil },
                     desktopQuery: @escaping @MainActor @Sendable (MacOSReviewedDesktopAction.Query, URL?) -> Data? = { _, _ in nil },
                     aiAsk: MacOSReviewedAIAsk? = nil,
                     publish: @escaping @MainActor @Sendable (Detail, Int) -> Void) {
            self.mailbox = mailbox
            self.isActive = isActive
            self.publish = publish
            self.prepareFileRead = prepareFileRead
            self.prepareSQLite = prepareSQLite
            self.directoryAliases = directoryAliases
            self.sqliteVirtualReference = sqliteVirtualReference
            self.bindSQLiteVirtualScope = bindSQLiteVirtualScope
            self.isSQLiteSelectionCurrent = isSQLiteSelectionCurrent
            self.resolveFile = resolveFile
            self.desktop = desktop
            self.desktopQuery = desktopQuery
            self.desktopInteraction = desktopInteraction
            self.aiAsk = aiAsk
            self.clearSearch = clearSearch
            self.artwork = artwork
        }

        @MainActor func publishArtwork(_ access: ArtworkAccess) { if isActive() { artwork(access) } }
        @MainActor func isVisible() -> Bool { isActive() }

        @MainActor func publishIfVisible(_ detail: Detail, _ revision: Int, commit: () throws -> Void) rethrows -> Bool {
            guard isActive() else { return false }
            try commit()
            publish(detail, revision)
            return true
        }
    }

    @TaskLocal package static var presentation: Presentation?

    package struct Detail: Decodable, Equatable, Sendable {
        struct TimerOp: Decodable, Equatable, Sendable {
            let id: UInt32
            let delay: Double?
            let cancel: Bool?

            var delayNanoseconds: UInt64? {
                guard let delay, delay.isFinite, (0...60_000).contains(delay) else { return nil }
                return UInt64((delay * 1_000_000).rounded(.up))
            }
        }
        package struct Action: Decodable, Equatable, Sendable {
            package enum Style: String, Decodable, Sendable { case regular, destructive }
            package let id: String
            package let title: String
            package let copyAction: Bool?
            package let style: Style
            package let children: [Action]?
            package let searchable: Bool?
            package let filtering: Bool?
            package let throttle: Bool?
            package let autoFocus: Bool?
            package let opensSubmenu: Bool?
            package let isLoading: Bool?
            package let group: Int?
            package let sectionTitle: String?
            package let shortcut: Shortcut?
            package let icon: Artwork?
            package let submitsForm: Bool?
            package let date: DateField?

            func leaf(_ key: String) -> Action? {
                if let children { return children.lazy.compactMap { $0.leaf(key) }.first }
                return id == key ? self : nil
            }

            package struct Shortcut: Decodable, Equatable, Sendable {
                package let key: String
                package let modifiers: [String]

                var isValid: Bool {
                    !modifiers.isEmpty && modifiers.count <= 4
                        && Set(modifiers).count == modifiers.count
                        && Set(modifiers).isSubset(of: ["cmd", "ctrl", "opt", "shift"])
                        && (Self.special.contains(key) || (key.utf8.count == 1 && key.utf8.allSatisfy { (32...126).contains($0) }))
                }
                private static let special: Set<String> = [
                    "return", "enter", "escape", "delete", "deleteForward", "tab",
                    "arrowUp", "arrowDown", "arrowLeft", "arrowRight", "pageUp", "pageDown", "home", "end", "space"
                ]
            }

            func allowsSearch(_ actionID: String) -> Bool {
                guard let children else { return false }
                return (id == actionID && searchable == true) || children.contains { $0.allowsSearch(actionID) }
            }

            func allowsSubmenuOpen(_ actionID: String) -> Bool {
                guard let children else { return false }
                return (id == actionID && opensSubmenu == true) || children.contains { $0.allowsSubmenuOpen(actionID) }
            }

            func allows(_ actionID: String) -> Bool {
                if let children { return children.contains { $0.allows(actionID) } }
                return id == actionID && submitsForm != true && date == nil
            }

            func collectIDs(_ ids: inout Set<String>, depth: Int = 0) -> Bool {
                guard depth <= 3, ids.count < 32, !id.isEmpty, id.utf8.count <= 96,
                      !title.isEmpty, title.utf8.count <= 256, ids.insert(id).inserted,
                      (0...31).contains(group ?? 0), (sectionTitle?.utf8.count ?? 0) <= 256, shortcut?.isValid ?? true, icon?.valid != false,
                      (searchable != true && opensSubmenu != true && isLoading != true && filtering == nil && throttle == nil) || children != nil,
                      (copyAction == nil || (copyAction == true && children == nil && submitsForm != true && date == nil)),
                      date?.valid != false, (submitsForm != true || date == nil),
                      (date == nil && submitsForm != true || children == nil) else { return false }
                guard let children else { return true }
                return (searchable == true || opensSubmenu == true || isLoading == true || !children.isEmpty) && children.allSatisfy { $0.collectIDs(&ids, depth: depth + 1) }
            }
        }
        package struct Confirmation: Decodable, Equatable, Sendable {
            package let title: String
            package let message: String?
            package let acceptTitle: String
            package let cancelTitle: String?
            package let destructive: Bool?
            package let icon: Artwork?
            package let rememberUserChoice: Bool?
        }

        package struct Toast: Decodable, Equatable, Sendable {
            package enum Style: String, Decodable, Sendable { case success, failure, animated }
            package let style: Style?
            package let title: String
            package let message: String?
            package let primary: Action?
            package let secondary: Action?
        }

        package let copyActionReceipt: UUID?
        package let confirmation: Confirmation?
        package let toast: Toast?
        package let depth: Int?
        package let navigationTitle: String?
        package let isLoading: Bool?
        package let markdown: String
        package let metadata: [Metadata]?
        package let list: ListSnapshot?
        package let form: FormSnapshot?
        package let menu: Menu?
        package let pageID: Int?
        package let actions: [Action]
        var diagnostics: [MacOSNoViewCapabilities.Diagnostic] = []
        var exceptionCategories: [MacOSNoViewCapabilities.Diagnostic.Category]? = nil
        let effects: [MacOSNoViewCapabilities.Effect]?
        let dataRequests: [MacOSReviewedDataBroker.Command]?
        let timerOps: [TimerOp]?
        var allowsDesktopAction = false
        var allowsCopyAction = false
        var allowsAIAsk = false
        var storageWrites = StorageWrites(cache: nil, localStorage: nil)

        private enum CodingKeys: String, CodingKey {
            case confirmation, toast, copyActionReceipt, depth, navigationTitle, isLoading, markdown, actions, effects, exceptionCategories, dataRequests, metadata, list, form, menu, pageID, timerOps
        }
    }

    struct ExceptionBudget {
        private var remaining = 16

        mutating func consume(_ categories: [MacOSNoViewCapabilities.Diagnostic.Category]?,
                              capabilities: Set<String>) throws -> [MacOSNoViewCapabilities.Diagnostic] {
            guard let categories else { return [] }
            guard capabilities.contains(MacOSNoViewCapabilities.diagnostics),
                  categories.count <= remaining else { throw Failure.invalidReply }
            remaining -= categories.count
            return categories.map { .init(exceptionCategory: $0, peakResidentBytes: nil, residentBytes: nil) }
        }
    }

    package struct Event: Encodable, Sendable {
        enum Kind: String, Encodable, Sendable { case action, back, confirm, dismiss, toastAction, search, submenuOpen, data, timer, listSelect, listQuery, listDropdown, listDropdownQuery, listMore, tag, formEdit, formBlur, formFocus, formSubmit, pickDate, menuAction, menuRightClick }
        private let kind: Kind
        fileprivate var allowsDesktopAction: Bool { remembered != true && [.action, .formSubmit, .confirm, .toastAction].contains(kind) }
        fileprivate var allowsAIAsk: Bool { kind == .action }
        private let actionID: String?
        private var query: String? = nil
        private var values: [String: FieldValue]? = nil
        private var remembered: Bool? = nil

        package static func action(_ id: String) -> Self { .init(kind: .action, actionID: id) }
        package static let confirm = Self(kind: .confirm, actionID: nil)
        package static let dismiss = Self(kind: .dismiss, actionID: nil)
        package static func rememberedChoice(_ accepted: Bool) -> Self {
            .init(kind: accepted ? .confirm : .dismiss, actionID: nil, remembered: true)
        }
        package static func toastAction(_ id: String) -> Self { .init(kind: .toastAction, actionID: id) }
        package static func search(_ id: String, query: String) -> Self { .init(kind: .search, actionID: id, query: query) }
        package static func submenuOpen(_ id: String) -> Self { .init(kind: .submenuOpen, actionID: id) }
        package static func listSelect(_ id: String?) -> Self { .init(kind: .listSelect, actionID: id) }
        package static func listQuery(_ query: String) -> Self { .init(kind: .listQuery, actionID: nil, query: query) }
        package static func listDropdown(_ id: String) -> Self { .init(kind: .listDropdown, actionID: id) }
        package static func listDropdownQuery(_ query: String) -> Self { .init(kind: .listDropdownQuery, actionID: nil, query: query) }
        package static let listMore = Self(kind: .listMore, actionID: nil)
        package static func tag(_ id: String) -> Self { .init(kind: .tag, actionID: id) }
        package static func formEdit(_ id: String, value: FieldValue, blur: Bool = false) -> Self {
            .init(kind: blur ? .formBlur : .formEdit, actionID: id, values: [id: value])
        }
        package static func formFocus(_ id: String, value: FieldValue) -> Self {
            .init(kind: .formFocus, actionID: id, values: [id: value])
        }
        package static func formSubmit(_ id: String, values: [String: FieldValue]) -> Self {
            .init(kind: .formSubmit, actionID: id, values: values)
        }
        package static func pickDate(_ id: String, value: String) -> Self {
            .init(kind: .pickDate, actionID: id, values: ["date": .text(value)])
        }
        package static func menuAction(_ id: String, rightClick: Bool = false) -> Self {
            .init(kind: rightClick ? .menuRightClick : .menuAction, actionID: id)
        }
        static let data = Self(kind: .data, actionID: nil)
        static func timer(_ id: UInt32) -> Self { .init(kind: .timer, actionID: String(id)) }
        package static let back = Self(kind: .back, actionID: nil)

        fileprivate func selectsCopy(in snapshot: Detail) -> Bool {
            guard kind == .action, let actionID else { return false }
            return snapshot.actions.lazy.compactMap { $0.leaf(actionID) }.first?.copyAction == true
        }

        package func allowed(in snapshot: Detail) -> Bool {
            if let confirmation = snapshot.confirmation {
                return (kind == .confirm || kind == .dismiss) && (remembered != true || confirmation.rememberUserChoice == true)
            }
            switch kind {
            case .back: return true
            case .search:
                guard let actionID, let query, query.utf8.count <= 256 else { return false }
                return snapshot.actions.contains { $0.allowsSearch(actionID) }
            case .submenuOpen:
                guard let actionID else { return false }
                return snapshot.actions.contains { $0.allowsSubmenuOpen(actionID) }
            case .listSelect:
                return snapshot.list.map { list in actionID.map { id in list.rows.contains { $0.id == id } } ?? true } == true
            case .listDropdown:
                return snapshot.list?.dropdown?.options.contains { $0.value == actionID } == true
            case .listQuery:
                return snapshot.list?.observesQuery == true && (query?.utf8.count ?? Int.max) <= 256
            case .listDropdownQuery:
                return snapshot.list?.dropdown?.observesQuery == true && (query?.utf8.count ?? Int.max) <= 256
            case .listMore:
                return snapshot.list?.hasMore == true && snapshot.isLoading != true
            case .tag:
                let metadata = snapshot.list == nil ? snapshot.metadata : snapshot.list?.detail?.metadata
                return metadata?.contains { $0.tags?.contains { $0.actionID == actionID && actionID != nil } == true } == true
            case .formEdit, .formBlur, .formFocus:
                guard let actionID, let values, values.count == 1, let value = values[actionID],
                      let field = snapshot.form?.fields.first(where: { $0.id == actionID }) else { return false }
                if field.kind == .password && (field.secure == nil || (kind == .formEdit && !field.observesChange)) { return false }
                return (kind != .formBlur || field.observesBlur)
                    && (kind != .formFocus || field.observesFocus == true) && field.accepts(value)
            case .formSubmit:
                guard let actionID, let values,
                      snapshot.actions.contains(where: { $0.leaf(actionID)?.submitsForm == true }),
                      snapshot.form?.fields.allSatisfy({ $0.kind == .password || $0.error == nil }) == true else { return false }
                return snapshot.form?.accepts(values) == true
            case .pickDate:
                guard let actionID, let values, values.count == 1, case let .text(value)? = values["date"],
                      let date = snapshot.actions.lazy.compactMap({ $0.leaf(actionID)?.date }).first else { return false }
                return date.accepts(value)
            case .menuAction, .menuRightClick: return actionID.map { snapshot.menu?.contains($0) == true } == true
            case .confirm, .dismiss, .data, .timer: return false
            case .action:
                guard let actionID else { return false }
                return snapshot.actions.contains { $0.allows(actionID) }
            case .toastAction: return [snapshot.toast?.primary, snapshot.toast?.secondary].compactMap { $0 }.contains { $0.id == actionID }
            }
        }
    }

    struct StorageSeed: Encodable {
        let cache: String?
        let localStorage: String?
    }

    struct StorageWrites: Equatable, Sendable {
        let cache: Data?
        let localStorage: Data?

        var requiredCapabilities: Set<String> {
            var capabilities: Set<String> = []
            if cache != nil { capabilities.insert(MacOSReviewedRaycastCache.capability) }
            if localStorage != nil { capabilities.insert(MacOSReviewedRaycastLocalStorage.capability) }
            return capabilities
        }

        func validate(capabilities: Set<String>) throws {
            guard requiredCapabilities.isSubset(of: capabilities) else { throw Failure.invalidReply }
            if let cache { try MacOSReviewedRaycastCache.validate(cache) }
            if let localStorage { try MacOSReviewedRaycastLocalStorage.validate(localStorage) }
        }
    }

    private struct Request: Encodable {
        let session: UUID
        let sequence: Int
        let source: String?
        let capabilities: [String]?
        let storage: StorageSeed?
        let assets: [String: Data]?
        let mode: String?
        let invocation: MacOSReviewedCommandLifecycle.Input?
        let arguments: [String: String]?
        let applicationPaths: [String]?
        let editorSnapshot: [String: String]?
        let identity: [String: String]?
        let preferencesJSON: String?
        let virtualSQLite: Bool?
        let databaseAlias: String?
        let directoryAliases: [String]?
        let selectedLinks: [String: [String: Double]]?
        let viewTimers: Bool?
        let event: Event?
        let data: MacOSReviewedDataBroker.Reply?
    }

    private struct Reply: Decodable {
        let session: UUID
        let sequence: Int
        let snapshot: String
        let cache: Data?
        let localStorage: Data?
    }

    enum Failure: Error { case invalidReply, invalidEvent, retired }

    package final class Mailbox: Sendable {
        package enum Selection: Sendable { case action(Event), finish }
        private struct State: Sendable {
            var revision: Int?
            var selection: Selection?
            var reusableMenu = false
        }
        package init() {}

        private let state = OSAllocatedUnfairLock(initialState: State())

        fileprivate func open(revision: Int, reusableMenu: Bool) {
            state.withLock { $0 = State(revision: revision, reusableMenu: reusableMenu) }
        }

        // A background ticket cannot be promoted to interactive privileges.
        // Effectful commands still need separate foreground admission.
        package func submitMenuClick(_ id: String, rightClick: Bool, revision: Int) -> Bool {
            state.withLock {
                guard $0.reusableMenu, $0.revision == revision, $0.selection == nil else { return false }
                $0.selection = .action(.menuAction(id, rightClick: rightClick))
                return true
            }
        }

        @discardableResult package func submit(_ selection: Selection, revision: Int) -> Bool {
            state.withLock {
                guard $0.revision == revision, $0.selection == nil else { return false }
                $0.selection = selection
                return true
            }
        }

        fileprivate func take() -> Selection? {
            state.withLock {
                guard let selection = $0.selection else { return nil }
                $0 = State()
                return selection
            }
        }

        fileprivate func reserveDataFrame() -> Bool {
            state.withLock {
                guard $0.revision != nil, $0.selection == nil else { return false }
                $0 = State()
                return true
            }
        }

        fileprivate func close() { state.withLock { $0 = State() } }
    }

    static func run(helper: URL, source: String, process: MacOSOwnedHelperProcess, timeout: Duration,
                    ownership: Int32? = nil, capabilities: Set<String> = [], storage: StorageSeed? = nil, assets: [String: Data]? = nil,
                    launch: StoreGuestLaunchContext = .init(), applicationPaths: [String] = [], editorSnapshot: [String: String]? = nil, identity: [String: String] = [:], preferencesJSON: String? = nil,
                    virtualSQLite: Bool = false, databaseAlias: String? = nil, directoryAliases: [MacOSReviewedFileSelection.DirectoryAlias] = [],
                    timerTicket: StoreGuestRunTicket? = nil, broker: MacOSReviewedDataBroker? = nil, mailbox: Mailbox, isCurrent: @escaping () -> Bool,
                    canAdvance: @escaping (Int) -> Bool = { _ in true },
                    publish: @escaping (Detail, Int) throws -> Void) throws {
        let names = directoryAliases.map(\.name)
        var selectedLinks = [String: [String: Double]]()
        if directoryAliases.contains(where: \.hasLinks) {
            guard launch.mode == .view, capabilities.isSuperset(of: ["files.select", "files.selection.read"]),
                  names.count <= 16, Set(names).count == names.count else { throw Failure.invalidEvent }
            for alias in directoryAliases where alias.hasLinks {
                guard isCurrent(), !Task.isCancelled else { throw Failure.retired }
                guard let snapshot = alias.loadLinks(), selectedLinks.count + snapshot.count <= 16,
                      names.allSatisfy({ snapshot[$0] == nil }) else { throw Failure.invalidEvent }
                selectedLinks.merge(snapshot) { old, _ in old }
            }
        }
        let viewTimers = timerTicket != nil
        func timerAuthorized() -> Bool { timerTicket?.allowsEffect(MacOSNoViewCapabilities.timers) ?? true }
        guard timerAuthorized() else { throw Failure.retired }
        if let timerTicket {
            guard launch.mode == .view, timerTicket.launchContext.mode == .view, capabilities.contains(MacOSNoViewCapabilities.timers),
                  timerTicket.capabilities.contains(capability) else { throw Failure.invalidEvent }
        }
        let session = UUID()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let decoder = JSONDecoder()
        func message(sequence: Int, source: String? = nil, event: Event? = nil,
                     data: MacOSReviewedDataBroker.Reply? = nil) throws -> Data {
            var bytes = try encoder.encode(Request(session: session, sequence: sequence, source: source,
                capabilities: source == nil ? nil : capabilities.sorted(), storage: source == nil ? nil : storage, assets: source == nil ? nil : assets,
                mode: source == nil ? nil : launch.mode == .noView ? "view" : launch.mode.rawValue,
                invocation: source == nil ? nil : launch.invocation, arguments: source == nil ? nil : launch.arguments,
                applicationPaths: source == nil || applicationPaths.isEmpty ? nil : applicationPaths,
                editorSnapshot: source == nil ? nil : editorSnapshot,
                identity: source == nil ? nil : identity, preferencesJSON: source == nil ? nil : preferencesJSON,
                virtualSQLite: source == nil || !virtualSQLite ? nil : true,
                databaseAlias: source != nil && virtualSQLite ? databaseAlias : nil,
                directoryAliases: source != nil && !names.isEmpty ? names : nil,
                selectedLinks: source != nil && !selectedLinks.isEmpty ? selectedLinks : nil,
                viewTimers: source == nil || !viewTimers ? nil : true, event: event, data: data))
            bytes.append(10)
            return bytes
        }

        guard isCurrent(), timerAuthorized() else { throw Failure.retired }
        guard !viewTimers || launch.mode == .view else { throw Failure.invalidEvent }
        defer { mailbox.close() }
        var exceptionBudget = ExceptionBudget()
        var sequence = 0
        var currentDetail: Detail?
        var allowsDesktopAction = false
        var allowsCopyAction = false
        var allowsAIAsk = false
        var completedData: MacOSReviewedDataBroker.Reply?
        var timers = ViewTimerGate(enabled: viewTimers)
        _ = try process.run(helper: helper, input: message(sequence: sequence, source: source),
                            timeout: timeout, outputLimit: 192 * 1024, ownership: ownership, frameInputLimit: capabilities.contains(selectedSQLite) ? 768 * 1024 : 128 * 1024,
                            arguments: ["--reviewed-view-session"], nextFrame: { data in
            guard isCurrent(), timerAuthorized() else { throw Failure.retired }
            let reply = try decoder.decode(Reply.self, from: data)
            guard reply.session == session, reply.sequence == sequence,
                  reply.snapshot.utf8.count <= 32 * 1024 else { throw Failure.invalidReply }
            var detail = try decoder.decode(Detail.self, from: Data(reply.snapshot.utf8))
            let toastActions = [detail.toast?.primary, detail.toast?.secondary].compactMap { $0 }
            let actions = detail.actions + toastActions
            var actionIDs = Set<String>()
            guard (0...15).contains(detail.depth ?? 0), (detail.navigationTitle?.utf8.count ?? 0) <= 256, detail.markdown.utf8.count <= 24 * 1024, detail.actions.count <= 32,
                  (detail.pageID.map { (1...128).contains($0) } ?? true),
                  detail.metadata.map(Document.validMetadata) ?? true,
                  detail.list?.valid != false, detail.form?.valid != false,
                  detail.form?.allowsSecureInputs(for: launch) != false,
                  (capabilities.contains("files.select") || detail.form?.fields.contains { $0.filePicker != nil } != true),
                  (launch.mode == .menuBar) == (detail.menu != nil), detail.menu?.valid != false,
                  (detail.menu == nil || (detail.list == nil && detail.form == nil && detail.actions.isEmpty
                     && detail.confirmation == nil && detail.toast == nil && detail.markdown.isEmpty && detail.metadata == nil)),
                  (detail.form == nil || (detail.pageID != nil && detail.markdown.isEmpty && detail.metadata == nil && detail.list == nil)),
                  (detail.list == nil || (detail.pageID != nil && detail.markdown.isEmpty && detail.metadata == nil)),
                  toastActions.allSatisfy({ $0.children == nil }),
                  detail.confirmation.map({ !$0.title.isEmpty && $0.title.utf8.count <= 256 &&
                      !$0.acceptTitle.isEmpty && $0.acceptTitle.utf8.count <= 128 &&
                      ($0.cancelTitle?.utf8.count ?? 0) <= 128 &&
                      ($0.message?.utf8.count ?? 0) <= 2048 && $0.icon?.valid != false }) ?? true,
                  detail.toast.map({ !$0.title.isEmpty && $0.title.utf8.count <= 256 &&
                      ($0.message?.utf8.count ?? 0) <= 2048 }) ?? true,
                  actions.allSatisfy({ $0.collectIDs(&actionIDs) }) else { throw Failure.invalidReply }
            detail.allowsDesktopAction = allowsDesktopAction
            detail.allowsCopyAction = allowsCopyAction
            detail.allowsAIAsk = allowsAIAsk
            detail.storageWrites = StorageWrites(cache: reply.cache, localStorage: reply.localStorage)
            try detail.storageWrites.validate(capabilities: capabilities)
            guard (detail.timerOps?.count ?? 0) <= 64 else { throw Failure.invalidReply }
            for op in detail.timerOps ?? [] {
                guard viewTimers else { throw Failure.invalidReply }
                if op.cancel == true && op.delay == nil { timers.cancel(id: op.id) }
                else if op.cancel == nil, let delay = op.delayNanoseconds {
                    try timers.schedule(id: op.id, delayNanoseconds: delay)
                }
                else { throw Failure.invalidReply }
            }
            detail.diagnostics = try exceptionBudget.consume(detail.exceptionCategories, capabilities: capabilities)
            detail.exceptionCategories = nil
            currentDetail = detail
            mailbox.open(revision: sequence, reusableMenu: launch.mode == .menuBar &&
                (launch.invocation.type == .userInitiated || capabilities.isSubset(of: [capability, MacOSNoViewCapabilities.preferences])))
            // Publish callbacks enqueue work for the UI rather than awaiting user
            // input on the process supervisor.
            try publish(detail, sequence)
            return .wait
        }, pollFrame: {
            guard isCurrent(), timerAuthorized() else { throw Failure.retired }
            guard canAdvance(sequence) else { return .wait }
            guard let selection = mailbox.take() else {
                if completedData == nil { completedData = broker?.take() }
                guard let reply = completedData else {
                    guard let due = try timers.peekDue(isCurrent: isCurrent(), canAdvance: true, hostBusy: false), mailbox.reserveDataFrame() else { return .wait }
                    guard isCurrent(), timerAuthorized(), timers.consume(due) else { throw Failure.retired }
                    guard sequence < 127 else { throw Failure.invalidEvent }
                    allowsDesktopAction = false; allowsCopyAction = false; allowsAIAsk = false; sequence += 1
                    guard let timerTicket else { throw Failure.retired }
                    return .guardedTimer(try message(sequence: sequence, event: .timer(due.id)), timerTicket)
                }
                guard mailbox.reserveDataFrame() else { return .wait }
                guard sequence < 127 else { throw Failure.invalidEvent }
                allowsDesktopAction = false
                allowsCopyAction = false
                allowsAIAsk = false
                completedData = nil
                sequence += 1
                return .send(try message(sequence: sequence, event: .data, data: reply.checkedForDelivery()))
            }
            switch selection {
            case .finish: return .finish
            case .action(let event):
                guard let currentDetail, sequence < 127, event.allowed(in: currentDetail) else {
                    throw Failure.invalidEvent
                }
                allowsDesktopAction = event.allowsDesktopAction
                allowsCopyAction = event.selectsCopy(in: currentDetail)
                allowsAIAsk = event.allowsAIAsk
                sequence += 1
                return .send(try message(sequence: sequence, event: event))
            }
        })
    }
}
