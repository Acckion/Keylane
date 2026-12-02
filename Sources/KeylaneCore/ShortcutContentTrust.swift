import Foundation

/// Local proof for persisted executable definitions that can arrive through sync.
/// No proof, generation or approval is part of a module's transport payload.
public final class ShortcutContentTrust {
    public struct Proof: Codable, Equatable {
        public let version: String
        public let summary: String
    }
    private struct Record: Codable { let generation: UUID; let digest: String? }
    private struct Approval: Codable { let binding: Shortcut; let version: String }
    private struct State: Codable {
        var records: [String: Record] = [:]
        var approvals: [String: Approval] = [:]
    }
    private struct Definition {
        let payload: Data
        let summary: String
        var dependencies: [String] = []
    }
    private struct LinkBody: Codable {
        let template: String
        let usesDynamicPlaceholders: Bool?
        let openingApplicationID: String?
    }
    public static let storageKey = "sync.shortcutContentTrust"
    public static let windowStorageKey = "windowManagement.customActions"
    public static let windowPrefix = "window-custom:"
    private struct Cache {
        let links: Data?
        let linksPresent: Bool
        let legacy: String?
        let windows: Data?
        let windowsPresent: Bool
        let trust: Data?
        let state: State
        let definitions: [String: Definition]
    }
    private static var caches: [ObjectIdentifier: Cache] = [:]
    private let defaults: UserDefaults
    public init(defaults: UserDefaults) { self.defaults = defaults }
    public static func tracks(_ command: String) -> Bool {
        command == QuicklinkLibrary.legacyID || command.hasPrefix("quicklink:") || command.hasPrefix(windowPrefix)
    }
    public static func linkPayload(_ link: Quicklink) throws -> Data {
        try SyncHash.encode(LinkBody(template: link.template, usesDynamicPlaceholders: link.usesDynamicPlaceholders,
                                     openingApplicationID: link.openingApplicationID))
    }
    public static func windowPayload(_ action: CustomWindowAction) throws -> Data {
        var executable = action
        executable.name = ""; executable.icon = nil // Organization is not executable content.
        return try SyncHash.encode(executable)
    }
    private func definitions(replacing key: String? = nil, with value: Data? = nil) throws -> [String: Definition] {
        func data(_ name: String) -> Data? { name == key ? value : defaults.data(forKey: name) }
        func readLinks() throws -> [Quicklink] {
            let links: [Quicklink]
            if let raw = data(QuicklinkLibrary.storageKey) {
                links = try JSONDecoder().decode(QuicklinkLibrary.self, from: raw).links
            } else if key != QuicklinkLibrary.storageKey, defaults.object(forKey: QuicklinkLibrary.storageKey) != nil {
                throw SyncError.invalidData
            } else {
                links = [Quicklink(id: QuicklinkLibrary.legacyID, title: "快捷链接", template:
                    QuicklinkLibrary.legacyTemplate(from: defaults) ?? "https://github.com/Acckion/Keylane")]
            }
            guard Set(links.map(\.id)).count == links.count,
                  links.allSatisfy({ $0.id == QuicklinkLibrary.legacyID || $0.id.hasPrefix("quicklink:") }) else { throw SyncError.invalidData }
            return links
        }
        let links = key == QuicklinkLibrary.storageKey ? try readLinks() : (try? readLinks()) ?? []
        var result: [String: Definition] = [:]
        for link in links {
            result[link.id] = .init(payload: try Self.linkPayload(link),
                summary: "快捷链接：" + link.template + "\n打开方式：" + (link.openingApplicationID ?? "系统默认"))
        }
        func readWindows() throws -> [CustomWindowAction] {
            guard let raw = data(Self.windowStorageKey) else { return [] }
            let archive = try JSONDecoder().decode(WindowActionsArchive.self, from: raw)
            guard archive.isValid else { throw SyncError.invalidData }
            return archive.actions
        }
        let windows = key == Self.windowStorageKey ? try readWindows() : (try? readWindows()) ?? []
        for item in windows {
            let dependencies = (item.windows ?? []).compactMap { entry -> String? in
                if case .quicklink(let id) = entry.argument { return id }; return nil
            }
            result[Self.windowPrefix + item.id.uuidString] = .init(payload: try Self.windowPayload(item),
                summary: "自定义窗口动作／布局：\n" + String(decoding: try Self.windowPayload(item), as: UTF8.self),
                dependencies: Array(Set(dependencies)).sorted())
        }
        return result
    }
    private func load() throws -> State {
        guard let data = defaults.data(forKey: Self.storageKey) else { return .init() }
        return try JSONDecoder().decode(State.self, from: data)
    }
    private func save(_ state: State) throws {
        let data = try SyncHash.encode(state)
        if defaults.data(forKey: Self.storageKey) != data { defaults.set(data, forKey: Self.storageKey) }
    }
    private func reconcile(_ state: inout State, with definitions: [String: Definition]) {
        for command in Set(state.records.keys).union(definitions.keys) {
            let digest = definitions[command].map { SyncHash.digest($0.payload) }
            if state.records[command] == nil || state.records[command]?.digest != digest {
                state.records[command] = .init(generation: UUID(), digest: digest)
                state.approvals[command] = nil
            }
        }
    }
    private func refreshed() throws -> (State, [String: Definition]) {
        let identity = ObjectIdentifier(defaults)
        let links = defaults.data(forKey: QuicklinkLibrary.storageKey), legacy = defaults.string(forKey: QuicklinkLibrary.legacyKey)
        let windows = defaults.data(forKey: Self.windowStorageKey), rawTrust = defaults.data(forKey: Self.storageKey)
        let linksPresent = defaults.object(forKey: QuicklinkLibrary.storageKey) != nil
        let windowsPresent = defaults.object(forKey: Self.windowStorageKey) != nil
        if let old = Self.caches[identity], old.links == links, old.linksPresent == linksPresent,
           old.legacy == legacy, old.windows == windows, old.windowsPresent == windowsPresent, old.trust == rawTrust {
            return (old.state, old.definitions)
        }
        let definitions = try definitions()
        var state = try load()
        reconcile(&state, with: definitions); try save(state)
        if Self.caches.count > 16 { Self.caches.removeAll() }
        Self.caches[identity] = .init(links: links, linksPresent: linksPresent, legacy: legacy,
                                    windows: windows, windowsPresent: windowsPresent,
                                    trust: defaults.data(forKey: Self.storageKey), state: state, definitions: definitions)
        return (state, definitions)
    }
    private func proof(_ command: String, state: State, definitions: [String: Definition], includingSummary: Bool = true) throws -> Proof? {
        guard let item = definitions[command], let own = state.records[command], own.digest != nil else { return nil }
        var identity = [command, own.generation.uuidString, own.digest!]
        var summary = includingSummary ? [item.summary] : []
        for dependency in item.dependencies {
            guard let record = state.records[dependency], let digest = record.digest,
                  let definition = definitions[dependency] else { return nil }
            identity += [dependency, record.generation.uuidString, digest]
            if includingSummary { summary.append("引用 " + dependency + "：\n" + definition.summary) }
        }
        return .init(version: SyncHash.digest(try SyncHash.encode(identity)), summary: summary.joined(separator: "\n"))
    }
    public func current(_ command: String) throws -> Proof? {
        SyncedShortcutInbox.gate.lock(); defer { SyncedShortcutInbox.gate.unlock() }
        let (state, definitions) = try refreshed()
        return try proof(command, state: state, definitions: definitions)
    }
    public func isApproved(_ command: String, binding: Shortcut?, payload: Data? = nil) -> Bool {
        guard Self.tracks(command) else { return true }
        SyncedShortcutInbox.gate.lock(); defer { SyncedShortcutInbox.gate.unlock() }
        do {
            let (state, definitions) = try refreshed()
            guard let binding, let proof = try proof(command, state: state, definitions: definitions, includingSummary: false),
                  let approval = state.approvals[command], approval.binding == binding, approval.version == proof.version else { return false }
            if let payload, definitions[command]?.payload != payload { return false }
            return true
        } catch { return false }
    }
    /// Used when freezing a layout's typed quicklink dependencies. It does not grant
    /// a standalone shortcut; the layout proof separately includes this definition.
    public func matches(_ command: String, payload: Data) -> Bool {
        SyncedShortcutInbox.gate.lock(); defer { SyncedShortcutInbox.gate.unlock() }
        return (try? refreshed().1[command]?.payload) == payload
    }
    public func approvedVersion(_ command: String, payload: Data? = nil) -> String? {
        guard Self.tracks(command) else { return nil }
        SyncedShortcutInbox.gate.lock(); defer { SyncedShortcutInbox.gate.unlock() }
        do {
            let binding = try SyncedShortcutInbox(defaults: defaults).activeBindings()[command]
            let (state, definitions) = try refreshed()
            guard let binding, let approval = state.approvals[command], approval.binding == binding,
                  let current = try proof(command, state: state, definitions: definitions, includingSummary: false),
                  current.version == approval.version else { return nil }
            if let payload, definitions[command]?.payload != payload { return nil }
            return current.version
        } catch { return nil }
    }
    /// Freeze typed link references before starting asynchronous layout operations.
    /// No lock spans the resolver; a reentrant update rejects the whole preparation.
    public func freezeLayout(_ item: CustomWindowAction, resolving: (String) throws -> String) throws -> [WindowLayoutEntry] {
        let command = Self.windowPrefix + item.id.uuidString
        let payload = try Self.windowPayload(item)
        guard let admitted = approvedVersion(command, payload: payload), let windows = item.windows else { throw SyncError.cancelled }
        let frozen = try windows.map { entry -> WindowLayoutEntry in
            var result = entry
            if case .quicklink(let id) = entry.argument { result.argument = .url(try resolving(id)) }
            return result
        }
        guard approvedVersion(command, payload: payload) == admitted else { throw SyncError.cancelled }
        return frozen
    }
    func approve(_ command: String, binding: Shortcut, expected: String?) throws {
        guard Self.tracks(command) else { return }
        let (loaded, definitions) = try refreshed()
        var state = loaded
        guard let current = try proof(command, state: state, definitions: definitions), current.version == expected else { throw SyncError.cancelled }
        state.approvals[command] = .init(binding: binding, version: current.version)
        try save(state)
    }
    /// Recording a chord may carry an existing recognition to a new chord. It
    /// cannot mint recognition for the latest definition just because it exists.
    func rebindRecognized(_ command: String, from previous: Shortcut?, to next: Shortcut?) throws {
        guard Self.tracks(command) else { return }
        let (loaded, definitions) = try refreshed()
        var state = loaded
        if let previous, let next, let old = state.approvals[command], old.binding == previous,
           let current = try proof(command, state: state, definitions: definitions, includingSummary: false),
           current.version == old.version {
            state.approvals[command] = .init(binding: next, version: old.version)
        } else { state.approvals[command] = nil }
        try save(state)
    }
    func removeApproval(_ command: String) throws {
        guard Self.tracks(command) else { return }
        var state = try load(); state.approvals[command] = nil; try save(state)
    }
    public func invalidateApprovals() throws {
        SyncedShortcutInbox.gate.lock(); defer { SyncedShortcutInbox.gate.unlock() }
        var state = try load(); state.approvals = [:]; try save(state)
    }
    /// Version changes are persisted before content, under the same local gate.
    /// A crash between writes leaves the old proof invalid, never implicitly trusted.
    public func writeDefinitions(_ key: String, data: Data) throws {
        SyncedShortcutInbox.gate.lock(); defer { SyncedShortcutInbox.gate.unlock() }
        guard key == QuicklinkLibrary.storageKey || key == Self.windowStorageKey else { throw SyncError.invalidData }
        var (state, _) = try refreshed()
        let next = try definitions(replacing: key, with: data)
        reconcile(&state, with: next); try save(state)
        defaults.set(data, forKey: key)
        NotificationCenter.default.post(name: .keylaneShortcutContentChanged, object: defaults)
    }
}
public extension Notification.Name {
    static let keylaneShortcutContentChanged = Notification.Name("org.keylane.shortcut-content.changed")
}
