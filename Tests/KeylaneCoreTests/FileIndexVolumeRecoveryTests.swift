import Foundation
import XCTest
@testable import KeylaneCore

final class FileIndexVolumeRecoveryTests: XCTestCase {
    private func record(_ root: String, event: UInt64 = 10, retries: Set<String> = []) -> FileSearchIndex.VolumeRecoveryRecord {
        .init(point: .init(identity: .init(path: root, relativePath: String(root.dropFirst()), historyUUID: UUID(), inode: 3),
                           configuration: "fixture", eventID: event), retryPaths: retries)
    }

    func testRestartAndIncompleteRootDoNotDiscardOtherRoot() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("index.sqlite")
        let a = record("/fixture/a"), b = record("/fixture/b", retries: ["/fixture/b/unavailable"])
        do {
            let db = try FileSearchIndex(url: url)
            for point in [a, b] {
                let token = try XCTUnwrap(db.beginVolumeRecovery(root: point.point.identity.path))
                XCTAssertTrue(try db.completeVolumeRecovery(token, record: point, whileCurrent: { true }))
            }
            let token = try XCTUnwrap(db.beginVolumeRecovery(root: "/fixture/a", requiring: a))
            XCTAssertNil(try db.volumeRecovery(root: "/fixture/a"))
            XCTAssertEqual(try db.volumeRecovery(root: "/fixture/b"), b)
            XCTAssertFalse(try db.completeVolumeRecovery(token, record: a, whileCurrent: { false }))
        }
        let restarted = try FileSearchIndex(url: url)
        XCTAssertNil(try restarted.volumeRecovery(root: "/fixture/a"))
        XCTAssertEqual(try restarted.volumeRecovery(root: "/fixture/b"), b)
        XCTAssertNil(try restarted.beginVolumeRecovery(root: "/fixture/a", requiring: a))
        try restarted.removeScope("/fixture/b")
        XCTAssertNil(try restarted.volumeRecovery(root: "/fixture/b"))
    }

    func testOrdinaryWriterInvalidatesOnlyChangedRoot() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("index.sqlite")
        let db = try FileSearchIndex(url: url), ordinary = try FileSearchIndex(url: url)
        let a = record("/fixture/a"), b = record("/fixture/b")
        for point in [a, b] {
            let token = try XCTUnwrap(db.beginVolumeRecovery(root: point.point.identity.path))
            XCTAssertTrue(try db.completeVolumeRecovery(token, record: point, whileCurrent: { true }))
        }
        try ordinary.put(.init(path: "/fixture/a/new", name: "new", volume: "/", modified: 1,
                               directory: false, symlink: false), root: "/fixture/a", epoch: "test")
        XCTAssertNil(try db.volumeRecovery(root: "/fixture/a"))
        XCTAssertEqual(try db.volumeRecovery(root: "/fixture/b"), b)
    }

    func testWrongPointAndOtherWriterCannotPublish() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("index.sqlite")
        let db = try FileSearchIndex(url: url), other = try FileSearchIndex(url: url)
        let a = record("/fixture/a"), b = record("/fixture/b")
        var token = try XCTUnwrap(db.beginVolumeRecovery(root: "/fixture/a"))
        XCTAssertFalse(try db.completeVolumeRecovery(token, record: b, whileCurrent: { true }))
        token = try XCTUnwrap(db.beginVolumeRecovery(root: "/fixture/a"))
        let otherToken = try XCTUnwrap(other.beginVolumeRecovery(root: "/fixture/b"))
        XCTAssertTrue(try other.completeVolumeRecovery(otherToken, record: b, whileCurrent: { true }))
        XCTAssertFalse(try db.completeVolumeRecovery(token, record: a, whileCurrent: { true }))
        XCTAssertNil(try db.volumeRecovery(root: "/fixture/a"))
        XCTAssertEqual(try db.volumeRecovery(root: "/fixture/b"), b)
    }

    func testShallowReplayReusesIdenticalHistoricalPointWithoutAppendingWAL() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("index.sqlite")
        let wal = URL(fileURLWithPath: url.path + "-wal")
        let db = try FileSearchIndex(url: url)
        let root = "/fixture/a"
        let a = record(root, retries: [root + "/first", root + "/second"])
        let baseline = try XCTUnwrap(db.beginVolumeRecovery(root: root))
        XCTAssertTrue(try db.completeVolumeRecovery(baseline, record: a, whileCurrent: { true }))
        let before = try XCTUnwrap(wal.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let replay = try XCTUnwrap(db.beginVolumeRecovery(root: root, requiring: a, retainingPriorDuringShallowReplay: true))
        XCTAssertEqual(try db.volumeRecovery(root: root), a)
        XCTAssertTrue(try db.completeVolumeRecovery(replay, record: a, whileCurrent: { true }))
        XCTAssertEqual(try wal.resourceValues(forKeys: [.fileSizeKey]).fileSize, before)

        let differentRepairs = FileSearchIndex.VolumeRecoveryRecord(point: a.point, retryPaths: [root + "/new"])
        let repair = try XCTUnwrap(db.beginVolumeRecovery(root: root, requiring: a, retainingPriorDuringShallowReplay: true))
        XCTAssertTrue(try db.completeVolumeRecovery(repair, record: differentRepairs, whileCurrent: { true }))
        let restarted = try FileSearchIndex(url: url)
        XCTAssertEqual(try restarted.volumeRecovery(root: root), differentRepairs)
    }

    func testShallowReplayNeverPublishesPartialMutationOrSupersedesOtherWriter() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("index.sqlite")
        let db = try FileSearchIndex(url: url), other = try FileSearchIndex(url: url)
        let root = "/fixture/a", a = record(root)
        let row = FileIndexRecord(path: root + "/item", name: "item", volume: "/", modified: 1,
                                  directory: false, symlink: false)
        let baseline = try XCTUnwrap(db.beginVolumeRecovery(root: root))
        XCTAssertTrue(try db.completeVolumeRecovery(baseline, record: a, whileCurrent: { true }))
        let scan = try XCTUnwrap(db.beginVolumeRecovery(root: root, requiring: a, retainingPriorDuringShallowReplay: true))
        XCTAssertEqual(try other.volumeRecovery(root: root), a)
        XCTAssertThrowsError(try db.transaction {
            try db.put(row, root: root, epoch: "n:interrupted")
            XCTAssertNil(try db.volumeRecovery(root: root))
            throw CancellationError()
        })
        XCTAssertEqual(try other.volumeRecovery(root: root), a)
        try db.put(row, root: root, epoch: "n:partial")
        XCTAssertNil(try other.volumeRecovery(root: root))
        XCTAssertFalse(try db.completeVolumeRecovery(scan, record: a, whileCurrent: { false }))
        XCTAssertNil(try other.volumeRecovery(root: root))

        let finished = try XCTUnwrap(db.beginVolumeRecovery(root: root))
        XCTAssertTrue(try db.completeVolumeRecovery(finished, record: a, whileCurrent: { true }))
        let superseded = try XCTUnwrap(db.beginVolumeRecovery(root: root, requiring: a, retainingPriorDuringShallowReplay: true))
        let replacement = record(root, event: 11)
        let otherScan = try XCTUnwrap(other.beginVolumeRecovery(root: root))
        XCTAssertTrue(try other.completeVolumeRecovery(otherScan, record: replacement, whileCurrent: { true }))
        XCTAssertFalse(try db.completeVolumeRecovery(superseded, record: a, whileCurrent: { true }))
        XCTAssertEqual(try db.volumeRecovery(root: root), replacement)
    }

}
