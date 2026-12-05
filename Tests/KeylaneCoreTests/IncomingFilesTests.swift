import XCTest
@testable import KeylaneCore

final class IncomingFilesTests: XCTestCase {
    func testBaselineSettlingAndNoRepeatedDelivery() {
        let now = Date(timeIntervalSince1970: 100)
        let old = IncomingFile(url: URL(fileURLWithPath: "/tmp/old.zip"), modified: now, size: 1)
        let new = IncomingFile(url: URL(fileURLWithPath: "/tmp/new.zip"), modified: now, size: 2)
        var tracker = IncomingFileTracker()
        XCTAssertTrue(tracker.update([old], now: now).isEmpty)
        XCTAssertTrue(tracker.update([old, new], now: now).isEmpty)
        XCTAssertEqual(tracker.update([old, new], now: now.addingTimeInterval(3)), [new])
        XCTAssertTrue(tracker.update([old, new], now: now.addingTimeInterval(6)).isEmpty)
        tracker.reset()
        XCTAssertTrue(tracker.update([old, new], now: now).isEmpty)
    }
    func testWritesRestartSettlingAndRemovedPendingDoesNotDeliver() {
        let now = Date(timeIntervalSince1970: 100)
        var tracker = IncomingFileTracker()
        _ = tracker.update([], now: now)
        var file = IncomingFile(url: URL(fileURLWithPath: "/tmp/new.zip"), modified: now, size: 2)
        XCTAssertTrue(tracker.update([file], now: now).isEmpty)
        file = .init(url: file.url, modified: now.addingTimeInterval(2), size: 3)
        XCTAssertTrue(tracker.update([file], now: now.addingTimeInterval(3)).isEmpty)
        XCTAssertTrue(tracker.update([], now: now.addingTimeInterval(6)).isEmpty)
        XCTAssertFalse(tracker.needsRescan)
    }
    func testMixedSettleTimesUseTheEarliestSafeRescanAndWaitForChangedWrites() {
        let now = Date(timeIntervalSince1970: 100)
        let image = IncomingFile(url: URL(fileURLWithPath: "/tmp/capture.png"), modified: now, size: 2)
        let movie = IncomingFile(url: URL(fileURLWithPath: "/tmp/recording.mov"), modified: now, size: 16)
        let settle: (IncomingFile) -> TimeInterval = { $0.url.pathExtension == "png" ? 0.35 : 2 }
        var tracker = IncomingFileTracker()
        XCTAssertTrue(tracker.update([], now: now, settleFor: settle).isEmpty)
        XCTAssertTrue(tracker.update([image, movie], now: now, settleFor: settle).isEmpty)
        XCTAssertEqual(tracker.nextRescanDelay(now: now, settleFor: settle), 0.35)
        let rewriteTime = now.addingTimeInterval(0.20)
        let rewritten = IncomingFile(url: image.url, modified: rewriteTime, size: 4)
        XCTAssertTrue(tracker.update([rewritten, movie], now: rewriteTime, settleFor: settle).isEmpty)
        XCTAssertTrue(tracker.update([rewritten, movie], now: now.addingTimeInterval(0.36), settleFor: settle).isEmpty)
        XCTAssertEqual(tracker.update([rewritten, movie], now: now.addingTimeInterval(0.56), settleFor: settle), [rewritten])
        XCTAssertEqual(tracker.update([rewritten, movie], now: now.addingTimeInterval(2.01), settleFor: settle), [movie])
        XCTAssertNil(tracker.nextRescanDelay(now: now.addingTimeInterval(3), settleFor: settle))
    }

    func testPendingOnlyProbeDoesNotDiscardTheBaselineOrDiscoverUnrelatedFiles() {
        let now = Date(timeIntervalSince1970: 100)
        let old = IncomingFile(url: URL(fileURLWithPath: "/tmp/old.png"), modified: now, size: 1)
        let first = IncomingFile(url: URL(fileURLWithPath: "/tmp/first.png"), modified: now, size: 2)
        let removed = IncomingFile(url: URL(fileURLWithPath: "/tmp/removed.png"), modified: now, size: 3)
        let new = IncomingFile(url: URL(fileURLWithPath: "/tmp/new.png"), modified: now, size: 4)
        let settle: (IncomingFile) -> TimeInterval = { _ in 0.35 }
        var tracker = IncomingFileTracker()
        _ = tracker.update([old], now: now, settleFor: settle)
        _ = tracker.update([old, first, removed], now: now, settleFor: settle)
        XCTAssertEqual(tracker.pendingFiles, [first, removed])
        let modifiedTime = now.addingTimeInterval(0.30)
        let rewritten = IncomingFile(url: first.url, modified: modifiedTime, size: 5)
        XCTAssertTrue(tracker.recheckPending([rewritten, new], now: modifiedTime, settleFor: settle).isEmpty)
        XCTAssertEqual(tracker.pendingFiles, [rewritten])
        XCTAssertEqual(tracker.recheckPending([rewritten], now: now.addingTimeInterval(0.66), settleFor: settle), [rewritten])
        XCTAssertTrue(tracker.update([old, rewritten, new], now: now.addingTimeInterval(1), settleFor: settle).isEmpty)
        XCTAssertEqual(tracker.pendingFiles, [new])
    }

    func testPathUpdatePreservesOtherPendingCapturesWithoutEmittingThemUnchecked() {
        let now = Date(timeIntervalSince1970: 100)
        func file(_ name: String) -> IncomingFile {
            .init(url: URL(fileURLWithPath: "/tmp/").appendingPathComponent(name), modified: now, size: 1)
        }
        let a = file("a.png"), b = file("b.png"), old = file("old.png")
        let settle: (IncomingFile) -> TimeInterval = { _ in 0.35 }
        var tracker = IncomingFileTracker()
        XCTAssertTrue(tracker.observeChanges([a], paths: [a.id], now: now, settleFor: settle).isEmpty)
        _ = tracker.update([old], now: now, settleFor: settle)
        _ = tracker.observeChanges([a], paths: [a.id], now: now, settleFor: settle)
        let later = now.addingTimeInterval(0.5)
        XCTAssertTrue(tracker.observeChanges([b], paths: [b.id], now: later, settleFor: settle).isEmpty)
        XCTAssertEqual(Set(tracker.pendingFiles.map(\.id)), [a.id, b.id])
        XCTAssertEqual(tracker.observeChanges([a, old], paths: [a.id, old.id], now: later, settleFor: settle), [a])
        XCTAssertTrue(tracker.observeChanges([], paths: [a.id], now: later, settleFor: settle).isEmpty)
        XCTAssertTrue(tracker.observeChanges([a], paths: [a.id], now: later, settleFor: settle).isEmpty)
        XCTAssertEqual(Set(tracker.pendingFiles.map(\.id)), [a.id, b.id])
    }

    func testRevealingHistoricalPathsDoesNotEmitOrResetUnrelatedPendingFiles() {
        let now = Date(timeIntervalSince1970: 100)
        let revealed = IncomingFile(url: URL(fileURLWithPath: "/tmp/revealed.png"), modified: now, size: 1)
        let pending = IncomingFile(url: URL(fileURLWithPath: "/tmp/pending.png"), modified: now, size: 2)
        let settle: (IncomingFile) -> TimeInterval = { _ in 0.35 }
        var tracker = IncomingFileTracker()
        _ = tracker.update([], now: now, settleFor: settle)
        _ = tracker.observeChanges([pending], paths: [pending.id], now: now, settleFor: settle)
        tracker.establishHistoricalPaths([revealed.id])
        XCTAssertTrue(tracker.observeChanges([revealed], paths: [revealed.id],
                                             now: now.addingTimeInterval(1), settleFor: settle).isEmpty)
        XCTAssertEqual(tracker.pendingFiles, [pending])
        XCTAssertEqual(tracker.recheckPending([pending], now: now.addingTimeInterval(1), settleFor: settle), [pending])
    }

    func testCatalogExcludesTemporaryAndSymbolicLinks() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data([1]).write(to: folder.appendingPathComponent("done.zip"))
        try Data([1]).write(to: folder.appendingPathComponent("pending.crdownload"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: folder.appendingPathComponent("done.zip"))
        XCTAssertEqual(try IncomingFiles.scan(folder).map { $0.url.lastPathComponent }, ["done.zip"])
    }
}
