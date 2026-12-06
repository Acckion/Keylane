import Foundation
import XCTest
@testable import KeylaneCore

final class BrowserBookmarkTests: XCTestCase {
    func testThreeBrowsersSearchNestedFoldersURLsAndProfiles() throws {
        let root = try temporaryLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let safari = ["Children": [
            ["WebBookmarkType": "WebBookmarkTypeList", "Title": "阅读", "Children": [
                ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://example.org/swift",
                 "URIDictionary": ["title": "Café Swift"]],
                ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "javascript:alert(1)"]
            ] as [[String: Any]]]
        ]]
        try write(PropertyListSerialization.data(fromPropertyList: safari, format: .binary, options: 0),
                  to: "Safari/Bookmarks.plist", in: root)
        let defaultChrome = """
        {"roots":{"bookmark_bar":{"type":"folder","name":"Work","children":[
            {"type":"url","name":"Swift Documentation","url":"https://docs.example.net/swift"},
            {"type":"url","name":"Local file","url":"file:///tmp/private"},
            {"type":"url","name":"Embedded credentials","url":"https://user:pass@example.com"}
        ]}}}
        """
        try write(Data(defaultChrome.utf8), to: "Application Support/Google/Chrome/Default/Bookmarks", in: root)
        try write(Data(defaultChrome.utf8), to: "Application Support/Google/Chrome/Default/AccountBookmarks", in: root)
        try write(Data(defaultChrome.utf8), to: "Application Support/Google/Chrome/Profile 2/Bookmarks", in: root)
        let edge = """
        {"roots":{"other":{"type":"folder","name":"Travel","children":[
            {"type":"url","name":"Swift","url":"https://edge.example.net/places"},
            {"type":"url","name":"","url":"https://nameless.example.net"}
        ]}}}
        """
        try write(Data(edge.utf8), to: "Application Support/Microsoft Edge/Default/Bookmarks", in: root)

        let catalog = BrowserBookmarkCatalog.load(library: root)
        XCTAssertTrue(catalog.issues.isEmpty)
        XCTAssertEqual(catalog.search("").count, 5)
        XCTAssertEqual(Set(catalog.search("").map(\.id)).count, 5)
        XCTAssertEqual(catalog.search("阅读 CAFE").map(\.title), ["Café Swift"])
        XCTAssertEqual(catalog.search("work docs.example", browser: .chrome).map(\.profile), ["Default", "Profile 2"])
        XCTAssertEqual(catalog.search("swift", limit: 1).map(\.browser), [.edge])
        XCTAssertEqual(catalog.search("travel", browser: .edge).map(\.title), ["Swift", "nameless.example.net"])
        XCTAssertTrue(catalog.search("Swift", browser: .safari).allSatisfy { $0.browser == .safari })
        XCTAssertTrue(catalog.search("chrome", browser: .edge).isEmpty)
        XCTAssertTrue(catalog.search("Embedded credentials").isEmpty)
    }

    func testUnreadableSourceDoesNotHideOtherBrowsersAndMissingFilesAreNormal() throws {
        let root = try temporaryLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertTrue(BrowserBookmarkCatalog.load(library: root).issues.isEmpty)
        try write(Data("broken plist".utf8), to: "Safari/Bookmarks.plist", in: root)
        let edge = #"{"roots":{"other":{"type":"folder","children":[{"type":"url","name":"Keeps working","url":"https://example.com"}]}}}"#
        try write(Data(edge.utf8), to: "Application Support/Microsoft Edge/Default/Bookmarks", in: root)
        try write(Data([0, 1, 2]), to: "Application Support/Google/Chrome/Default/EncryptedBookmarks2", in: root)
        let catalog = BrowserBookmarkCatalog.load(library: root)
        XCTAssertEqual(catalog.issues, [.safari: .unreadable, .chrome: .encrypted])
        XCTAssertEqual(catalog.search("").map(\.title), ["Keeps working"])
    }

    private func temporaryLibrary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ data: Data, to relativePath: String, in root: URL) throws {
        let url = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }
}
