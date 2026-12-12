import Foundation

/// First-party, per-invocation mapping from an exact virtual database name to a
/// previously picked file. This type is not wired to guest paths or admission.
@MainActor package final class MacOSReviewedSQLiteReferenceController {
    package struct Scope: Equatable, Sendable {
        package let installationID: UUID
        package let commandID: String
        package let invocationID: UUID
        package let generation: UInt64

        package init(installationID: UUID, commandID: String, invocationID: UUID, generation: UInt64) {
            self.installationID = installationID
            self.commandID = commandID
            self.invocationID = invocationID
            self.generation = generation
        }
        package static func == (lhs: Scope, rhs: Scope) -> Bool {
            lhs.installationID == rhs.installationID && lhs.invocationID == rhs.invocationID &&
                lhs.generation == rhs.generation && lhs.commandID.utf8.elementsEqual(rhs.commandID.utf8)
        }
        fileprivate var valid: Bool {
            let zero = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
            return installationID != zero && invocationID != zero && generation > 0 &&
                !commandID.isEmpty && commandID.utf8.count <= 256 &&
                !commandID.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        }
    }

    package struct Lease: Equatable, Sendable {
        fileprivate let nonce: UUID
        fileprivate let scope: Scope
        fileprivate let name: String
    }
    private final class Validity: @unchecked Sendable {
        private let lock = NSLock()
        private var active = true
        func isActive() -> Bool { lock.withLock { active } }
        func invalidate() { lock.withLock { active = false } }
    }
    private struct Entry {
        let lease: Lease
        let validity: Validity
        let read: @Sendable () -> Data?
        /// Host-owned, memory-only check of selection, ticket and UI/session life.
        let isCurrent: @MainActor @Sendable () -> Bool
    }
    private var entry: Entry?
    private let beforeRead: @Sendable () async -> Void
    private let willRead: @Sendable () -> Void
    private let afterRead: @Sendable () async -> Void

    package convenience init() { self.init(beforeRead: {}, willRead: {}, afterRead: {}) }
    // Internal scheduling hooks make revocation-before-I/O deterministic in tests.
    init(beforeRead: @escaping @Sendable () async -> Void, willRead: @escaping @Sendable () -> Void,
         afterRead: @escaping @Sendable () async -> Void = {}) {
        self.beforeRead = beforeRead
        self.willRead = willRead
        self.afterRead = afterRead
    }

    /// Called by first-party UI after an explicit selection, never by guest JS.
    /// The host's isCurrent closure must be memory-only and must cover ticket,
    /// command, installation generation, session visibility and selected token.
    @discardableResult package func bind(scope: Scope, virtualName: String,
        selection: MacOSReviewedFileSelection, token: String,
        isCurrent: @escaping @MainActor @Sendable () -> Bool) -> Bool {
        guard scope.valid, Self.validVirtualName(virtualName), selection.containsCurrentToken(token),
              let read = selection.prepareSQLite(token: token), isCurrent() else { return false }
        entry?.validity.invalidate()
        entry = .init(lease: .init(nonce: UUID(), scope: scope, name: virtualName), validity: Validity(), read: read, isCurrent: isCurrent)
        return true
    }

    /// Only checks the in-memory lease. It never opens a file or inspects metadata.
    package func isKnown(scope: Scope, virtualName: String) -> Bool {
        guard let entry, entry.lease.scope == scope, entry.lease.name.utf8.elementsEqual(virtualName.utf8) else { return false }
        guard entry.isCurrent() else { entry.validity.invalidate(); return false }
        return entry.validity.isActive()
    }

    // Return only the guest alias, never the selected file URL or bookmark.
    func activeAlias(scope: Scope) -> String? {
        guard let name = entry?.lease.name, isKnown(scope: scope, virtualName: name) else { return nil }
        return name
    }

    package func prepare(scope: Scope, virtualName: String) -> Lease? {
        guard isKnown(scope: scope, virtualName: virtualName) else { return nil }
        return entry?.lease
    }

    /// Revalidate immediately before I/O and again on the main actor after it.
    /// Cancellation, rebinding and retirement all discard any returned bytes.
    package func read(_ lease: Lease) async -> Data? {
        guard let entry, entry.lease == lease, entry.isCurrent(), !Task.isCancelled else { return nil }
        let reader = entry.read, beforeRead = beforeRead, willRead = willRead, afterRead = afterRead
        let task = Task.detached { [weak self] () -> Data? in
            await beforeRead()
            guard !Task.isCancelled, await self?.isLive(lease) == true, !Task.isCancelled else { return nil }
            willRead()
            let result = reader()
            await afterRead()
            return result
        }
        return await withTaskCancellationHandler {
            let value = await task.value
            guard !Task.isCancelled, isLive(lease) else { return nil }
            return value
        } onCancel: { task.cancel() }
    }

    /// Safe to call from the broker's nonisolated delivery path. Hosts must
    /// synchronously revoke when the bound selection or visit is retired.
    func publicationCheck(_ lease: Lease) -> (@Sendable () -> Bool)? {
        guard isLive(lease), let entry else { return nil }
        let validity = entry.validity
        return { validity.isActive() }
    }

    package func revoke() { entry?.validity.invalidate(); entry = nil }

    /// An older run may finish after a replacement was bound; do not revoke it.
    package func revoke(scope: Scope) {
        guard entry?.lease.scope == scope else { return }
        revoke()
    }

    func hasBinding(scope: Scope) -> Bool {
        guard let entry, entry.lease.scope == scope else { return false }
        return isLive(entry.lease)
    }

    private func isLive(_ lease: Lease) -> Bool {
        guard let entry, entry.lease == lease, entry.validity.isActive() else { return false }
        guard entry.isCurrent() else { entry.validity.invalidate(); return false }
        return true
    }

    /// A first-party declaration is an exact lexical name, not an authorization
    /// to open a guest path. Preserve a leading `//` because some extensions
    /// construct it from virtual homedir `/`; it is never canonicalized.
    nonisolated static func validVirtualName(_ name: String) -> Bool {
        guard name.hasPrefix("/"), name.utf8.count <= 1025,
              !name.contains("\\"), !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return false }
        let body = name.hasPrefix("//") ? String(name.dropFirst(2)) : String(name.dropFirst())
        guard !body.isEmpty, body.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return false }
        let first = body.split(separator: "/").first.map(String.init)?.lowercased()
        return first != "assets" && first != "support" && first != "selection" && first != "users"
    }
}
