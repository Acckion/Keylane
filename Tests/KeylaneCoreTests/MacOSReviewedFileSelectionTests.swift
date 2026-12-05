import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSReviewedFileSelectionTests: XCTestCase {
    func testReplacementAndRetirementInvalidateReferences() throws {
        var selection = MacOSReviewedFileSelection()
        let file = URL(fileURLWithPath: "/tmp/fixture.txt")
        let ref = try XCTUnwrap(selection.replace(field: "files", picks: [file])?.first)
        XCTAssertEqual(ref.displayName, "fixture.txt")
        XCTAssertFalse(ref.token.contains(file.path))
        XCTAssertEqual(selection.resolve(field: "files", tokens: [ref.token]), [file])
        XCTAssertNil(selection.resolve(field: "other", tokens: [ref.token]))
        XCTAssertNil(selection.resolve(field: "files", tokens: [file.path]))
        XCTAssertNil(selection.resolve(field: "files", tokens: [ref.token, ref.token]))
        let next = try XCTUnwrap(selection.replace(field: "files", picks: [file])?.first)
        XCTAssertNil(selection.resolve(field: "files", tokens: [ref.token]))
        selection.retire()
        XCTAssertNil(selection.resolve(field: "files", tokens: [next.token]))
        XCTAssertNil(selection.replace(field: "files", picks: [file]))
    }

    func testRemovingAFieldInvalidatesOnlyItsReferences() throws {
        var selection = MacOSReviewedFileSelection()
        let first = URL(fileURLWithPath: "/tmp/a")
        let second = URL(fileURLWithPath: "/tmp/b")
        let a = try XCTUnwrap(selection.replace(field: "a", picks: [first])?.first)
        let b = try XCTUnwrap(selection.replace(field: "b", picks: [second])?.first)
        selection.retainFields(["b"])
        XCTAssertNil(selection.resolve(field: "a", tokens: [a.token]))
        XCTAssertNil(selection.resolve(field: "a", tokens: []))
        XCTAssertEqual(selection.resolve(field: "b", tokens: [b.token]), [second])
    }

    func testOperationCannotUseAReplacedFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("fixture")
        try Data([1]).write(to: file)
        var selection = MacOSReviewedFileSelection()
        let ref = try XCTUnwrap(selection.replace(field: "file", picks: [file])?.first)
        XCTAssertEqual(selection.resolve(token: ref.token), file)
        let read = try XCTUnwrap(selection.prepareRead(token: ref.token))
        XCTAssertEqual(read(), Data([1]))
        XCTAssertNil(selection.prepareRead(token: file.path))
        try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("original"))
        try Data([2]).write(to: file)
        XCTAssertNil(selection.resolve(token: ref.token))
        XCTAssertNil(read())
        XCTAssertNil(selection.resolve(token: file.path))
    }

    func testSQLiteReadUsesPickedIdentityAndRejectsJournalOrWALFormat() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("fixture.sqlite")
        var bytes = Data(repeating: 0, count: 128 * 1024)
        let header = Data("SQLite format 3\0".utf8)
        bytes.replaceSubrange(0..<header.count, with: header)
        bytes[18] = 1
        bytes[19] = 1
        try bytes.write(to: file)
        var selection = MacOSReviewedFileSelection()
        let token = try XCTUnwrap(selection.replace(field: "db", picks: [file])?.first?.token)
        let read = try XCTUnwrap(selection.prepareSQLite(token: token))
        XCTAssertEqual(read(), bytes)
        XCTAssertNil(selection.prepareSQLite(token: file.path))
        XCTAssertNil(selection.prepareRead(token: token)?())
        let journal = URL(fileURLWithPath: file.path + "-journal")
        try Data([1]).write(to: journal)
        XCTAssertNil(read())
        try FileManager.default.removeItem(at: journal)
        bytes[18] = 2
        bytes[19] = 2
        try bytes.write(to: file)
        XCTAssertNil(read())
        try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("old"))
        bytes[18] = 1
        bytes[19] = 1
        try bytes.write(to: file)
        XCTAssertNil(read())
    }

    func testInvalidSelectionKeepsThePreviousSelection() throws {
        var selection = MacOSReviewedFileSelection()
        let file = URL(fileURLWithPath: "/tmp/fixture.txt")
        let ref = try XCTUnwrap(selection.replace(field: "files", picks: [file])?.first)
        XCTAssertNil(selection.replace(field: "files", picks: [try XCTUnwrap(URL(string: "https://example.com/file"))]))
        XCTAssertNil(selection.replace(field: "files", picks: [file, file]))
        XCTAssertEqual(selection.resolve(field: "files", tokens: [ref.token]), [file])
        XCTAssertEqual(selection.replace(field: "files", picks: []), [])
        XCTAssertNil(selection.resolve(field: "files", tokens: [ref.token]))
    }
}
