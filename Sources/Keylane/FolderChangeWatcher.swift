import CoreServices
import Darwin
import Foundation

/// Shared live notification transport. Consumers own filtering, reconciliation and authorization.
/// The durable file index has a separate per-device replay/checkpoint contract.
final class FolderChangeWatcher {
    struct Event {
        let path: String
        let flags: FSEventStreamEventFlags
        var isDirectory: Bool { flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0 }
        var hasDirectoryMetadataChange: Bool {
            isDirectory && flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemFinderInfoMod |
                                                          kFSEventStreamEventFlagItemInodeMetaMod) != 0
        }
        var isRemovalOrRename: Bool {
            flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved |
                                            kFSEventStreamEventFlagItemRenamed) != 0
        }
        var isReplacement: Bool {
            flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated |
                kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed) != 0
        }
    }

    struct Batch {
        let events: [Event]
        let rebuildWatch: Bool
    }

    private struct Location {
        let configured: String
        let physical: String
        let original: String
    }

    private let latency: TimeInterval
    private var stream: FSEventStreamRef?
    private var locations: [Location] = []
    private var watchPaths: Set<String> = []
    var ignoresDirectory: (String) -> Bool = { _ in false }
    var changed: ((_ rebuildWatch: Bool) -> Void)?
    var batchChanged: ((Batch) -> Void)?
    var isWatching: Bool { stream != nil }
    #if KEYLANE_SCRIPT_TESTING
    private(set) var testStreamStarts = 0
    #endif

    init(latency: TimeInterval = 0.7) { self.latency = latency }
    deinit { stop() }

    func start(roots: [String], force: Bool = false) {
        guard !roots.isEmpty else { stop(); return }
        var nextPaths = Set<String>()
        let nextLocations = roots.map { path -> Location in
            let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            let resolved = Self.nearestDirectory(to: url)
            nextPaths.insert(resolved.watch)
            let original: String
            if url.path == "/" { original = "/" }
            else {
                let parent = Self.nearestDirectory(to: url.deletingLastPathComponent())
                original = URL(fileURLWithPath: parent.physical, isDirectory: true).appendingPathComponent(url.lastPathComponent).path
                if original != resolved.physical { nextPaths.insert(parent.watch) }
            }
            return .init(configured: url.path, physical: resolved.physical, original: original)
        }
        if !force, stream != nil, nextPaths == watchPaths {
            locations = nextLocations
            return
        }
        stop()
        locations = nextLocations
        watchPaths = nextPaths
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        guard let stream = FSEventStreamCreate(nil, { stream, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderChangeWatcher>.fromOpaque(info).takeUnretainedValue()
            guard watcher.stream == stream else { return }
            let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as! [String]
            watcher.handle(paths: paths, flags: UnsafeBufferPointer(start: flags, count: count))
        }, &context, Array(nextPaths) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
           latency, FSEventStreamCreateFlags(flags)) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        self.stream = stream
        #if KEYLANE_SCRIPT_TESTING
        testStreamStarts += 1
        #endif
    }

    func stop() {
        locations = []
        watchPaths = []
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private static func nearestDirectory(to path: URL) -> (watch: String, physical: String) {
        var directory = path
        var suffix: [String] = []
        var isDirectory: ObjCBool = false
        while directory.path != "/",
              !FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) || !isDirectory.boolValue {
            suffix.append(directory.lastPathComponent)
            directory.deleteLastPathComponent()
        }
        let physical: String
        if let resolved = realpath(directory.path, nil) {
            physical = String(cString: resolved)
            free(resolved)
        } else { physical = directory.path }
        let root = suffix.reversed().reduce(URL(fileURLWithPath: physical, isDirectory: true)) {
            $0.appendingPathComponent($1, isDirectory: true)
        }
        return (physical, root.path)
    }

    private func deliver(_ events: [Event] = [], rebuild: Bool = false) {
        if let batchChanged { batchChanged(.init(events: events, rebuildWatch: rebuild)) }
        else { changed?(rebuild) }
    }

    private func handle(paths: [String], flags: UnsafeBufferPointer<FSEventStreamEventFlags>) {
        let recovery = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped |
            kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged |
            kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)
        if flags.contains(where: { $0 & recovery != 0 }) {
            deliver(rebuild: true)
            return
        }
        var events: [Event] = []
        var notifyLegacy = false
        for (rawPath, flags) in zip(paths, flags) {
            // /tmp and /var are spellings of physical roots delivered by FSEvents.
            let path: String
            if ["/tmp", "/var"].contains(rawPath) || rawPath.hasPrefix("/tmp/") || rawPath.hasPrefix("/var/") {
                path = "/private" + rawPath
            } else { path = rawPath }
            let event = Event(path: path, flags: flags)
            let eventPrefix = Self.prefix(path)
            if event.isReplacement, locations.contains(where: {
                $0.physical == path || $0.original == path ||
                    $0.physical.hasPrefix(eventPrefix) || $0.original.hasPrefix(eventPrefix)
            }) {
                deliver(rebuild: true)
                return
            }
            for location in locations {
                if path == location.physical {
                    if batchChanged == nil { notifyLegacy = true; continue }
                    events.append(.init(path: location.configured, flags: flags))
                } else {
                    let prefix = Self.prefix(location.physical)
                    guard path.hasPrefix(prefix) else { continue }
                    let relative = path.dropFirst(prefix.count)
                    let components = relative.split(separator: "/")
                    let directories = event.isDirectory ? components[...] : components.dropLast()
                    guard components.last?.hasPrefix(".") != true,
                          !directories.contains(where: { ignoresDirectory(String($0)) }) else { continue }
                    if batchChanged == nil { notifyLegacy = true; continue }
                    events.append(.init(path: Self.prefix(location.configured) + relative, flags: flags))
                }
                if events.count >= 512 { deliver(rebuild: true); return }
            }
        }
        if notifyLegacy || !events.isEmpty { deliver(events) }
    }

    private static func prefix(_ path: String) -> String { path == "/" ? "/" : path + "/" }
}
