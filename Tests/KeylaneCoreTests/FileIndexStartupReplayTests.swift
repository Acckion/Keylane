import CoreServices
import Foundation
import XCTest
@testable import KeylaneCore

final class FileIndexStartupReplayTests: XCTestCase {
    private let barrier = FileIndexVolumeReplay.Event(path: "", flags: UInt32(kFSEventStreamEventFlagHistoryDone), id: 0)

    private func withVolume(_ run: (FileIndexVolumeHistory) throws -> Void) throws {
        try run(.init(identity: .init(path: "/fixtures/root", relativePath: "fixtures/root",
                                      historyUUID: UUID(), inode: 1), device: 1, mount: "/"))
    }

    func testStartupFiltersAndCompactsWithoutLosingExactAnchorOrStructuralFlags() throws {
        try withVolume { volume in
            let root = volume.identity.path
            let relative = volume.identity.relativePath
            let original = relative + "/test.txt"
            let point = FileIndexVolumeHistory.Checkpoint(identity: volume.identity, configuration: "config", eventID: 20,
                anchors: [.init(eventID: 20, path: root + "/test.txt")])
            let renamed = UInt32(kFSEventStreamEventFlagItemRenamed)
            let modified = UInt32(kFSEventStreamEventFlagItemModified)
            var replay = FileIndexVolumeReplay(volume: volume, since: 10, configuration: "config", limit: 3,
                startup: .init(skippedLibrary: root + "/Library", checkpoint: point))
            for i in 0..<22_000 {
                let id = UInt64(100 + i)
                XCTAssertEqual(replay.receive([.init(path: relative + "/Library/item-\(i)", flags: modified, id: id),
                                               .init(path: original, flags: modified, id: id)]), .waiting)
            }
            // A non-witness before the verified frontier is not an action.
            XCTAssertEqual(replay.receive([.init(path: relative + "/covered.txt", flags: modified, id: 16),
                                           .init(path: original, flags: modified, id: 19),
                                           .init(path: relative + "/not-a-witness.txt", flags: modified, id: 20),
                                           .init(path: original, flags: modified, id: 20),
                                           .init(path: original, flags: renamed, id: 21)]), .waiting)
            guard case .apply(let events, let ticket) = replay.receive([barrier]) else { return XCTFail("Missing barrier") }
            XCTAssertEqual(Set(events.map(\.id)), [20, 21, 22099])
            XCTAssertEqual(events.first(where: { $0.id == 21 })?.flags, renamed)
            XCTAssertEqual(ticket.eventID, 22099)
        }
    }

    func testStartupBudgetsAndLossStillReconcile() throws {
        try withVolume { volume in
            let root = volume.identity.path
            let relative = volume.identity.relativePath
            let library = relative + "/Library"
            var loss = FileIndexVolumeReplay(volume: volume, since: 10, configuration: "config",
                startup: .init(skippedLibrary: root + "/Library"))
            XCTAssertEqual(loss.receive([.init(path: library, flags: UInt32(kFSEventStreamEventFlagMustScanSubDirs), id: 11),
                                         barrier]), .reconcile)
            XCTAssertEqual(loss.failure, .recursiveExcludedPath)
            var overflow = FileIndexVolumeReplay(volume: volume, since: 10, configuration: "config", limit: 1,
                startup: .init(skippedLibrary: root + "/Library"))
            XCTAssertEqual(overflow.receive([.init(path: relative + "/first", flags: 0, id: 11),
                                             .init(path: relative + "/second", flags: 0, id: 12)]), .reconcile)
            XCTAssertEqual(overflow.failure, .bufferedBudget)
            var rawOverflow = FileIndexVolumeReplay(volume: volume, since: 10, configuration: "config",
                startup: .init(skippedLibrary: root + "/Library", rawLimit: 1))
            XCTAssertEqual(rawOverflow.receive([.init(path: library + "/first", flags: 0, id: 11),
                                                .init(path: library + "/second", flags: 0, id: 12)]), .reconcile)
            XCTAssertEqual(rawOverflow.failure, .rawBudget)
            var invalid = FileIndexVolumeReplay(volume: volume, since: 10, configuration: "config",
                startup: .init(skippedLibrary: root + "/Library"))
            XCTAssertEqual(invalid.receive([.init(path: library + "/../invalid", flags: 0, id: 11)]), .reconcile)
            XCTAssertEqual(invalid.failure, .invalidEvent)
        }
    }

    func testCallbackBudgetIsNotReportedAsSystemLoss() throws {
        try withVolume { volume in
            let library = volume.identity.path + "/Library"
            let relativeLibrary = volume.identity.relativePath + "/Library"
            var replay = FileIndexVolumeReplay(volume: volume, since: 10, configuration: "config",
                                              startup: .init(skippedLibrary: library))
            var materialized = false
            let atLimit = FileIndexVolumeReplay.Event.nativeBatch(count: 4_096) {
                materialized = true
                return [barrier]
            }
            XCTAssertTrue(materialized)
            XCTAssertEqual(atLimit, [barrier])
            let aboveLimit = FileIndexVolumeReplay.Event.nativeBatch(count: 4_097) {
                XCTFail("Oversized native batch must not materialize paths")
                return []
            }
            XCTAssertEqual(replay.receive(aboveLimit), .reconcile)
            XCTAssertEqual(replay.failure, .callbackBudget)
            XCTAssertEqual(replay.oversizedCallbackCount, 4_097)
            XCTAssertEqual(replay.receive([barrier]), .reconcile)
            XCTAssertEqual(replay.failure, .callbackBudget)

            for (flag, expected) in [
                (kFSEventStreamEventFlagUserDropped, FileIndexVolumeReplay.ReplayFailure.userDropped),
                (kFSEventStreamEventFlagKernelDropped, .kernelDropped),
                (kFSEventStreamEventFlagEventIdsWrapped, .eventIDsWrapped)
            ] {
                var system = FileIndexVolumeReplay(volume: volume, since: 10, configuration: "config",
                                                   startup: .init(skippedLibrary: library))
                let flags = UInt32(flag | kFSEventStreamEventFlagMustScanSubDirs)
                XCTAssertEqual(system.receive([.init(path: relativeLibrary, flags: flags, id: 11), barrier]), .reconcile)
                XCTAssertEqual(system.failure, expected)
                XCTAssertEqual(system.oversizedCallbackCount, 0)
            }
        }
    }

    func testHeavyHistoryStagesExactPagesAndRejectsLossAfterStaging() throws {
        try withVolume { volume in
            let root = volume.identity.path
            let relative = volume.identity.relativePath
            let anchor = FileIndexVolumeReplay.Event(path: relative + "/anchor", flags: 0, id: 11)
            let point = FileIndexVolumeHistory.Checkpoint(identity: volume.identity, configuration: "config", eventID: 11,
                                                            anchors: [.init(eventID: 11, path: root + "/anchor")])
            let changes: [FileIndexVolumeReplay.Event] = (0..<10_000).map { i in
                .init(path: relative + "/changed-\(i)", flags: UInt32(kFSEventStreamEventFlagItemRenamed), id: UInt64(i + 12))
            }
            let outside: [FileIndexVolumeReplay.Event] = (0..<11_664).map { i in
                .init(path: relative + "/Library/noise-\(i)", flags: 0, id: UInt64(i + 12))
            }
            let startup = FileIndexVolumeReplay.StartupPolicy(skippedLibrary: root + "/Library", checkpoint: point)
            for lost in [false, true] {
                var replay = FileIndexVolumeReplay(volume: volume, since: 10, configuration: "config", limit: 8_192, startup: startup)
                var staged: [FileIndexVolumeReplay.Event] = []
                func stage(_ page: [FileIndexVolumeReplay.Event]) -> Bool {
                    XCTAssertEqual(page.count, 8_192)
                    staged += page
                    return true
                }
                XCTAssertEqual(replay.receive([anchor], stage: stage), .waiting)
                let traffic = outside + changes
                for start in stride(from: 0, to: traffic.count, by: 1_024) {
                    let end = min(traffic.count, start + 1_024)
                    XCTAssertEqual(replay.receive(Array(traffic[start..<end]), stage: stage), .waiting)
                }
                XCTAssertEqual(replay.rawCount, 21_665)
                XCTAssertEqual(staged.first?.path, root + "/anchor")
                if lost {
                    XCTAssertEqual(replay.receive([.init(path: "", flags: UInt32(kFSEventStreamEventFlagKernelDropped), id: 0),
                                                   barrier], stage: stage), .reconcile)
                    XCTAssertEqual(replay.failure, .kernelDropped)
                    XCTAssertEqual(replay.takeReady(), .reconcile)
                } else {
                    guard case .apply(let tail, let ticket) = replay.receive([barrier], stage: stage) else {
                        return XCTFail("Healthy large history did not cross the barrier")
                    }
                    XCTAssertEqual(staged.count + tail.count, 10_001)
                    XCTAssertEqual((staged + tail).map(\.id), [anchor.id] + changes.map(\.id))
                    XCTAssertEqual(ticket.eventID, changes.last?.id)
                }
            }
            var rejected = FileIndexVolumeReplay(volume: volume, since: 10, configuration: "config", limit: 1, startup: startup)
            XCTAssertEqual(rejected.receive([anchor, changes[0]], stage: { _ in false }), .reconcile)
            XCTAssertEqual(rejected.failure, .planBudget)
        }
    }

    func testStartingAtLibraryItselfDoesNotFilterItsAuthorizedChildren() throws {
        try withVolume { volume in
            let root = volume.identity.path
            var replay = FileIndexVolumeReplay(volume: volume, since: 10, configuration: "config",
                startup: .init(skippedLibrary: root))
            guard case .apply(let events, let ticket) = replay.receive([
                .init(path: volume.identity.relativePath + "/file.txt", flags: 0, id: 11), barrier
            ]) else { return XCTFail("Authorized Library scope lost its child") }
            XCTAssertEqual(events.map(\.path), [root + "/file.txt"])
            XCTAssertEqual(ticket.eventID, 11)
        }
    }
    func testSparseSeedKeepsARealPositionAndWidensForDistinctWitnessPaths() {
        var seed = FileIndexStartupAnchors()
        func event(_ n: Int, _ id: UInt64) -> FileIndexVolumeReplay.Event {
            .init(path: "/fixtures/root/file-\(n)", flags: 0, id: id)
        }
        seed.merge([event(0, 500), event(0, 480), event(1, 1), event(2, UInt64.max),
                    .init(path: "/fixtures/root/server-marker", flags: UInt32(kFSEventStreamEventFlagHistoryDone), id: 700)])
        XCTAssertTrue(seed.needsMore)
        XCTAssertEqual(seed.anchors.map(\.eventID), [500])
        seed.merge([]) // A completed empty wider probe cannot erase a seed.
        XCTAssertEqual(seed.anchors.map(\.eventID), [500])
        seed.merge([event(0, 499), event(1, 480), event(2, 470), event(3, 460)])
        XCTAssertFalse(seed.needsMore)
        XCTAssertEqual(seed.anchors.map(\.eventID), [500, 480, 470, 460])
        seed.merge((4..<20).map { event($0, UInt64(600 + $0)) })
        XCTAssertEqual(seed.anchors.count, FileIndexStartupAnchors.maximum)
        XCTAssertEqual(seed.anchors.first?.eventID, 619)
    }

}
