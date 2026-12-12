import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSReviewedFileSelectionTests: XCTestCase {
    func testPickerCancelInvalidSelectionAndClearAreDistinct() throws {
        typealias Options = MacOSReviewedViewSession.FormSnapshot.Field.FilePicker
        let files = Options(files: true, directories: false, multiple: true)
        let folder = Options(files: false, directories: true, multiple: false)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let a = root.appendingPathComponent("first.txt"), b = root.appendingPathComponent("second.txt")
        try Data().write(to: a)
        try Data().write(to: b)
        let link = root.appendingPathComponent("shortcut")
        try fm.createSymbolicLink(at: link, withDestinationURL: a)
        var state = MacOSReviewedFileSelection()
        let refs = try XCTUnwrap(state.applyPickerResult([a,b], field: "files", options: files))
        XCTAssertEqual(refs.map(\.displayName), ["first.txt", "second.txt"])
        let tokens = refs.map(\.token)
        XCTAssertTrue(tokens.allSatisfy(MacOSReviewedFileSelection.isToken))
        XCTAssertNil(state.applyPickerResult(nil, field: "files", options: files))
        for bad in [[a,root], [a,a], [link], [root.appendingPathComponent("missing")]] {
            XCTAssertNil(state.applyPickerResult(bad, field: "files", options: files))
        }
        XCTAssertEqual(state.resolve(field: "files", tokens: tokens), [a,b])
        XCTAssertNil(state.applyPickerResult([a], field: "dir", options: folder))
        XCTAssertNil(state.applyPickerResult([root,root.deletingLastPathComponent()], field: "dir", options: folder))
        let dir = try XCTUnwrap(state.applyPickerResult([root], field: "dir", options: folder)?.first)
        XCTAssertEqual(state.applyPickerResult([], field: "files", options: files), [])
        XCTAssertNil(state.resolve(token: tokens[0]))
        XCTAssertEqual(state.resolve(token: dir.token), root)
        state.retire()
        XCTAssertNil(state.applyPickerResult([a], field: "files", options: files))
    }

    func testDirectoryAliasRequiresExactCurrentDirectory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("fixture")
        try Data([1]).write(to: file)
        let folder = root.appendingPathComponent("folder")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: folder)
        var selection = MacOSReviewedFileSelection()
        let picks = try XCTUnwrap(selection.replace(field: "projects", picks: [folder, file, link]))
        let name = "/synthetic/project"
        XCTAssertEqual(selection.directoryAlias(name, token: picks[0].token)?.name, name)
        for invalid in ["", "/", "//project", "/a/../b", "/a//b", "/a/.", "/support/a",
                        "/selection/b", "/Assets/x", "/x\u{0}y", "/a/", "relative"] {
            XCTAssertNil(selection.directoryAlias(invalid, token: picks[0].token))
        }
        for token in [picks[1].token, picks[2].token, folder.path] {
            XCTAssertNil(selection.directoryAlias(name, token: token))
        }
        try fm.moveItem(at: folder, to: root.appendingPathComponent("old"))
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        XCTAssertNil(selection.directoryAlias(name, token: picks[0].token))
        let next = try XCTUnwrap(selection.replace(field: "projects", picks: [folder])?.first)
        XCTAssertNotNil(selection.directoryAlias(name, token: next.token))
        selection.retire()
        XCTAssertNil(selection.directoryAlias(name, token: next.token))
    }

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
