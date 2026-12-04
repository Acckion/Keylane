import XCTest
@testable import KeylaneCore

final class DropShelfFileTransferTests: XCTestCase {
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var source: URL { root.appendingPathComponent("source", isDirectory: true) }
        var destination: URL { root.appendingPathComponent("destination", isDirectory: true) }
        func create() throws {
            for url in [source, destination] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        }
        func clean() { try? FileManager.default.removeItem(at: root) }
        func item(_ name: String, contents: String) throws -> DropShelfFileTransfer.Item {
            let url = source.appendingPathComponent(name)
            try Data(contents.utf8).write(to: url)
            return .init(id: UUID(), source: url, name: name)
        }
    }

    func testCopyBatchPreservesSourcesAndExistingDestinationWhenOneFileCollides() throws {
        let fixture = Fixture(); try fixture.create()
        defer { fixture.clean() }
        let first = try fixture.item("first.txt", contents: "source first")
        let second = try fixture.item("second.txt", contents: "source second")
        let occupied = fixture.destination.appendingPathComponent(first.name)
        try Data("destination first".utf8).write(to: occupied)
        let results = DropShelfFileTransfer.copy([first, second], to: fixture.destination)
        XCTAssertThrowsError(try results[0].result.get()) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteFileExists) }
        XCTAssertEqual(try String(contentsOf: occupied, encoding: .utf8), "destination first")
        XCTAssertEqual(try String(contentsOf: results[1].result.get(), encoding: .utf8), "source second")
        XCTAssertEqual(try String(contentsOf: first.source, encoding: .utf8), "source first")
        XCTAssertEqual(try String(contentsOf: second.source, encoding: .utf8), "source second")
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: fixture.destination.path)), Set([first.name, second.name]))
    }

    func testCopyStagesMissingSourceAndCopiesDirectoryIncludingHiddenContent() throws {
        let fixture = Fixture(); try fixture.create()
        defer { fixture.clean() }
        let directory = fixture.source.appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data("item".utf8).write(to: directory.appendingPathComponent(".hidden"))
        let items: [DropShelfFileTransfer.Item] = [
            .init(id: UUID(), source: fixture.source.appendingPathComponent("missing"), name: "missing"),
            .init(id: UUID(), source: directory, name: "Folder")
        ]
        let results = DropShelfFileTransfer.copy(items, to: fixture.destination)
        XCTAssertThrowsError(try results[0].result.get())
        XCTAssertEqual(try String(contentsOf: results[1].result.get().appendingPathComponent(".hidden"), encoding: .utf8), "item")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path), ["Folder"])
        XCTAssertThrowsError(try DropShelfFileTransfer.copy([items[1]], to: directory)[0].result.get())
    }

    func testMoveNoOverwriteAndReferenceCanFollowSuccessfulMove() throws {
        let fixture = Fixture(); try fixture.create()
        defer { fixture.clean() }
        let first = try fixture.item("first.txt", contents: "source first")
        let second = try fixture.item("second.txt", contents: "source second")
        let store = try DropShelfStore(directory: fixture.root.appendingPathComponent("storage"))
        let shelf = try store.create()
        try store.addFile(second.source, to: shelf)
        let saved = try XCTUnwrap(store.shelf(shelf)?.items.first)
        let occupied = fixture.destination.appendingPathComponent(first.name)
        try Data("destination first".utf8).write(to: occupied)
        let results = DropShelfFileTransfer.move([first, second], to: fixture.destination)
        XCTAssertThrowsError(try results[0].result.get()) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteFileExists) }
        let moved = try results[1].result.get()
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.source.path))
        XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "source second")
        XCTAssertEqual(try String(contentsOf: occupied, encoding: .utf8), "destination first")
        XCTAssertEqual(try String(contentsOf: first.source, encoding: .utf8), "source first")
        try store.refreshReference(saved, in: shelf, resolved: moved)
        let reopened = try DropShelfStore(directory: store.directory)
        XCTAssertEqual(reopened.shelf(shelf)?.items.first?.url?.path, moved.path)
    }

    func testMoveRejectsOverlappingSourcesAndEscapingNamesWithoutMovingEither() throws {
        let fixture = Fixture(); try fixture.create()
        defer { fixture.clean() }
        let nested = try fixture.item("nested", contents: "keep me")
        let outer = DropShelfFileTransfer.Item(id: UUID(), source: fixture.source, name: "source")
        let overlapping = DropShelfFileTransfer.move([outer, nested], to: fixture.destination)
        for outcome in overlapping { XCTAssertThrowsError(try outcome.result.get()) }
        let unsafe = DropShelfFileTransfer.Item(id: UUID(), source: nested.source, name: "../outside")
        XCTAssertThrowsError(try DropShelfFileTransfer.move([unsafe], to: fixture.destination)[0].result.get())
        XCTAssertTrue(FileManager.default.fileExists(atPath: nested.source.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
    }
}
