import CoreServices
import Darwin
import Foundation
@testable import KeylaneCore

private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw NSError(domain: message, code: 1) }
}

private final class Mailbox {
    private let lock = NSLock()
    private var events: [FileIndexVolumeReplay.Event] = []
    func send(_ batch: [FileIndexVolumeReplay.Event]) { lock.withLock { events += batch } }
    func take() -> [FileIndexVolumeReplay.Event] { lock.withLock { defer { events = [] }; return events } }
}

@main
struct HistoryCheck {
    static func main() {
        do { try check() } catch {
            fputs("Volume history check failed: \(error.localizedDescription) [\(error)]\n", stderr)
            exit(1)
        }
    }

    static func check() throws {
        try require(CommandLine.arguments.count == 3, "Expected two temporary directory paths")
        let a = CommandLine.arguments[1], b = CommandLine.arguments[2]
        guard let first = FileIndexVolumeHistory(authorizedRoot: a) else {
            throw NSError(domain: "Cannot resolve Data volume history", code: 1)
        }
        var image = stat()
        try require(stat(b, &image) == 0 && first.device != image.st_dev, "Fixture roots must be on different devices")
        let fixture = URL(fileURLWithPath: a).deletingLastPathComponent().path
        let fakeLibrary = a + "/Library"
        let cloud = fakeLibrary + "/cloud"
        let nested = a + "/ordinary/nested"
        try FileManager.default.createDirectory(atPath: cloud, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: nested, withIntermediateDirectories: true)
        try require(FileIndexVolumeHistory.eligibleRoots([a, cloud], skippedLibrary: fakeLibrary).count == 2,
                    "Explicit Library subtree was not separated from the home scope")
        try require(FileIndexVolumeHistory.eligibleRoots([a, nested], skippedLibrary: fakeLibrary).isEmpty,
                    "Overlapping ordinary paths were certified independently")
        try require(FileIndexVolumeHistory.eligibleRoots([fixture], skippedLibrary: fakeLibrary).isEmpty,
                    "Root enclosing an actual foreign mount was certified by one journal")
        let excludedMount = URL(fileURLWithPath: b).deletingLastPathComponent().path
        try require(FileIndexVolumeHistory.eligibleRoots([fixture], skippedLibrary: excludedMount)[fixture] != nil,
                    "A real mount under the skipped Library disqualified its parent from replay")
        try require(FileIndexVolumeHistory.eligibleRoots([fixture], skippedLibrary: excludedMount + "-neighbor").isEmpty,
                    "A real mount outside the exact Library boundary was allowed")
        print("PASS explicit Library boundary, ordinary overlaps, and the same real mount inside and outside the scan scope")
        let other = FileIndexVolumeHistory(authorizedRoot: b)
        if let other {
            try require(first.identity.historyUUID != other.identity.historyUUID, "Image reused the Data volume history domain")
        } else {
            try require(FSEventsCopyUUIDForDevice(image.st_dev) == nil, "Image history exists but root resolution failed")
            print("PASS separate APFS image has no system history UUID and must reconcile")
        }
        let queue = DispatchQueue(label: "keylane.fixture.volume")
        let liveA = Mailbox(), liveB = Mailbox()
        guard let sA = FileIndexDeviceEventStream(volume: first, since: UInt64(kFSEventStreamEventIdSinceNow), queue: queue, receive: liveA.send) else {
            throw NSError(domain: "Could not start Data volume live stream", code: 1)
        }
        let sB = other.flatMap { FileIndexDeviceEventStream(volume: $0, since: UInt64(kFSEventStreamEventIdSinceNow), queue: queue, receive: liveB.send) }
        try require(other == nil || sB != nil, "History-capable image cannot start a stream")
        func create(_ path: String) throws { try Data("fixture".utf8).write(to: URL(fileURLWithPath: path)) }
        try create(a + "/anchor")
        try create(b + "/anchor")
        func anchor(_ box: Mailbox, _ volume: FileIndexVolumeHistory) throws -> UInt64 {
            for _ in 0..<100 {
                if let event = box.take().last(where: { volume.authorizedPath(for: $0.path) == volume.identity.path + "/anchor" }) {
                    return event.id
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            throw NSError(domain: "Missing live anchor", code: 1)
        }
        let idA = try anchor(liveA, first)
        let idB = try other.map { try anchor(liveB, $0) }
        sA.stop()
        sB?.stop()
        try FileManager.default.moveItem(atPath: a + "/anchor", toPath: a + "/renamed")
        try create(a + "/new")
        try create(b + "/new")
        Thread.sleep(forTimeInterval: 1)

        let pointA = FileIndexVolumeHistory.Checkpoint(identity: first.identity, configuration: "A", eventID: idA)
        try require(first.replayPosition(pointA, configuration: "changed", upperEventID: .max) == nil, "Changed configuration accepted")
        try require(first.replayPosition(pointA, configuration: "A", upperEventID: idA - 1) == nil, "Regressed counter accepted")
        try require(first.replayPosition(pointA, configuration: "A", upperEventID: idA) == idA, "Matching device cursor refused")
        let observedUpper = first.currentEventID()
        if observedUpper < idA {
            print("NOTE per-device time lookup has not caught up with the live anchor; production must not use it to certify this checkpoint")
        }
        try require(first.authorizedPath(for: first.identity.relativePath + "-sibling/x") == nil, "Sibling escaped scope")
        try require(first.authorizedPath(for: first.identity.relativePath + "/../x") == nil, "Traversal escaped scope")
        if let other, let idB {
            try require(other.replayPosition(pointA, configuration: "A", upperEventID: .max) == nil, "Cross-volume cursor accepted")
            var replayB = FileIndexVolumeReplay(volume: other, since: idB, configuration: "B")
            try require(replayB.receive([.init(path: "", flags: UInt32(kFSEventStreamEventFlagUserDropped), id: 0)]) == .reconcile,
                        "Lost history did not select local reconciliation")
        }
        let indexURL = URL(fileURLWithPath: a).deletingLastPathComponent().appendingPathComponent("index.sqlite")
        let writer = try FileSearchIndex(url: indexURL)
        let prior = FileSearchIndex.VolumeRecoveryRecord(point: pointA)
        func metadata(_ path: String, volume: String) -> FileIndexRecord {
            .init(path: path, name: URL(fileURLWithPath: path).lastPathComponent, volume: volume,
                  modified: 10, directory: false, symlink: false)
        }
        let baseline = try writer.beginVolumeRecovery(root: a)!
        try writer.put(metadata(a + "/anchor", volume: "/"), root: a, epoch: "baseline")
        let seeded = try writer.completeVolumeRecovery(baseline, record: prior, whileCurrent: first.isCurrent)
        try require(seeded, "Failed to establish fixture baseline")
        try writer.put(metadata(b + "/new", volume: b), root: b, epoch: "local")
        let history = Mailbox()
        guard let s = FileIndexDeviceEventStream(volume: first, since: idA, queue: queue, receive: history.send) else {
            throw NSError(domain: "Could not start historical stream", code: 1)
        }
        defer { s.stop() }
        var replay = FileIndexVolumeReplay(volume: first, since: idA, configuration: "A")
        var delivered: FileIndexVolumeReplay.Delivery = .waiting
        for _ in 0..<100 {
            let batch = history.take()
            // Feed individual events to assert no patch appears until HistoryDone.
            for event in batch {
                let result = replay.receive([event])
                if result != .waiting { delivered = result }
            }
            if delivered != .waiting { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard case .apply(let events, let ticket) = delivered else {
            throw NSError(domain: "First volume did not independently replay: " + String(describing: delivered), code: 1)
        }
        try require(Set(events.map(\.path)).isSuperset(of: [a + "/anchor", a + "/renamed", a + "/new"]), "Replay missed offline changes")
        var failedWrite = replay
        try require(failedWrite.finish(ticket, committed: false) == nil && failedWrite.takeReady() == .reconcile,
                    "Failed write advanced cursor")
        let observer = try FileSearchIndex(url: indexURL)
        let scan = try writer.beginVolumeRecovery(root: a, requiring: prior)!
        let during = try observer.volumeRecovery(root: a)
        try require(during == nil, "Partial replay still appears recoverable to a second connection")
        // Equivalent lookup/write boundary for these regular fixture files.
        // The application will supply its scoped event classifier and metadata patch.
        let touched = Set(events.map(\.path)).subtracting([a])
        try writer.transaction {
            for path in touched {
                if FileManager.default.fileExists(atPath: path) {
                    try writer.put(metadata(path, volume: "/"), root: a, epoch: "replay")
                } else {
                    try writer.removeUnseenEntry(root: a, path: path, epoch: "replay")
                }
            }
        }
        let point = replay.finish(ticket, committed: true)
        try require(point?.eventID == ticket.eventID && ticket.eventID > idA, "Acknowledged replay did not advance")
        let published = try writer.completeVolumeRecovery(scan, record: .init(point: point!), whileCurrent: first.isCurrent)
        try require(published, "Did not publish after the complete index patch")
        let reopened = try FileSearchIndex(url: indexURL)
        let restored = try reopened.volumeRecovery(root: a)
        let indexed = try reopened.stats().entries
        var options = FileSearchOptions(roots: [a, b])
        options.ignorePatterns = []
        let removed = try reopened.search("anchor", options: options)
        let renamed = try reopened.search("renamed", options: options)
        try require(restored?.point == point && indexed == 3 && removed.isEmpty && renamed.count == 1,
                    "Reopened database disagrees with the applied replay")
        try require(replay.finish(ticket, committed: true) == nil, "Stale acknowledgement reused")
        let done = FileIndexVolumeReplay.Event(path: "", flags: UInt32(kFSEventStreamEventFlagHistoryDone), id: 0)
        var empty = FileIndexVolumeReplay(volume: first, since: idA, configuration: "A")
        guard case .apply(let unchanged, let emptyTicket) = empty.receive([done]) else {
            throw NSError(domain: "Empty history did not complete its barrier", code: 1)
        }
        try require(unchanged.isEmpty && emptyTicket.eventID == idA, "Empty history moved cursor")
        var dropped = FileIndexVolumeReplay(volume: first, since: idA, configuration: "A")
        try require(dropped.receive([.init(path: "", flags: UInt32(kFSEventStreamEventFlagKernelDropped), id: 0)]) == .reconcile,
                    "Kernel loss did not invalidate only this replay")
        var overflow = FileIndexVolumeReplay(volume: first, since: idA, configuration: "A", limit: 0)
        try require(overflow.receive([.init(path: first.identity.relativePath + "/new", flags: 0, id: idA)]) == .reconcile,
                    "Overflow was silently lost")
        print("PASS Data volume replays offline changes independently, rejects invalid configuration/IDs, and advances only on acknowledgement")
    }
}
