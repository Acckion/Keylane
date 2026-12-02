import Foundation

/// The sync wire is a desired binding map; the host only registers the separately
/// persisted local map. Receiving a proposal can never change that active map.
public final class SyncedShortcutInbox {
    public struct Candidate: Codable, Equatable, Identifiable {
        public let id: UUID
        public let command: String
        public let shortcut: Shortcut?
        public let localBinding: Shortcut?
        public var invalidReceipt: String?
    }
    public static let storageKey = "sync.shortcutInbox"
    private static let gate = NSRecursiveLock()
    private let defaults: UserDefaults
    public init(defaults: UserDefaults) { self.defaults = defaults }

    public func activeBindings() throws -> [String: Shortcut] {
        Self.gate.lock(); defer { Self.gate.unlock() }
        guard let data = defaults.data(forKey: "shortcuts") else { return ["launcher": .launcher] }
        return try JSONDecoder().decode([String: Shortcut].self, from: data)
    }
    private func stored() throws -> [String: Candidate] {
        guard let data = defaults.data(forKey: Self.storageKey) else { return [:] }
        let result = try JSONDecoder().decode([String: Candidate].self, from: data)
        guard result.count <= 50_000, result.allSatisfy({ $0.key == $0.value.command && !$0.key.isEmpty && $0.key.utf8.count <= 4096 }) else { throw SyncError.invalidData }
        return result
    }
    private func persist(_ value: [String: Candidate]) throws {
        guard value.count <= 50_000 else { throw SyncError.limit }
        let data = try SyncHash.encode(value)
        if defaults.data(forKey: Self.storageKey) != data { defaults.set(data, forKey: Self.storageKey) }
    }
    public func pending() throws -> [Candidate] {
        Self.gate.lock(); defer { Self.gate.unlock() }
        let active = try activeBindings()
        return try stored().values.filter { active[$0.command] == $0.localBinding }.sorted { $0.command < $1.command }
    }
    public func wireBindings() throws -> [String: Shortcut] {
        Self.gate.lock(); defer { Self.gate.unlock() }
        var result = try activeBindings()
        for candidate in try pending() { result[candidate.command] = candidate.shortcut }
        return result
    }
    private func validate(_ shortcut: Shortcut?) throws {
        guard let shortcut else { return }
        let knownModifiers: UInt32 = 256 | 512 | 2048 | 4096
        guard shortcut.isValid, shortcut.modifiers & ~knownModifiers == 0 else { throw ConfigurationError("同步快捷键包含不支持的键位或修饰键。") }
    }
    public func receive(command: String, data: Data?) throws {
        Self.gate.lock(); defer { Self.gate.unlock() }
        guard !command.isEmpty, command.utf8.count <= 4096 else { throw SyncError.invalidData }
        var inbox = try stored()
        let active = try activeBindings()
        let desired: Shortcut?
        do { desired = try data.map { try JSONDecoder().decode(Shortcut.self, from: $0) } }
        catch {
            // Even a rejected revision revokes a previously displayed approval. Keep
            // its wire baseline so its durable intent remains a retry, not a local edit.
            if let old = inbox[command] {
                let receipt = data.map(SyncHash.digest)
                if old.invalidReceipt != receipt {
                    inbox[command] = .init(id: UUID(), command: command, shortcut: old.shortcut, localBinding: old.localBinding, invalidReceipt: receipt)
                    try persist(inbox)
                }
            }
            throw SyncError.invalidData
        }
        if desired == active[command] {
            if inbox.removeValue(forKey: command) != nil { try persist(inbox) }
            return // Already explicitly active locally; no activation or new grant.
        }
        let old = inbox[command]
        if old?.shortcut != desired || old?.localBinding != active[command] || old?.invalidReceipt != nil || old == nil {
            inbox[command] = .init(id: UUID(), command: command, shortcut: desired, localBinding: active[command])
            try persist(inbox)
        }
        // Retain conflicting revisions as unapproved proposals, but preserve the
        // existing category failure/retry behavior and never change active bindings.
        try validate(desired)
        var proposed = active; proposed[command] = desired
        if ShortcutValidation.conflict(in: proposed) != nil { throw ConfigurationError("同步快捷键与本机快捷键冲突，请先在快捷键设置中调整。") }
    }
    public func approve(_ expected: Candidate, activate: ([String: Shortcut]) throws -> Void) throws -> [String: Shortcut] {
        Self.gate.lock(); defer { Self.gate.unlock() }
        var inbox = try stored()
        let active = try activeBindings()
        guard inbox[expected.command] == expected, active[expected.command] == expected.localBinding,
              expected.invalidReceipt == nil else { throw SyncError.cancelled }
        try validate(expected.shortcut)
        var proposed = active; proposed[expected.command] = expected.shortcut
        if let conflict = ShortcutValidation.conflict(in: proposed) { throw ConfigurationError(conflict) }
        inbox[expected.command] = nil
        let bindingData = try SyncHash.encode(proposed), inboxData = try SyncHash.encode(inbox)
        // The host callback only performs synchronous registration, without publishing
        // model/defaults state or reentering this inbox. Failure leaves both maps intact.
        try activate(proposed)
        defaults.set(bindingData, forKey: "shortcuts")
        defaults.set(inboxData, forKey: Self.storageKey)
        return proposed
    }
    public func saveLocal(_ proposed: [String: Shortcut], touched: Set<String> = [],
                          activate: ([String: Shortcut]) throws -> Void) throws {
        Self.gate.lock(); defer { Self.gate.unlock() }
        if let conflict = ShortcutValidation.conflict(in: proposed) { throw ConfigurationError(conflict) }
        // A deliberate local save can repair malformed local preferences. Never
        // carry a damaged approval forward; remote receive/approve remain strict.
        let active = (try? activeBindings()) ?? [:]
        var inbox = (try? stored()) ?? [:]
        let changed = Set(active.keys).union(proposed.keys).filter { active[$0] != proposed[$0] }
        for command in Set(changed).union(touched) { inbox[command] = nil }
        let bindingData = try SyncHash.encode(proposed), inboxData = try SyncHash.encode(inbox)
        try activate(proposed)
        defaults.set(bindingData, forKey: "shortcuts")
        defaults.set(inboxData, forKey: Self.storageKey)
    }
    /// Explicit local configuration imports are applied before host registration.
    public func invalidatePendingAfterImport() throws {
        Self.gate.lock(); defer { Self.gate.unlock() }
        try persist([:])
    }
}
