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
}
