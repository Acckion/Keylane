import Foundation
import CryptoKit
import Darwin

/// Implemented only by the app-owned signed build verifier, never catalog metadata.
/// A matching caller digest alone does not establish trusted build provenance.
public protocol RaycastStoreArtifactTrust: Sendable {
    func verify(bytes: Data, source: RaycastStoreSource, installationID: UUID) throws -> RaycastStoreTrustedDescription
    /// Terminate/revoke every session older than generation before activation/removal.
    /// Synchronously invalidate live leases under the registry filesystem lock,
    /// before advancing the protected receipt or yielding to the broker.
    func verifyRegistryAccess() throws
    func quarantine(installationID: UUID, before generation: UInt64) throws
    func revoke(installationID: UUID, before generation: UInt64) async throws
}
/// Opt-in only for a verifier with fixed key, recipe and policy for its lifetime.
/// Registry access is checked independently at each transaction. Only the
/// description derived from immutable signed bytes can be reused.
protocol RegistryArtifactVerifier: RaycastStoreArtifactTrust {
    func verifyArtifact(bytes: Data, source: RaycastStoreSource, installationID: UUID) throws -> RaycastStoreTrustedDescription
}

extension RaycastStoreArtifactTrust {
    public func verifyRegistryAccess() throws {}
    public func quarantine(installationID: UUID, before generation: UInt64) throws {}
}
public struct RaycastStoreTrustedDescription: Sendable {
    public let extensionID: String
    public let manifest: RaycastExtensionManifest
    /// Aggregate only, used to verify the persisted installation grant.
    public let requiredCapabilities: Set<String>
    let localArguments: [String: MacOSReviewedRaycastCommand.Entry]
    private let commandCapabilities: [String: Set<String>]?
    let tools: [MacOSReviewedStoreTool.Tool]

    func capabilities(for commandID: String) -> Set<String> {
        guard manifest.commands.contains(where: { $0.id == commandID }) else { return [] }
        if let commandCapabilities { return commandCapabilities[commandID] ?? [] }
        return requiredCapabilities
    }
    var reviewedAICommands: Set<String> {
        guard let commandCapabilities else { return [] }
        return Set(manifest.commands.lazy.filter {
            $0.mode == .view && !$0.disabledByDefault && commandCapabilities[$0.id]?.contains(MacOSReviewedAIAsk.capability) == true
        }.map(\.id))
    }

    // Core verifier factory owns creation; tests use @testable controlled fixtures.
    init(extensionID: String, manifest: RaycastExtensionManifest, requiredCapabilities: Set<String>,
         localArguments: [String: MacOSReviewedRaycastCommand.Entry] = [:],
         commandCapabilities: [String: Set<String>]? = nil, tools: [MacOSReviewedStoreTool.Tool] = []) {
        self.extensionID = extensionID; self.manifest = manifest; self.requiredCapabilities = requiredCapabilities
        self.localArguments = localArguments
        self.commandCapabilities = commandCapabilities
        self.tools = tools
    }
}

/// App-owned, durable compare-and-swap authority, stored outside the registry
/// directory. It must distinguish a new registry from deletion or rollback and
/// never accept a value merely because it was read from the registry file.
public protocol RaycastStoreRegistryAnchor: Sendable {
    func verify(expectedDigest: String?) throws
    func advance(previousDigest: String?, to nextDigest: String) throws
}

/// Injected persistence seam, not the default backend and not a runtime launcher.
/// Only app-owned paths are accepted by the composition root. Ordinary preferences
/// share the anchored transaction; secret values are encrypted separately. Use disposable test roots.
public actor RaycastStoreDiskRegistry {
    public enum Failure: Error, Equatable, Sendable {
        case busy, corrupt, limit, integrity, identity, capability, stale, inactive, missing, anchor, io, preference
        case protectedStateRecovery(RaycastStoreProtectedReceiptState.Recovery)
    }
    /// Opaque signed envelope bytes for the app-owned runner. This is not a durable
    /// authorization: runner capability and generation checks must be repeated at dispatch.
    public struct LaunchArtifact: Sendable {
        public let source: RaycastStoreSource
        public let digest: String
        public let bytes: Data
    }
    private struct OrdinaryPreference: Codable {
        let command: String?
        let name: String
        let value: RaycastExtensionManifest.PreferenceValue

        var key: RaycastStorePreferenceKey {
            .init(scope: command.map { .command($0) } ?? .extensionWide, name: name)
        }
    }

    private enum Phase: String, Codable { case prepared, active, pending }
    private struct Record: Codable {
        var id: UUID; var slug: String; var revision: String; var digest: String
        var bytes: Data; var grants: Set<String>; var generation: UInt64
        var enabled: Bool; var phase: Phase
        var preferences: [OrdinaryPreference]? = nil
        var encryptedPreferences: Data? = nil
        var baseGeneration: UInt64? = nil
        var baseEnabled: Bool? = nil
        var toolAuthorizations: [String: UUID]? = nil
        var enabledDefaultOffCommands: Set<String>? = nil

        func allows(_ command: RaycastExtensionManifest.Command) throws -> Bool {
            guard command.disabledByDefault else { return true }
            return try enabledDefaultOffCommands?.contains(command.id) == true
                && MacOSReviewedDefaultOffCommand.permitsOptIn(command, source: source)
        }

        var aiRequestAuthorizations: [String: RaycastStoreInstallation.AIRequestAuthorization]? = nil
        var source: RaycastStoreSource { get throws { try .init(slug: slug, catalog: .init(revision: revision, slugs: [slug])) } }
    }
    private struct State: Codable { var version = 1; var records: [Record] = []; var candidates: [Record]? = nil }
    private let root: URL
    private let trust: any RaycastStoreArtifactTrust
    private let preferenceVault: MacOSReviewedPreferenceVault?
    private let anchor: (any RaycastStoreRegistryAnchor)?
    // Accessed only inside the locked filesystem transaction.
    private var verifiedStateDigest: String?
    private struct ArtifactKey: Hashable {
        let id: UUID
        let slug, revision, digest: String
    }
    private var descriptions: [ArtifactKey: RaycastStoreTrustedDescription] = [:]

    public init(root: URL, trust: any RaycastStoreArtifactTrust, anchor: (any RaycastStoreRegistryAnchor)? = nil) throws {
        try self.init(root: root, trust: trust, anchor: anchor, requiresExistingRoot: false)
    }

    package init(root: URL, trust: any RaycastStoreArtifactTrust, anchor: (any RaycastStoreRegistryAnchor)?,
                 requiresExistingRoot: Bool, preferenceVault: MacOSReviewedPreferenceVault? = nil) throws {
        // Caller selects app-owned location; resolving it does not grant arbitrary
        // writes. No default Application Support or Keychain path is created.
        self.root = root.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(root.lastPathComponent, isDirectory: true).standardizedFileURL
        self.trust = trust
        self.anchor = anchor
        self.preferenceVault = anchor != nil ? preferenceVault : nil
        if !requiresExistingRoot {
            try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        var info = stat()
        guard lstat(self.root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw Failure.io }
        if anchor != nil {
            guard info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw Failure.io }
        }
    }
    /// App bootstrap is a snapshot, not a launch grant. Do not create a
    /// lock or write state just to determine whether the existing profile is usable.
    package func verifyExistingProtectedRegistry() throws {
        guard anchor != nil else { throw Failure.anchor }
        _ = try read(rememberVerifiedState: false)
    }

    private func lock() throws -> Int32 {
        try trust.verifyRegistryAccess()
        let fd = open(root.appendingPathComponent("registry.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw Failure.io }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { close(fd); throw Failure.io }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); throw Failure.busy }
        return fd
    }
    private func unlock(_ fd: Int32) { flock(fd, LOCK_UN); close(fd) }
    private func read(rememberVerifiedState: Bool = true, using authority: (any RaycastStoreRegistryAnchor)? = nil) throws -> State {
        let authority = authority ?? anchor
        try trust.verifyRegistryAccess()
        let path = root.appendingPathComponent("registry.json").path
        // Check metadata first: on restricted macOS executors, a read-open of a
        // missing path may return EPERM. Only a confirmed absence initializes state.
        var info = stat()
        let (exists, statError) = path.withCString { cPath in
            let result = lstat(cPath, &info)
            return (result == 0, errno)
        }
        if !exists {
            if statError == ENOENT {
                try verifyStateDigest(nil, authority: authority, remember: rememberVerifiedState)
                return State()
            }
            throw POSIXError(POSIXErrorCode(rawValue: statError) ?? .EIO)
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Failure.io }
        let (fd, openError) = path.withCString { cPath in
            let descriptor = open(cPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            return (descriptor, errno)
        }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: openError) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 64 * 1024 * 1024 else { throw Failure.limit }
        let bytes = try handle.read(upToCount: 64 * 1024 * 1024 + 1) ?? Data()
        guard bytes.count <= 64 * 1024 * 1024 else { throw Failure.limit }
        try verifyStateDigest(authority == nil ? nil : Self.digest(bytes), authority: authority, remember: rememberVerifiedState)
        return try decode(bytes)
    }
    private func decode(_ bytes: Data) throws -> State {
        guard let state = try? JSONDecoder().decode(State.self, from: bytes), state.version == 1,
              state.records.count <= 128,
              Set(state.records.map(\.id)).count == state.records.count,
              Set(state.records.map { $0.slug.lowercased() }).count == state.records.count else { throw Failure.corrupt }
        for record in state.records {
            guard record.baseGeneration == nil, record.baseEnabled == nil else { throw Failure.corrupt }
            _ = try verified(record)
        }
        let candidates = state.candidates ?? []
        guard candidates.count <= 128, Set(candidates.map(\.id)).count == candidates.count,
              Set(candidates.map(\.slug)).count == candidates.count else { throw Failure.corrupt }
        for record in candidates {
            guard record.phase == .prepared, let base = record.baseGeneration, base > 0, record.baseEnabled != nil,
                  state.records.contains(where: { $0.id == record.id && $0.slug == record.slug && $0.phase != .prepared && $0.generation >= base }) else { throw Failure.corrupt }
            _ = try verified(record)
        }
        return state
    }
    private func write(_ state: State) throws {
        try trust.verifyRegistryAccess()
        let data = try JSONEncoder().encode(state)
        guard data.count <= 64 * 1024 * 1024, state.records.count <= 128 else { throw Failure.limit }
        let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw Failure.io }; defer { close(directory) }
        let fd = openat(directory, "registry.pending", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.io }
        var authorityBegan = false, published = false
        defer {
            close(fd)
            if !authorityBegan && !published { unlinkat(directory, "registry.pending", 0) }
        }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw Failure.io }; offset += count
            }
        }
        guard fsync(fd) == 0, fsync(directory) == 0 else { throw Failure.io }
        if let anchor {
            let digest = Self.digest(data)
            // Advance the independent authority FIRST. If the disk replacement is
            // interrupted, fail closed on the mismatch rather than restoring a
            // stale enabled generation. Explicit repair is outside the Store UI.
            authorityBegan = true
            do { try anchor.advance(previousDigest: verifiedStateDigest, to: digest) }
            catch RaycastStoreProtectedReceiptState.Failure.review(let recovery) { throw Failure.protectedStateRecovery(recovery) }
            catch { throw Failure.anchor }
        }
        guard renameat(directory, "registry.pending", directory, "registry.json") == 0,
              fsync(directory) == 0 else { throw Failure.io }
        published = true; verifiedStateDigest = anchor == nil ? nil : Self.digest(data)
    }

    public enum PublicationRecovery: Sendable, Equatable { case nothing, completed, discardedUncommitted }
    /// Complete only a durable candidate already named by the independent head,
    /// or discard an uncommitted candidate when the old head is independently
    /// verified. Never adopt a missing anchor or roll back a committed generation.
    public func recoverPendingPublication() throws -> PublicationRecovery {
        guard let anchor else { throw Failure.anchor }
        let lockFD = try lock(); defer { unlock(lockFD) }
        return try recoverPendingPublication(using: anchor)
    }

    package func migrateSDKQualifications() throws -> Bool {
        guard let current = anchor as? RaycastStoreProtectedReceiptState, current.hasSDKMigration else { return false }
        let lockFD = try lock(); defer { unlock(lockFD) }
        do {
            guard let predecessor = try current.predecessorForMigration() else { return false }
            // An interrupted pre-upgrade publication belongs to the old head.
            // Resolve it using the same recovery path before rebinding that head.
            _ = try recoverPendingPublication(using: predecessor)
            _ = try read(using: predecessor)
            try trust.verifyRegistryAccess()
            try current.migrateQualifiedAPIVersions(verifiedRegistryDigest: verifiedStateDigest)
            try current.verify(expectedDigest: verifiedStateDigest)
            return true
        } catch RaycastStoreProtectedReceiptState.Failure.review(let recovery) {
            throw Failure.protectedStateRecovery(recovery)
        }
    }

    private static func registryBytes(root: URL, name: String) throws -> Data? {
        let path = root.appendingPathComponent(name).path
        var info = stat()
        if lstat(path, &info) != 0 { if errno == ENOENT { return nil }; throw Failure.io }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.io }; defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_ino == info.st_ino, opened.st_dev == info.st_dev,
              opened.st_mode & S_IFMT == S_IFREG, opened.st_nlink == 1, opened.st_uid == geteuid(),
              opened.st_size <= 64 * 1024 * 1024 else { throw Failure.io }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let body = try file.read(upToCount: 64 * 1024 * 1024 + 1) ?? Data()
        guard body.count <= 64 * 1024 * 1024 else { throw Failure.limit }; return body
    }

    // This is only a hint for old profiles. The caller must match the signed
    // artifact AND the protected head before the regular locked migration.
    static func legacyArtifact(root: URL) throws -> Data? {
        for name in ["registry.json", "registry.pending"] {
            guard let data = try registryBytes(root: root, name: name) else { continue }
            let state = try JSONDecoder().decode(State.self, from: data)
            guard state.version == 1, state.records.count <= 128 else { throw Failure.corrupt }
            if let record = state.records.first ?? state.candidates?.first { return record.bytes }
        }
        return nil
    }

    private func recoverPendingPublication(using authority: any RaycastStoreRegistryAnchor) throws -> PublicationRecovery {
        func bytes(_ name: String) throws -> Data? { try Self.registryBytes(root: root, name: name) }
        guard let pending = try bytes("registry.pending") else { _ = try read(using: authority); return .nothing }
        let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw Failure.io }; defer { close(directory) }
        let committed: Bool
        do { try authority.verify(expectedDigest: Self.digest(pending)); committed = true } catch { committed = false }
        if committed {
            _ = try decode(pending); try trust.verifyRegistryAccess()
            guard renameat(directory, "registry.pending", directory, "registry.json") == 0, fsync(directory) == 0 else { throw Failure.io }
            _ = try read(using: authority); return .completed
        }
        let live = try bytes("registry.json")
        try authority.verify(expectedDigest: live.map(Self.digest))
        if let live { _ = try decode(live) }
        try trust.verifyRegistryAccess()
        guard unlinkat(directory, "registry.pending", 0) == 0, fsync(directory) == 0 else { throw Failure.io }
        return .discardedUncommitted
    }

    private func verifyStateDigest(_ digest: String?, authority: (any RaycastStoreRegistryAnchor)?, remember: Bool) throws {
        do { try authority?.verify(expectedDigest: digest) }
        catch RaycastStoreProtectedReceiptState.Failure.review(let recovery) { throw Failure.protectedStateRecovery(recovery) }
        catch { throw Failure.anchor }
        if remember { verifiedStateDigest = digest }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func verified(_ record: Record) throws -> RaycastStoreTrustedDescription {
        guard !record.bytes.isEmpty, record.bytes.count <= 32 * 1024 * 1024 else { throw Failure.limit }
        let digest = Self.digest(record.bytes)
        guard digest == record.digest else { throw Failure.integrity }
        let source = try record.source
        let description: RaycastStoreTrustedDescription
        if let verifier = trust as? any RegistryArtifactVerifier {
            let key = ArtifactKey(id: record.id, slug: record.slug, revision: record.revision, digest: digest)
            if let cached = descriptions[key] {
                description = cached
            } else {
                description = try verifier.verifyArtifact(bytes: record.bytes, source: source, installationID: record.id)
                // At most 128 active records plus 128 staged updates. Never retain package bytes.
                if descriptions.count >= 256 { descriptions.removeAll(keepingCapacity: true) }
                descriptions[key] = description
            }
        } else {
            description = try trust.verify(bytes: record.bytes, source: source, installationID: record.id)
        }
        guard description.extensionID == record.slug else { throw Failure.identity }
        guard record.grants.count <= 128, record.grants.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }),
              description.requiredCapabilities == record.grants else { throw Failure.capability }
        guard record.phase == .prepared ? record.generation == 0 && !record.enabled : record.generation > 0,
              record.phase != .pending || !record.enabled else { throw Failure.corrupt }
        if let grants = record.toolAuthorizations, !grants.isEmpty {
            guard record.phase == .active, record.enabled,
                  Set(grants.keys).isSubset(of: Set(description.tools.map(\.declaration.name))) else { throw Failure.capability }
        }
        if let grants = record.aiRequestAuthorizations, !grants.isEmpty {
            guard record.phase == .active, record.enabled,
                  Set(grants.keys).isSubset(of: description.reviewedAICommands),
                  grants.values.allSatisfy({ $0.modelSelector.map(MacOSReviewedAIModels.recognizes) ?? true }) else { throw Failure.capability }
        }
        if let ids = record.enabledDefaultOffCommands {
            let source = try record.source
            let permitted = description.manifest.commands.filter { MacOSReviewedDefaultOffCommand.permitsOptIn($0, source: source) }
            guard record.phase != .prepared, ids.isSubset(of: Set(permitted.map(\.id))) else { throw Failure.capability }
        }
        _ = try preferenceValues(record, manifest: description.manifest)
        return description
    }
    private func receipt(_ record: Record) throws -> RaycastStoreInstallation {
        try receipt(record, verified(record))
    }
    private func receipt(_ record: Record, _ description: RaycastStoreTrustedDescription) throws -> RaycastStoreInstallation {
        let tools = try description.tools.map { tool -> RaycastStoreInstallation.Tool in
            let entry = MacOSReviewedExtensionAITools.Entry(installation: record.id, generation: record.generation,
                name: tool.declaration.name, artifactDigest: tool.digest)
            return .init(name: tool.declaration.name, title: tool.declaration.title,
                definition: try .init(name: entry.providerName, title: tool.declaration.title, description: tool.declaration.description,
                                      parameters: tool.parameters), authorization: record.toolAuthorizations?[tool.declaration.name],
                hasConfirmation: tool.hasConfirmation, requiresReviewedAI: tool.requiresReviewedAI)
        }
        return .init(id: record.id, source: try record.source, generation: record.generation, manifest: description.manifest,
                     enabled: record.enabled && record.phase == .active, pendingOperation: record.phase == .pending, tools: tools,
                     localArguments: description.localArguments,
                     reviewedAICommands: description.reviewedAICommands, aiRequestAuthorizations: record.aiRequestAuthorizations ?? [:],
                     enabledDefaultOffCommands: record.enabledDefaultOffCommands ?? [])
    }

    func setAIRequestAuthorization(installation: RaycastStoreInstallation, commandID: String,
                                   connectionID: UUID?, modelSelector: String? = nil) throws -> RaycastStoreInstallation {
        guard anchor != nil else { throw Failure.anchor }
        if let modelSelector {
            guard connectionID != nil, MacOSReviewedAIModels.recognizes(modelSelector) else { throw Failure.capability }
        }
        let fd = try lock(); defer { unlock(fd) }
        var state = try read()
        let index = try preferenceIndex(state, installationID: installation.id, generation: installation.generation)
        var record = state.records[index]
        let trusted = try verified(record)
        guard try record.source == installation.source else { throw Failure.identity }
        guard trusted.reviewedAICommands.contains(commandID) else { throw Failure.capability }
        var grants = record.aiRequestAuthorizations ?? [:]
        guard grants[commandID] == installation.aiRequestAuthorizations[commandID] else { throw Failure.stale }
        if grants[commandID]?.connectionID != connectionID || grants[commandID]?.modelSelector != modelSelector {
            grants[commandID] = connectionID.map { .init(connectionID: $0, revision: UUID(), modelSelector: modelSelector) }
            record.aiRequestAuthorizations = grants.isEmpty ? nil : grants
            state.records[index] = record
            try write(state)
        }
        return try receipt(record, trusted)
    }

    func validateAIRequestAuthorization(installation: RaycastStoreInstallation, commandID: String,
                                        authorization: RaycastStoreInstallation.AIRequestAuthorization) throws {
        guard anchor != nil else { throw Failure.anchor }
        let fd = try lock(); defer { unlock(fd) }
        let state = try read()
        let index = try preferenceIndex(state, installationID: installation.id, generation: installation.generation)
        let record = state.records[index]
        guard try record.source == installation.source,
              record.aiRequestAuthorizations?[commandID] == authorization else { throw Failure.capability }
    }

    package func setToolAuthorization(installationID: UUID, generation: UInt64, name: String,
                                      granted: Bool) throws -> (RaycastStoreInstallation, UUID?) {
        guard anchor != nil else { throw Failure.anchor }
        let fd = try lock(); defer { unlock(fd) }
        var state = try read()
        let index = try preferenceIndex(state, installationID: installationID, generation: generation)
        var record = state.records[index]
        guard try verified(record).tools.contains(where: { $0.declaration.name == name }) else { throw Failure.identity }
        var grants = record.toolAuthorizations ?? [:]
        let revoked = granted ? nil : grants[name]
        if (grants[name] != nil) != granted {
            grants[name] = granted ? UUID() : nil
            record.toolAuthorizations = grants.isEmpty ? nil : grants
            state.records[index] = record
            try write(state)
        }
        return (try receipt(record), revoked)
    }

    func toolSnapshot(installationID: UUID, generation: UInt64, name: String, authorization: UUID) throws
        -> (RaycastStoreInstallation, MacOSReviewedStoreTool.Tool, LaunchArtifact) {
        guard anchor != nil else { throw Failure.anchor }
        let fd = try lock(); defer { unlock(fd) }
        let state = try read()
        let index = try preferenceIndex(state, installationID: installationID, generation: generation)
        let record = state.records[index]
        let trusted = try verified(record)
        guard record.toolAuthorizations?[name] == authorization,
              let tool = trusted.tools.first(where: { $0.declaration.name == name }) else { throw Failure.capability }
        return (try receipt(record, trusted), tool, .init(source: try record.source, digest: record.digest, bytes: record.bytes))
    }

    func validateToolAuthorization(installationID: UUID, generation: UInt64, name: String, authorization: UUID) throws {
        guard anchor != nil else { throw Failure.anchor }
        let fd = try lock(); defer { unlock(fd) }
        // The anchored read verifies every receipt and ensures the grants
        // refer only to trusted declarations. Do not open the tool bytes again.
        let state = try read()
        let index = try preferenceIndex(state, installationID: installationID, generation: generation)
        guard state.records[index].toolAuthorizations?[name] == authorization else { throw Failure.capability }
    }
    /// Trusted bridge supplies bytes plus its expected digest. Both are reverified
    /// through artifact trust before durable staging; handle is scoped to this state.
    public func prepare(bytes: Data, expectedDigest: String, source: RaycastStoreSource, grantedCapabilities: Set<String>, installationID: UUID? = nil) throws -> RaycastStorePreparedArtifact {
        let fd = try lock(); defer { unlock(fd) }
        var state = try read()
        if let existing = state.records.first(where: { $0.slug.lowercased() == source.slug.lowercased() }) {
            if existing.phase != .prepared {
                guard installationID == existing.id else { throw Failure.stale }
                if let candidate = state.candidates?.first(where: { $0.id == existing.id }) {
                    guard try candidate.source == source, candidate.digest == expectedDigest, candidate.bytes == bytes,
                          candidate.grants == grantedCapabilities else { throw Failure.stale }
                    _ = try verifiedUpdate(candidate, replacing: existing)
                    return .init(id: existing.id, source: source, contentDigest: expectedDigest)
                }
                guard existing.phase == .active, existing.generation < UInt64.max else { throw Failure.stale }
                let record = Record(id: existing.id, slug: source.slug, revision: source.revision, digest: expectedDigest,
                    bytes: bytes, grants: grantedCapabilities, generation: 0, enabled: false, phase: .prepared,
                    baseGeneration: existing.generation, baseEnabled: existing.enabled)
                _ = try verifiedUpdate(record, replacing: existing)
                state.candidates = (state.candidates ?? []) + [record]; try write(state)
                return .init(id: record.id, source: source, contentDigest: expectedDigest)
            }
            // Reconcile a crash after durable staging without allocating another
            // installation or mistaking a different build for the same one.
            guard existing.phase == .prepared, try existing.source == source,
                  (installationID == nil || installationID == existing.id),
                  existing.digest == expectedDigest, existing.bytes == bytes,
                  existing.grants == grantedCapabilities else { throw Failure.stale }
            return .init(id: existing.id, source: source, contentDigest: expectedDigest)
        }
        guard state.records.count < 128 else { throw Failure.limit }
        let id = installationID ?? UUID()
        guard !state.records.contains(where: { $0.id == id }) else { throw Failure.stale }
        let record = Record(id: id, slug: source.slug, revision: source.revision, digest: expectedDigest, bytes: bytes, grants: grantedCapabilities, generation: 0, enabled: false, phase: .prepared)
        _ = try verified(record); state.records.append(record); try write(state)
        return .init(id: record.id, source: source, contentDigest: expectedDigest)
    }
    /// Capture the invisible first-install stage without changing it. The
    /// coordinator keeps this proof through the build and compares it at commit.
    func initialStage(for slug: String) throws -> RaycastStorePreparedArtifact? {
        let fd = try lock(); defer { unlock(fd) }
        guard let record = try read().records.first(where: { $0.phase == .prepared && $0.slug == slug }) else { return nil }
        return .init(id: record.id, source: try record.source, contentDigest: record.digest)
    }

    /// Replace only the exact obsolete first-install stage. An interrupted
    /// build leaves the old stage recoverable. This single anchored publication
    /// does not touch an installed receipt, approval snapshot or update candidate.
    func replaceInitialStage(_ previous: RaycastStorePreparedArtifact, bytes: Data, expectedDigest: String,
                             source: RaycastStoreSource, grantedCapabilities: Set<String>,
                             installationID: UUID) throws -> RaycastStorePreparedArtifact {
        let fd = try lock(); defer { unlock(fd) }
        var state = try read()
        guard let index = state.records.firstIndex(where: { $0.id == previous.id }),
              state.records[index].phase == .prepared, try state.records[index].source == previous.source,
              state.records[index].digest == previous.contentDigest,
              source.slug == previous.source.slug, source.revision != previous.source.revision,
              !state.records.contains(where: { $0.id == installationID }) else { throw Failure.stale }
        let record = Record(id: installationID, slug: source.slug, revision: source.revision, digest: expectedDigest,
                            bytes: bytes, grants: grantedCapabilities, generation: 0, enabled: false, phase: .prepared)
        _ = try verified(record)
        try Task.checkCancellation()
        state.records[index] = record
        try write(state)
        return .init(id: record.id, source: source, contentDigest: expectedDigest)
    }

    // Bind retained installation data to the verified artifacts, independently of catalog metadata.
    private func verifiedUpdate(_ candidate: Record, replacing installed: Record) throws -> RaycastStoreTrustedDescription {
        let next = try verified(candidate)
        if candidate.revision != installed.revision {
            let current = try verified(installed).manifest
            guard next.manifest.author == current.author, next.manifest.name == current.name else { throw Failure.identity }
        }
        return next
    }

    /// Only an interrupted publication can expose a recovery target. Ordinary
    /// staged builds must go through fresh discovery and confirmation.
    func pendingUpdateSource(replacing expected: RaycastStoreInstallation) throws -> RaycastStoreSource? {
        guard expected.pendingOperation else { return nil }
        let fd = try lock(); defer { unlock(fd) }
        let state = try read()
        let installed = try confirmedInstallation(expected, in: state)
        guard let candidate = state.candidates?.first(where: { $0.id == installed.id }) else { return nil }
        guard candidate.phase == .prepared, candidate.slug == installed.slug,
              let base = candidate.baseGeneration, base < UInt64.max,
              installed.generation == base + 1, !installed.enabled else { throw Failure.stale }
        _ = try verifiedUpdate(candidate, replacing: installed)
        return try candidate.source
    }

    /// Read-only recovery accepts only this exact candidate. A pending record
    /// names the already reserved target generation, not a new replacement base.
    func recoverUpdateCandidate(for source: RaycastStoreSource, replacing expected: RaycastStoreInstallation) throws -> RaycastStorePreparedArtifact? {
        let fd = try lock(); defer { unlock(fd) }
        let state = try read()
        let installed = try confirmedInstallation(expected, in: state)
        guard let candidate = state.candidates?.first(where: { $0.id == installed.id }),
              try candidate.source == source else { return nil }
        guard candidate.phase == .prepared, let base = candidate.baseGeneration, base < UInt64.max,
              (installed.phase == .active && installed.generation == base && candidate.baseEnabled == installed.enabled) ||
              (installed.phase == .pending && installed.generation == base + 1 && !installed.enabled) else { throw Failure.stale }
        let verifiedCandidate = try verifiedUpdate(candidate, replacing: installed)
        if expected.source == source {
            let existing = try verified(installed)
            if !MacOSReviewedStoreUpdates.accepts(expected, replacement: verifiedCandidate.manifest) ||
                !existing.manifest.commands.allSatisfy({ existing.capabilities(for: $0.id) == verifiedCandidate.capabilities(for: $0.id) }) {
                if installed.phase == .pending { throw Failure.stale }
                return nil
            }
        }
        return .init(id: candidate.id, source: source, contentDigest: candidate.digest)
    }

    /// Observe a candidate together with the user-confirmed installed generation.
    /// This proof (including absence) must survive the build unchanged.
    func updateCandidate(replacing expected: RaycastStoreInstallation) throws -> RaycastStorePreparedArtifact? {
        let fd = try lock(); defer { unlock(fd) }
        let state = try read()
        let base = try confirmedUpdateBase(expected, in: state)
        guard let candidate = state.candidates?.first(where: { $0.id == base.id }) else { return nil }
        guard candidate.phase == .prepared, candidate.baseGeneration == base.generation,
              candidate.baseEnabled == base.enabled else { throw Failure.stale }
        _ = try verified(candidate)
        return .init(id: candidate.id, source: try candidate.source, contentDigest: candidate.digest)
    }

    /// Compare both the confirmed installation and the observed candidate under
    /// the same registry lock. Never discard a candidate before a build succeeds.
    func replaceUpdateCandidate(_ previous: RaycastStorePreparedArtifact?, replacing expected: RaycastStoreInstallation,
                                bytes: Data, expectedDigest: String, source: RaycastStoreSource,
                                grantedCapabilities: Set<String>) throws -> RaycastStorePreparedArtifact {
        let fd = try lock(); defer { unlock(fd) }
        var state = try read()
        let base = try confirmedUpdateBase(expected, in: state)
        guard source.slug == expected.source.slug else { throw Failure.stale }
        let index = state.candidates?.firstIndex(where: { $0.id == base.id })
        if let previous {
            guard previous.id == base.id, let index else { throw Failure.stale }
            let candidate = state.candidates![index]
            guard candidate.phase == .prepared, candidate.baseGeneration == base.generation,
                  candidate.baseEnabled == base.enabled, try candidate.source == previous.source,
                  candidate.digest == previous.contentDigest,
                  (source.revision != previous.source.revision || expected.source == source) else { throw Failure.stale }
        } else if index != nil { throw Failure.stale }
        let record = Record(id: base.id, slug: source.slug, revision: source.revision, digest: expectedDigest,
            bytes: bytes, grants: grantedCapabilities, generation: 0, enabled: false, phase: .prepared,
            baseGeneration: base.generation, baseEnabled: base.enabled)
        let verifiedRecord = try verifiedUpdate(record, replacing: base)
        if expected.source == source {
            let existing = try verified(base)
            guard MacOSReviewedStoreUpdates.accepts(expected, replacement: verifiedRecord.manifest),
                  existing.manifest.commands.allSatisfy({ existing.capabilities(for: $0.id) == verifiedRecord.capabilities(for: $0.id) })
            else { throw Failure.stale }
        }
        try Task.checkCancellation()
        if let index { state.candidates![index] = record }
        else { state.candidates = (state.candidates ?? []) + [record] }
        try write(state)
        return .init(id: record.id, source: source, contentDigest: expectedDigest)
    }

    private func confirmedInstallation(_ expected: RaycastStoreInstallation, in state: State) throws -> Record {
        guard let record = state.records.first(where: { $0.id == expected.id }), record.phase != .prepared,
              record.generation == expected.generation, record.enabled == expected.enabled,
              (record.phase == .pending) == expected.pendingOperation,
              try record.source == expected.source else { throw Failure.stale }
        _ = try verified(record)
        return record
    }

    private func confirmedUpdateBase(_ expected: RaycastStoreInstallation, in state: State) throws -> Record {
        let record = try confirmedInstallation(expected, in: state)
        guard record.phase == .active, record.generation < UInt64.max else { throw Failure.stale }
        return record
    }

    /// Recover the exact verified staged receipt on restart without rebuilding the command.
    public func stagedArtifact(for source: RaycastStoreSource) throws -> RaycastStorePreparedArtifact? {
        let fd = try lock(); defer { unlock(fd) }
        let state = try read()
        guard let record = ((state.candidates ?? []) + state.records).first(where: {
            $0.phase == .prepared && $0.slug == source.slug && $0.revision == source.revision
        }) else { return nil }
        return .init(id: record.id, source: source, contentDigest: record.digest)
    }
    public func discard(_ artifact: RaycastStorePreparedArtifact) throws {
        let fd = try lock(); defer { unlock(fd) }
        var state = try read()
        if let index = state.candidates?.firstIndex(where: { $0.id == artifact.id && $0.digest == artifact.contentDigest }) {
            guard try state.candidates![index].source == artifact.source else { throw Failure.stale }
            state.candidates!.remove(at: index); try write(state); return
        }
        guard let index = state.records.firstIndex(where: { $0.id == artifact.id }) else { return }
        let record = state.records[index]
        guard record.phase == .prepared, try record.source == artifact.source, record.digest == artifact.contentDigest else { throw Failure.stale }
        state.records.remove(at: index)
        try write(state)
    }
    public func activate(_ artifact: RaycastStorePreparedArtifact) async throws -> RaycastStoreInstallation {
        let fd = try lock(); defer { unlock(fd) }
        var state = try read()
        if let candidateIndex = state.candidates?.firstIndex(where: { $0.id == artifact.id && $0.digest == artifact.contentDigest }) {
            var candidate = state.candidates![candidateIndex]
            guard try candidate.source == artifact.source, let base = candidate.baseGeneration,
                  base < UInt64.max, let index = state.records.firstIndex(where: { $0.id == candidate.id }) else { throw Failure.stale }
            var old = state.records[index]
            let target = base + 1
            guard (old.phase == .active && old.generation == base) || (old.phase == .pending && old.generation == target) else { throw Failure.stale }
            candidate.generation = target; candidate.phase = .active; candidate.enabled = candidate.baseEnabled == true
            candidate.baseGeneration = nil; candidate.baseEnabled = nil
            let next = try verifiedUpdate(candidate, replacing: old)
            if let preferences = old.preferences {
                let current = try verified(old).manifest
                // Only migrate ordinary values in their original scope. Removed fields
                // disappear, but a reused name must still have the same type and a valid value.
                candidate.preferences = try preferences.filter { item in
                    let previous = try preferenceField(item.key, manifest: current)
                    if !candidate.grants.contains(MacOSNoViewCapabilities.selectedPreferences),
                       ["file", "directory", "appPicker"].contains(previous.type) { return false }
                    let fields: [RaycastExtensionManifest.Field]
                    switch item.key.scope {
                    case .extensionWide: fields = next.manifest.preferences
                    case .command(let id):
                        fields = next.manifest.commands.first { $0.id == id }?.preferences ?? []
                    }
                    guard fields.contains(where: { $0.name == item.key.name }) else { return false }
                    let replacement = try preferenceField(item.key, manifest: next.manifest)
                    guard previous.type == replacement.type else { throw Failure.preference }
                    return true
                }
                _ = try preferenceValues(candidate, manifest: next.manifest)
            }
            if candidate.revision == old.revision, let ids = old.enabledDefaultOffCommands {
                let allowed = Set(next.manifest.commands.map(\.id))
                let surviving = ids.intersection(allowed)
                candidate.enabledDefaultOffCommands = surviving.isEmpty ? nil : surviving
            }
            try Task.checkCancellation()
            try trust.quarantine(installationID: old.id, before: target)
            if old.phase != .pending {
                old.generation = target; old.phase = .pending; old.enabled = false; old.toolAuthorizations = nil; old.aiRequestAuthorizations = nil; state.records[index] = old
                try write(state)
            }
            try await trust.revoke(installationID: old.id, before: target)
            // After durable quarantine, finish only this exact committed update.
            state.records[index] = candidate; state.candidates!.remove(at: candidateIndex); try write(state)
            return try receipt(candidate)
        }
        guard let index = state.records.firstIndex(where: { $0.id == artifact.id }) else { throw Failure.missing }
        var record = state.records[index]
        guard record.phase == .prepared, try record.source == artifact.source, record.digest == artifact.contentDigest else { throw Failure.stale }
        record.generation = 1; record.phase = .active; record.enabled = true
        _ = try verified(record); state.records[index] = record; try write(state)
        return try receipt(record)
    }
    public func installations() throws -> [RaycastStoreInstallation] {
        let fd = try lock(); defer { unlock(fd) }
        return try read().records.filter { $0.phase != .prepared }.map(receipt)
    }
    /// An active registry token only. Caller must STILL check preferences and runner
    /// capability authority atomically at dispatch; this is not launch readiness.
    @discardableResult
    public func validate(installationID: UUID, generation: UInt64, commandID: String, capabilities: Set<String>) throws -> LaunchArtifact {
        let fd = try lock(); defer { unlock(fd) }
        guard let record = try read().records.first(where: { $0.id == installationID }) else { throw Failure.missing }
        guard record.generation == generation else { throw Failure.stale }
        guard record.phase == .active, record.enabled else { throw Failure.inactive }
        let description = try verified(record)
        guard let command = description.manifest.commands.first(where: { $0.id == commandID }) else { throw Failure.identity }
        guard try record.allows(command) else { throw Failure.inactive }
        guard capabilities.isSubset(of: record.grants) else { throw Failure.capability }
        return .init(source: try record.source, digest: record.digest, bytes: record.bytes)
    }
    /// Takes an exact anchored launch snapshot and optionally registers a broker
    /// lease before releasing the registry lock. The admission callback must be
    /// synchronous and never call back into the registry.
    func withCurrentRun<T: Sendable>(_ context: RaycastStoreInstallCoordinator.RunContext, includeSecrets: Bool = false,
        _ body: @Sendable (RaycastStoreInstallation, RaycastStoreTrustedDescription, RaycastStorePreferenceSnapshot) throws -> T
    ) throws -> T {
        try withLaunchRequest(context.request, includeSecrets: includeSecrets) { installation, trusted, snapshot, _ in
            try body(installation, trusted, snapshot)
        }
    }

    func withLaunchRequest<T: Sendable>(_ context: RaycastStoreInstallCoordinator.LaunchRequest, includeSecrets: Bool,
        _ body: @Sendable (RaycastStoreInstallation, RaycastStoreTrustedDescription, RaycastStorePreferenceSnapshot, LaunchArtifact) throws -> T
    ) throws -> T {
        guard anchor != nil else { throw Failure.anchor }
        let fd = try lock(); defer { unlock(fd) }
        let state = try read()
        let index = try preferenceIndex(state, installationID: context.installation.id,
                                        generation: context.installation.generation)
        let record = state.records[index]
        let source = try record.source
        guard source == context.installation.source else { throw Failure.identity }
        if let expected = context.expected {
            guard source == expected.source, record.digest == expected.digest,
                  record.bytes == expected.bytes else { throw Failure.integrity }
        }
        let trusted = try verified(record)
        guard let command = trusted.manifest.commands.first(where: { $0.id == context.commandID }) else { throw Failure.identity }
        guard try record.allows(command) else { throw Failure.inactive }
        let secrets = try secrets(for: record)
        var snapshot = RaycastStorePreferenceSnapshot(values: try preferenceValues(record, manifest: trusted.manifest),
                                                       storedSecretKeys: Set(secrets.keys))
        if includeSecrets, trusted.capabilities(for: context.commandID).contains(MacOSNoViewCapabilities.secretPreferences) {
            snapshot.launchSecrets = secrets.filter { $0.key.scope == .extensionWide || $0.key.scope == .command(context.commandID) }
        }
        return try body(try receipt(record, trusted), trusted, snapshot,
                        .init(source: source, digest: record.digest, bytes: record.bytes))
    }

    /// Reads the latest non-secret values only for the exact enabled generation.
    public func load(installationID: UUID, generation: UInt64) throws -> RaycastStorePreferenceSnapshot {
        let fd = try lock(); defer { unlock(fd) }
        let state = try read()
        let index = try preferenceIndex(state, installationID: installationID, generation: generation)
        let record = state.records[index]
        return try .init(values: preferenceValues(record, manifest: verified(record).manifest),
                         storedSecretKeys: Set(secrets(for: record).keys))
    }

    /// The same lock/anchor covers installation lookup, validation and commit;
    /// disabling or uninstalling cannot interleave between the guard and write.
    /// Missing required input is allowed while editing; launch still validates
    /// the complete schema. Credential ciphertext is part of the same commit.
    public func save(installationID: UUID, generation: UInt64, changes: RaycastStorePreferenceChanges) throws {
        let fd = try lock(); defer { unlock(fd) }
        var state = try read()
        let index = try preferenceIndex(state, installationID: installationID, generation: generation)
        guard changes.secrets.count <= 32, changes.values.count <= 128 else { throw Failure.preference }

        let manifest = try verified(state.records[index]).manifest
        var values = try preferenceValues(state.records[index], manifest: manifest)
        let previous = values
        for (key, change) in changes.values {
            let field = try preferenceField(key, manifest: manifest)
            if ["file", "directory", "appPicker"].contains(field.type),
               !state.records[index].grants.contains(MacOSNoViewCapabilities.selectedPreferences) { throw Failure.preference }
            switch change {
            case .reset: values.removeValue(forKey: key)
            case .set(let value):
                guard Self.acceptsOrdinaryPreference(field, value) else { throw Failure.preference }
                values[key] = value
            }
        }
        guard values.count <= 128 else { throw Failure.limit }
        guard values != previous || !changes.secrets.isEmpty else { return }
        if !changes.secrets.isEmpty {
            let record = state.records[index]
            guard let preferenceVault, record.grants.contains(MacOSNoViewCapabilities.secretPreferences) else { throw Failure.preference }
            var updated = try secrets(for: record)
            for (key, change) in changes.secrets {
                guard try preferenceField(key, manifest: manifest).type == "password" else { throw Failure.preference }
                switch change {
                case .remove: updated.removeValue(forKey: key)
                case .set(let text):
                    guard !text.isEmpty, text.utf8.count <= 1024 else { throw Failure.preference }
                    updated[key] = text
                }
            }
            state.records[index].encryptedPreferences = try preferenceVault.seal(updated, installationID: installationID)
        }
        state.records[index].preferences = values.isEmpty ? nil : values.map { key, value in
            let command: String?
            switch key.scope {
            case .extensionWide: command = nil
            case .command(let id): command = id
            }
            return OrdinaryPreference(command: command, name: key.name, value: value)
        }.sorted { ($0.command ?? "", $0.name) < ($1.command ?? "", $1.name) }
        try write(state)
    }

    private func secrets(for record: Record) throws -> [RaycastStorePreferenceKey: String] {
        guard record.encryptedPreferences != nil else { return [:] }
        guard let preferenceVault, record.grants.contains(MacOSNoViewCapabilities.secretPreferences) else { throw Failure.preference }
        return try preferenceVault.open(record.encryptedPreferences, installationID: record.id)
    }

    private func preferenceIndex(_ state: State, installationID: UUID, generation: UInt64) throws -> Int {
        guard let index = state.records.firstIndex(where: { $0.id == installationID }) else { throw Failure.missing }
        let record = state.records[index]
        guard record.generation == generation else { throw Failure.stale }
        guard record.phase == .active, record.enabled else { throw Failure.inactive }
        return index
    }

    private func preferenceValues(_ record: Record, manifest: RaycastExtensionManifest) throws
        -> [RaycastStorePreferenceKey: RaycastExtensionManifest.PreferenceValue] {
        var result: [RaycastStorePreferenceKey: RaycastExtensionManifest.PreferenceValue] = [:]
        let preferences = record.preferences ?? []
        guard preferences.count <= 128 else { throw Failure.limit }
        for item in preferences {
            let field = try preferenceField(item.key, manifest: manifest)
            guard (!["file", "directory", "appPicker"].contains(field.type) ||
                   record.grants.contains(MacOSNoViewCapabilities.selectedPreferences)),
                  result[item.key] == nil, Self.acceptsOrdinaryPreference(field, item.value) else { throw Failure.preference }
            result[item.key] = item.value
        }
        return result
    }

    private func preferenceField(_ key: RaycastStorePreferenceKey, manifest: RaycastExtensionManifest) throws
        -> RaycastExtensionManifest.Field {
        let fields: [RaycastExtensionManifest.Field]
        switch key.scope {
        case .extensionWide: fields = manifest.preferences
        case .command(let id):
            guard let command = manifest.commands.first(where: { $0.id == id }) else { throw Failure.preference }
            fields = command.preferences
        }
        let matches = fields.filter { $0.name == key.name }
        guard !key.name.isEmpty, key.name.utf8.count <= 256,
              !key.name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              matches.count == 1, let field = matches.first,
              ["textfield", "checkbox", "dropdown", "password", "file", "directory", "appPicker"].contains(field.type) else { throw Failure.preference }
        return field
    }

    private static func acceptsOrdinaryPreference(_ field: RaycastExtensionManifest.Field,
                                                  _ value: RaycastExtensionManifest.PreferenceValue) -> Bool {
        guard field.type != "password", field.accepts(value) else { return false }
        if case .string(let text) = value { return text.utf8.count <= 4_096 }
        return true
    }

    public func setEnabled(installationID: UUID, expectedGeneration: UInt64, enabled: Bool) async throws -> RaycastStoreInstallation {
        guard let receipt = try await mutate(installationID: installationID, expectedGeneration: expectedGeneration, enabled: enabled, remove: false) else {
            throw Failure.corrupt
        }
        return receipt
    }
    func setDefaultOffCommand(_ installation: RaycastStoreInstallation, commandID: String, enabled: Bool) async throws
        -> RaycastStoreInstallation {
        guard let receipt = try await mutate(installationID: installation.id, expectedGeneration: installation.generation,
            enabled: true, remove: false, commandChange: (commandID, enabled)) else { throw Failure.corrupt }
        return receipt
    }

    public func uninstall(installationID: UUID, expectedGeneration: UInt64) async throws {
        _ = try await mutate(installationID: installationID, expectedGeneration: expectedGeneration, enabled: false, remove: true)
    }
    private func mutate(installationID: UUID, expectedGeneration: UInt64, enabled: Bool, remove: Bool,
                        commandChange: (id: String, enabled: Bool)? = nil) async throws -> RaycastStoreInstallation? {
        let fd = try lock(); defer { unlock(fd) }
        var state = try read()
        guard let index = state.records.firstIndex(where: { $0.id == installationID }) else { throw Failure.missing }
        var record = state.records[index]
        guard record.generation == expectedGeneration, record.phase != .prepared, record.generation < UInt64.max else { throw Failure.stale }
        var nextEnabledCommands = record.enabledDefaultOffCommands
        if let commandChange {
            guard anchor != nil, record.phase == .active, record.enabled else { throw Failure.inactive }
            let source = try record.source
            guard let command = try verified(record).manifest.commands.first(where: { $0.id == commandChange.id }),
                  MacOSReviewedDefaultOffCommand.permitsOptIn(command, source: source) else { throw Failure.identity }
            var ids = nextEnabledCommands ?? []
            guard ids.contains(command.id) != commandChange.enabled else { return try receipt(record) }
            if commandChange.enabled { ids.insert(command.id) } else { ids.remove(command.id) }
            nextEnabledCommands = ids.isEmpty ? nil : ids
        }
        record.generation += 1; record.enabled = false; record.phase = .pending
        record.toolAuthorizations = nil
        record.aiRequestAuthorizations = nil
        try trust.quarantine(installationID: record.id, before: record.generation)
        if commandChange?.enabled == false {
            record.enabledDefaultOffCommands = nextEnabledCommands
        }
        state.records[index] = record
        // Lifecycle changes invalidate the user's earlier update confirmation.
        // Persist candidate removal with quarantine, including failed stop paths.
        state.candidates?.removeAll { $0.id == record.id }
        do { try write(state) }
        catch {
            // The independent anchor may have advanced even if local replacement
            // failed. Immediately request revocation of any old live sessions;
            // never report success or proceed to enable/remove in this case.
            let writeFailure = error
            try? await trust.revoke(installationID: record.id, before: record.generation)
            throw writeFailure
        }
        // Durable quarantine precedes the await. Failed/aborted termination leaves
        // pending disabled state visible on restart; explicit retry requires new gen.
        try await trust.revoke(installationID: record.id, before: record.generation)
        if remove {
            // Retain the durable disabled record until all owned sidecars are gone.
            // A crash or unlink failure can then be reconciled and retried by ID.
            if anchor != nil {
                try MacOSReviewedRaycastStorage(root: root).remove(installationID: record.id)
            }
            state.records.remove(at: index)
            try write(state)
            return nil
        }
        record.phase = .active; record.enabled = enabled
        record.enabledDefaultOffCommands = nextEnabledCommands
        state.records[index] = record
        try write(state); return try receipt(record)
    }
}
