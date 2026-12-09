import CoreServices
import Darwin
import Foundation

/// A history position belongs to one authorized root on one device stream.
public struct FileIndexVolumeHistory: Equatable, Sendable {
    public struct Identity: Codable, Equatable, Sendable {
        public let path: String
        public let relativePath: String
        public let historyUUID: UUID
        public let inode: UInt64
    }

    public struct Anchor: Codable, Hashable, Sendable {
        public let eventID: UInt64
        public let path: String

        public init(eventID: UInt64, path: String) {
            self.eventID = eventID
            self.path = path
        }
    }

    public struct Checkpoint: Codable, Equatable, Sendable {
        public let identity: Identity
        public let configuration: String
        public let eventID: UInt64
        public let anchors: [Anchor]?

        public init(identity: Identity, configuration: String, eventID: UInt64, anchors: [Anchor]? = nil) {
            self.identity = identity
            self.configuration = configuration
            self.eventID = eventID
            self.anchors = anchors
        }
    }

    public let identity: Identity
    public let device: Int32
    private let mount: String

    /// Resolve the real object first. In particular, an APFS firmlink such as
    /// /Users is not lexically under /System/Volumes/Data.
    public init?(authorizedRoot: String) {
        guard authorizedRoot.hasPrefix("/"),
              !authorizedRoot.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                .contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              let physical = realpath(authorizedRoot, nil) else { return nil }
        defer { free(physical) }
        let resolved = String(cString: physical)
        var root = stat()
        var fs = statfs()
        guard lstat(authorizedRoot, &root) == 0, root.st_mode & S_IFMT == S_IFDIR,
              statfs(authorizedRoot, &fs) == 0, let streamUUID = FSEventsCopyUUIDForDevice(root.st_dev),
              let historyUUID = UUID(uuidString: CFUUIDCreateString(nil, streamUUID) as String) else { return nil }
        let mount = withUnsafeBytes(of: &fs.f_mntonname) { String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
        let prefix = mount == "/" ? "/" : mount + "/"
        let relative = resolved.hasPrefix(prefix) ? String(resolved.dropFirst(prefix.count)) : String(resolved.dropFirst())
        // Never widen the subscription to the volume, even if the locator
        // encounters a firmlink or a root that is itself a mount point.
        guard !relative.isEmpty, resolved != mount else { return nil }
        var translated = stat()
        guard lstat(prefix + relative, &translated) == 0,
              translated.st_dev == root.st_dev, translated.st_ino == root.st_ino else { return nil }
        self.init(identity: .init(path: authorizedRoot, relativePath: relative, historyUUID: historyUUID, inode: root.st_ino),
                  device: root.st_dev, mount: mount)
    }

    init(identity: Identity, device: Int32, mount: String) {
        self.identity = identity
        self.device = device
        self.mount = mount
    }

    public func replayPosition(_ checkpoint: Checkpoint?, configuration: String, upperEventID: UInt64) -> UInt64? {
        guard let checkpoint, checkpoint.identity == identity,
              checkpoint.configuration == configuration, checkpoint.eventID > 0,
              checkpoint.eventID != kFSEventStreamEventIdSinceNow, checkpoint.eventID <= upperEventID else { return nil }
        return checkpoint.eventID
    }

    /// Roots spanning multiple devices cannot be certified by one journal.
    /// Respect the hard home-Library boundary that is also used by the scanner.
    public static func eligibleRoots(_ roots: [String], skippedLibrary: String) -> [String: Self] {
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        guard count > 0, let mounts else { return [:] }
        defer { free(mounts) }
        let mountPaths = (0..<Int(count)).map { index -> String in
            var name = mounts[index].f_mntonname
            return withUnsafeBytes(of: &name) {
                String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
            }
        }
        func beneath(_ path: String, _ root: String) -> Bool { path.hasPrefix(root + "/") }
        func libraryBoundary(_ nested: String, _ outer: String) -> Bool {
            outer != skippedLibrary && beneath(skippedLibrary, outer)
                && (nested == skippedLibrary || beneath(nested, skippedLibrary))
        }
        var volumes: [String: Self] = [:]
        var physical: [String: String] = [:]
        for root in roots {
            if let resolved = realpath(root, nil) {
                physical[root] = String(cString: resolved)
                free(resolved)
            }
            volumes[root] = Self(authorizedRoot: root)
        }
        return volumes.filter { root, volume in
            guard let path = physical[root] else { return false }
            let mountedPath = (volume.mount == "/" ? "" : volume.mount) + "/" + volume.identity.relativePath
            // Mounts are reported using either the configured path or a
            // physical/device-relative spelling. Translate back to the scanner's
            // path domain before applying the exact same ownership boundary.
            let aliases = Set([root, path, mountedPath])
            let ownsNestedMount = mountPaths.contains { mountPath in
                aliases.contains { alias in
                    guard beneath(mountPath, alias) else { return false }
                    let configuredMount = root + mountPath.dropFirst(alias.count)
                    return ownsIndexPath(configuredMount, root: root, skippedLibrary: skippedLibrary)
                }
            }
            guard !ownsNestedMount else { return false }
            return !roots.contains { other in
                guard other != root else { return false }
                if beneath(other, root) { return !libraryBoundary(other, root) }
                if beneath(root, other) { return !libraryBoundary(root, other) }
                guard let otherPhysical = physical[other] else { return false }
                if path == otherPhysical || beneath(path, otherPhysical) || beneath(otherPhysical, path) { return true }
                // System aliases may resolve on the same device to the same relative subtree.
                guard let peer = volumes[other], peer.device == volume.device else { return false }
                let a = volume.identity.relativePath, b = peer.identity.relativePath
                return a == b || beneath(a, b) || beneath(b, a)
            }
        }
    }

    /// Ownership shared by traversal and replay. Home traversal does not
    /// enter Library, but an explicitly authorized Library scope may.
    public static func ownsIndexPath(_ path: String, root: String, skippedLibrary: String) -> Bool {
        func contains(_ path: String, in root: String) -> Bool {
            path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
        }
        if path == root { return true }
        return contains(path, in: root)
            && !(root != skippedLibrary && contains(skippedLibrary, in: root) && contains(path, in: skippedLibrary))
    }

    public func currentEventID() -> UInt64 {
        FSEventsGetLastEventIdForDeviceBeforeTime(device, CFAbsoluteTimeGetCurrent())
    }

    /// Accept only exact root-relative members, then map back to the path used
    /// by database rows and grants. Do not standardize away a traversal.
    public func authorizedPath(for eventPath: String) -> String? {
        let path = eventPath.hasPrefix("/") ? String(eventPath.dropFirst()) : eventPath
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        if path == identity.relativePath { return identity.path }
        guard path.hasPrefix(identity.relativePath + "/") else { return nil }
        return identity.path + path.dropFirst(identity.relativePath.count)
    }

    public func isCurrent() -> Bool {
        Self(authorizedRoot: identity.path).map {
            $0.identity == identity && $0.device == device && $0.mount == mount
        } ?? false
    }
}

/// Seed only from real events returned through a completed device history
/// barrier. Sparse successful windows remain usable if a wider probe fails.
public struct FileIndexStartupAnchors {
    public static let minimumPreferred = 4
    public static let maximum = 8
    public private(set) var anchors: [FileIndexVolumeHistory.Anchor] = []

    public init() {}

    public var needsMore: Bool { anchors.count < Self.minimumPreferred }

    public mutating func merge(_ events: [FileIndexVolumeReplay.Event]) {
        let candidates = anchors + events.compactMap { event in
            guard event.id > 1, event.id < UInt64.max,
                  event.flags & UInt32(kFSEventStreamEventFlagHistoryDone) == 0 else { return nil }
            return FileIndexVolumeHistory.Anchor(eventID: event.id, path: event.path)
        }
        var seen: Set<String> = []
        anchors.removeAll(keepingCapacity: true)
        for candidate in candidates.sorted(by: { a, b in
            a.eventID == b.eventID ? a.path < b.path : a.eventID > b.eventID
        }) where seen.insert(candidate.path).inserted {
            anchors.append(candidate)
            if anchors.count == Self.maximum { break }
        }
    }
}

/// A bounded replay barrier. A cursor may be proposed only after the caller
/// applies all delivered changes and confirms that the stream is still current.
public struct FileIndexVolumeReplay {
    public struct Event: Equatable, Sendable {
        public let path: String
        public let flags: UInt32
        public let id: UInt64
        fileprivate var oversizedCallbackCount: Int? = nil

        public init(path: String, flags: UInt32, id: UInt64) {
            self.path = path
            self.flags = flags
            self.id = id
        }

        // Check the limit before materializing any native paths.
        static func nativeBatch(count: Int, materialize: () -> [Self]) -> [Self] {
            guard count > 4_096 else { return materialize() }
            var marker = Self(path: "", flags: 0, id: 0)
            marker.oversizedCallbackCount = count
            return [marker]
        }
    }

    public enum ReplayFailure: String, Sendable {
        case callbackBudget, userDropped, kernelDropped, eventIDsWrapped, scopeIdentityChanged
        case recursiveOwnedPath, recursiveExcludedPath, recursiveUnknownPath
        case invalidEvent, rawBudget, bufferedBudget, planBudget, invalidated
    }

    public private(set) var failure: ReplayFailure?
    public private(set) var oversizedCallbackCount = 0
    public private(set) var rawCount = 0

    public enum Delivery: Equatable {
        case waiting
        case reconcile
        case apply([Event], Ticket)
    }

    public struct Ticket: Equatable, Sendable {
        public let eventID: UInt64
        fileprivate let nonce: UUID
    }

    private let volume: FileIndexVolumeHistory
    private let configuration: String
    private let start: UInt64
    private let limit: Int
    private var buffered: [Event] = []
    private struct EventKey: Hashable {
        let path: String
        let flags: UInt32
    }
    private let startup: StartupPolicy?
    private var positions: [EventKey: Int] = [:]
    private var witnesses: Set<FileIndexVolumeHistory.Anchor> = []

    /// Only startup replay compacts history. Keep anchors verbatim and
    /// deduplicate actionable events by exact path and flags so a rename or
    /// permission change is never hidden by a later metadata notification.
    public struct StartupPolicy: Sendable {
        fileprivate let library: String
        fileprivate let checkpoint: FileIndexVolumeHistory.Checkpoint?
        fileprivate let rawLimit: Int

        public init(skippedLibrary: String, checkpoint: FileIndexVolumeHistory.Checkpoint? = nil, rawLimit: Int = 65_536) {
            self.library = skippedLibrary
            self.checkpoint = checkpoint
            self.rawLimit = max(0, rawLimit)
        }
    }

    public static let startupSeedLookbacks: [UInt64] = [8_192, 32_768, 131_072, 524_288]
    private var high: UInt64
    private var delivered: Ticket?
    private var historyBarrierPending = false
    private var ready: Bool = false

    public init(volume: FileIndexVolumeHistory, since: UInt64, configuration: String, limit: Int = 4096, startup: StartupPolicy? = nil) {
        self.volume = volume
        self.start = since
        self.configuration = configuration
        self.high = since
        self.limit = max(0, limit)
        self.startup = startup
    }

    /// Stage an exact page in a provisional plan. The caller must discard all
    /// staged work unless the history barrier and its saved witness validate.
    public mutating func receive(_ batch: [Event], stage: (([Event]) -> Bool)? = nil) -> Delivery {
        guard failure == nil else { return .reconcile }
        for event in batch {
            let flags = event.flags
            if let count = event.oversizedCallbackCount {
                oversizedCallbackCount = count
                return invalidate(.callbackBudget)
            }
            if flags & UInt32(kFSEventStreamEventFlagUserDropped) != 0 { return invalidate(.userDropped) }
            if flags & UInt32(kFSEventStreamEventFlagKernelDropped) != 0 { return invalidate(.kernelDropped) }
            if flags & UInt32(kFSEventStreamEventFlagEventIdsWrapped) != 0 { return invalidate(.eventIDsWrapped) }
            if flags & UInt32(kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount) != 0 {
                return invalidate(.scopeIdentityChanged)
            }
            if flags & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 {
                guard let path = volume.authorizedPath(for: event.path) else { return invalidate(.recursiveUnknownPath) }
                if let startup, !FileIndexVolumeHistory.ownsIndexPath(path, root: volume.identity.path, skippedLibrary: startup.library) {
                    return invalidate(.recursiveExcludedPath)
                }
                return invalidate(.recursiveOwnedPath)
            }
            if flags & UInt32(kFSEventStreamEventFlagHistoryDone) != 0 {
                if !ready { historyBarrierPending = true }
                ready = true
                continue
            }
            guard let path = volume.authorizedPath(for: event.path), event.id >= start,
                  event.id != kFSEventStreamEventIdSinceNow else { return invalidate(.invalidEvent) }
            let normalized = Event(path: path, flags: flags, id: event.id)
            if let startup {
                guard rawCount < startup.rawLimit else { return invalidate(.rawBudget) }
                rawCount += 1
                guard FileIndexVolumeHistory.ownsIndexPath(path, root: volume.identity.path, skippedLibrary: startup.library)
                else { continue }

                if let checkpoint = startup.checkpoint, event.id <= checkpoint.eventID {
                    let witness = FileIndexVolumeHistory.Anchor(eventID: event.id, path: path)
                    guard checkpoint.anchors?.contains(witness) == true else { continue }
                    guard witnesses.insert(witness).inserted else { continue }
                } else {
                    let key = EventKey(path: path, flags: flags)
                    if let index = positions[key] {
                        if buffered[index].id < event.id { buffered[index] = normalized }
                        high = max(high, event.id)
                        continue
                    }
                }
            }
            if buffered.count == limit {
                guard startup?.checkpoint != nil, limit > 0, let stage else { return invalidate(.bufferedBudget) }
                guard stage(buffered) else { return invalidate(.planBudget) }
                buffered.removeAll(keepingCapacity: true)
                positions.removeAll(keepingCapacity: true)
            }
            if let startup, startup.checkpoint.map({ event.id > $0.eventID }) ?? true {
                positions[EventKey(path: path, flags: flags)] = buffered.count
            }
            buffered.append(normalized)
            // File events in one delivery need not be sorted by ID.
            high = max(high, event.id)
        }
        return takeReady()
    }

    /// Called after the writer has applied and cleaned up the entire delivery.
    /// A failed or stale write never produces a checkpoint.
    public mutating func finish(_ ticket: Ticket, committed: Bool) -> FileIndexVolumeHistory.Checkpoint? {
        guard failure == nil, delivered == ticket else { return nil }
        delivered = nil
        guard committed, volume.isCurrent() else { _ = invalidate(); return nil }
        return .init(identity: volume.identity, configuration: configuration, eventID: ticket.eventID)
    }

    public mutating func takeReady() -> Delivery {
        guard failure == nil else { return .reconcile }
        guard ready, delivered == nil else { return .waiting }
        guard historyBarrierPending || !buffered.isEmpty else { return .waiting }
        historyBarrierPending = false
        let ticket = Ticket(eventID: high, nonce: UUID())
        delivered = ticket
        let events = buffered
        buffered = []
        positions.removeAll()
        witnesses.removeAll()
        return .apply(events, ticket)
    }

    @discardableResult
    public mutating func invalidate(_ reason: ReplayFailure = .invalidated) -> Delivery {
        if failure == nil { failure = reason }
        buffered = []
        positions.removeAll()
        witnesses.removeAll()
        delivered = nil
        return .reconcile
    }
}

/// One subscription per authorized directory, including disjoint roots on the
/// same volume. The queue owns delivery and lifecycle.
public final class FileIndexDeviceEventStream {
    private final class Receiver {
        let receive: ([FileIndexVolumeReplay.Event]) -> Void
        init(_ receive: @escaping ([FileIndexVolumeReplay.Event]) -> Void) { self.receive = receive }
    }

    private var stream: FSEventStreamRef?

    public init?(volume: FileIndexVolumeHistory, since: UInt64, queue: DispatchQueue,
                 receive: @escaping ([FileIndexVolumeReplay.Event]) -> Void) {
        guard volume.isCurrent() else { return nil }
        let receiver = Receiver(receive)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(receiver).toOpaque(),
            retain: { ptr in
                guard let ptr else { return nil }
                let receiver = Unmanaged<Receiver>.fromOpaque(ptr)
                _ = receiver.retain()
                return UnsafeRawPointer(receiver.toOpaque())
            }, release: { ptr in
                if let ptr { Unmanaged<Receiver>.fromOpaque(ptr).release() }
            }, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreateRelativeToDevice(nil, { _, context, count, paths, flags, ids in
            guard let context else { return }
            let receiver = Unmanaged<Receiver>.fromOpaque(context).takeUnretainedValue()
            let names = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            receiver.receive(FileIndexVolumeReplay.Event.nativeBatch(count: count) {
                (0..<count).map { .init(path: String(cString: names[$0]), flags: flags[$0], id: ids[$0]) }
            })
        }, &context, volume.device, [volume.identity.relativePath] as CFArray, since, 0.2, flags) else { return nil }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    public func stop() {
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    deinit { stop() }
}
