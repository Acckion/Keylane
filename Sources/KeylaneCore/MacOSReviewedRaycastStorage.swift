import CryptoKit
import Foundation
import KeylaneBootstrapWire

/// Commits both guest stores in one atomic replacement. An absent field falls
/// back to the corresponding pre-envelope file until that store is first written.
struct MacOSReviewedRaycastStorage: Sendable {
    private struct Snapshot: Codable {
        var cache: Data?
        var localStorage: Data?
        var sealedStorage: Data?
        var supportFiles: Data?
        var supportMetadata: [String: SupportFileAttributes]?
    }

    let root: URL
    private let tokenKey: (@Sendable (Bool) throws -> SymmetricKey)?

    init(root: URL, tokenKey: (@Sendable (Bool) throws -> SymmetricKey)? = nil) {
        self.root = root
        self.tokenKey = tokenKey
    }

    private static let limit = 168 * 1024

    func directories(for ticket: StoreGuestRunTicket) -> TrialExtensionDirectories? {
        #if KEYLANE_LOCAL_STORE_TEST
        if ticket.launchContext.isLocalTrialCommand, let id = UUID(uuidString: ticket.installation.id) {
            return TrialExtensionDirectories(root: root, installationID: id)
        }
        #endif
        return nil
    }

    func read(for ticket: StoreGuestRunTicket, cache allowedCache: Bool, localStorage allowedStorage: Bool,
              support allowedSupport: Bool = false) throws -> (cache: String?, localStorage: String?, supportFiles: [String: Data]?,
              supportMetadata: [String: SupportFileAttributes]?) {
        let snapshot = try load(ticket.installation.id)
        let cache = allowedCache
            ? try snapshot.cache.map { String(decoding: $0, as: UTF8.self) } ?? MacOSReviewedRaycastCache(root: root).read(for: ticket)
            : nil
        let storage: String?
        if allowedStorage, let sealed = snapshot.sealedStorage {
            guard let tokenKey else { throw CocoaError(.fileReadNoPermission) }
            let data = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: tokenKey(false),
                                        authenticating: Data(ticket.installation.id.utf8))
            guard try MacOSReviewedRaycastLocalStorage.validate(data) else { throw CocoaError(.fileReadCorruptFile) }
            storage = String(decoding: data, as: UTF8.self)
        } else {
            storage = allowedStorage
            ? try snapshot.localStorage.map { String(decoding: $0, as: UTF8.self) } ?? MacOSReviewedRaycastLocalStorage(root: root).read(for: ticket)
            : nil
        }
        let support = allowedSupport ? try snapshot.supportFiles.map {
            try JSONDecoder().decode([String: Data].self, from: $0)
        } ?? [:] : nil
        return (cache, storage, support, allowedSupport ? snapshot.supportMetadata : nil)
    }

    func write(cache: Data?, localStorage: Data?, supportFiles: Data? = nil,
               supportMetadata: [String: SupportFileAttributes]? = nil, for ticket: StoreGuestRunTicket) throws {
        var snapshot = try load(ticket.installation.id)
        if let cache {
            try MacOSReviewedRaycastCache.validate(cache)
            snapshot.cache = cache
        }
        if let localStorage {
            // Seal the entire map together to preserve atomicity and the original quota.
            if try MacOSReviewedRaycastLocalStorage.validate(localStorage) {
                guard let tokenKey, let sealed = try AES.GCM.seal(localStorage,
                    using: tokenKey(snapshot.sealedStorage == nil),
                    authenticating: Data(ticket.installation.id.utf8)).combined else {
                    throw CocoaError(.fileWriteNoPermission)
                }
                snapshot.sealedStorage = sealed
                snapshot.localStorage = nil
            } else {
                snapshot.sealedStorage = nil
                snapshot.localStorage = localStorage
            }
        }
        try Self.validateSupport(supportFiles, metadata: supportMetadata)
        if let supportFiles {
            snapshot.supportFiles = supportFiles
            snapshot.supportMetadata = supportMetadata
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let data = try encoder.encode(snapshot)
        guard data.count <= Self.limit else { throw CocoaError(.fileWriteOutOfSpace) }
        if let supportFiles, let directories = directories(for: ticket) {
            try directories.prepare(assets: nil, support: JSONDecoder().decode([String: Data].self, from: supportFiles))
        }
        try data.write(to: file(ticket.installation.id), options: .atomic)
    }

    static func validateSupport(_ data: Data?, metadata: [String: SupportFileAttributes]?) throws {
        guard let data else {
            guard metadata == nil else { throw CocoaError(.fileReadCorruptFile) }
            return
        }
        try MacOSReviewedRaycastAssets.validateSupport(data)
        if let metadata {
            let files = try JSONDecoder().decode([String: Data].self, from: data)
            guard SupportFileMap.isValid(files, metadata: metadata) else { throw CocoaError(.fileReadCorruptFile) }
        }
    }

    func remove(installationID: UUID) throws {
        // Clear legacy fallbacks before the envelope so a retry cannot resurrect stale data.
        try MacOSReviewedRaycastCache(root: root).remove(installationID: installationID)
        try MacOSReviewedRaycastLocalStorage(root: root).remove(installationID: installationID)
        try TrialExtensionDirectories(root: root, installationID: installationID).remove()
        try Self.unlinkIfPresent(file(installationID.uuidString))
    }

    static func unlinkIfPresent(_ url: URL) throws {
        // Never descend into a directory or follow a link at the expected file path.
        try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw CocoaError(.fileWriteUnknown) }
            while Darwin.unlink(path) != 0 {
                switch errno {
                case ENOENT: return
                case EINTR: continue
                default: throw CocoaError(.fileWriteUnknown)
                }
            }
        }
    }

    private func file(_ installationID: String) -> URL {
        let digest = MacOSExtensionBuild.hash(Data(installationID.utf8))
        return root.appendingPathComponent("storage-\(digest).json")
    }

    private func load(_ installationID: String) throws -> Snapshot {
        let descriptor = Darwin.open(file(installationID).path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if descriptor == -1 && errno == ENOENT { return .init() }
        guard descriptor >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1, info.st_size <= Self.limit,
              let data = try handle.read(upToCount: Self.limit + 1), data.count <= Self.limit else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        if let cache = snapshot.cache { try MacOSReviewedRaycastCache.validate(cache) }
        if let localStorage = snapshot.localStorage {
            guard snapshot.sealedStorage == nil else { throw CocoaError(.fileReadCorruptFile) }
            try MacOSReviewedRaycastLocalStorage.validate(localStorage, allowTokens: false)
        }
        try Self.validateSupport(snapshot.supportFiles, metadata: snapshot.supportMetadata)
        return snapshot
    }
}
