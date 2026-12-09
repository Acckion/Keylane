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

    func testRefreshKeepsTheOpenAndCopyTargetThroughInsertionAndReorder() throws {
        let root = try temporaryLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = leaf("A"), b = leaf("B"), x = leaf("X")
        try writeChromium([a, b], in: root)
        var selection = BrowserBookmarkSelection()
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: true)
        let initial = try XCTUnwrap(selection.results.last)
        selection.select(initial.id)
        for rows in [[x, a, b], [b, x, a]] {
            try writeChromium(rows, in: root)
            selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: false)
            XCTAssertEqual(selection.target()?.url.absoluteString, "https://example.com/B")
            XCTAssertEqual(selection.target(expectedID: initial.id)?.url.absoluteString, "https://example.com/B")
        }
        try writeChromium([a, x], in: root)
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: false)
        XCTAssertNil(selection.target())
        XCTAssertNil(selection.target(expectedID: initial.id))
        XCTAssertEqual(selection.results.count, 2)
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: false)
        XCTAssertNil(selection.target(), "A later refresh must not choose a replacement")
        selection.move(1)
        XCTAssertEqual(selection.target()?.title, "A", "Explicit navigation can select a new target")

        var edited = a
        edited["url"] = "https://example.com/edited"
        try writeChromium([edited, x], in: root)
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: false)
        XCTAssertNil(selection.target(), "Even a matching GUID must not inherit a changed destination")

        var legacy = a
        legacy["guid"] = nil
        legacy["id"] = "7"
        try writeChromium([legacy], in: root)
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: true)
        let legacyID = try XCTUnwrap(selection.target()).id
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: false)
        XCTAssertNil(selection.target(expectedID: legacyID), "Legacy numeric IDs may be reassigned")
        XCTAssertNil(selection.target())
    }

    func testPersistentIdentityIsScopedToBrowserProfileAndStore() throws {
        let root = try temporaryLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let guid = UUID().uuidString
        let same = leaf("Same", guid: guid)
        try writeChromium([same], in: root)
        try writeChromium([same], profile: "Profile 2", in: root)
        try writeChromium([same], rootPath: "Application Support/Microsoft Edge", in: root)
        var selection = BrowserBookmarkSelection()
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: true)
        XCTAssertEqual(Set(selection.results.map(\.id)).count, 3)
        let original = try XCTUnwrap(selection.target())
        XCTAssertEqual(original.profile, "Default")
        try writeChromium([], in: root)
        // Even the same GUID and URL in a different store is not the old entry
        // unless the stores were observed together as duplicates.
        try writeChromium([same], store: "AccountBookmarks", in: root)
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: false)
        XCTAssertNil(selection.target())
    }

    func testDualStoreDedupRetainsTheSurvivingAliasButRejectsSplit() throws {
        let root = try temporaryLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let local = leaf("Same"), account = leaf("Same")
        try writeChromium([local], in: root)
        try writeChromium([account], store: "AccountBookmarks", in: root)
        var selection = BrowserBookmarkSelection()
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: true)
        let original = try XCTUnwrap(selection.target())
        XCTAssertEqual(selection.results.count, 1)
        try writeChromium([], store: "AccountBookmarks", in: root)
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: false)
        let survivor = try XCTUnwrap(selection.target())
        XCTAssertEqual(survivor.url, original.url)
        XCTAssertNil(selection.target(expectedID: original.id), "A stale menu does not act on a changed row ID")
        XCTAssertEqual(selection.target(expectedID: survivor.id)?.url, original.url)

        try writeChromium([account], store: "AccountBookmarks", in: root)
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: false)
        var moved = account
        moved["url"] = "https://example.com/different"
        try writeChromium([moved], store: "AccountBookmarks", in: root)
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: false)
        XCTAssertEqual(selection.results.count, 2)
        XCTAssertNil(selection.target(), "A formerly merged selection cannot choose between two destinations")
    }

    func testSafariUUIDSurvivesRefreshButOldOrAmbiguousIDsDoNot() throws {
        let root = try temporaryLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let uuid = UUID().uuidString
        let stable = ["WebBookmarkType": "WebBookmarkTypeLeaf", "WebBookmarkUUID": uuid,
                      "URLString": "https://example.org/kept"]
        let old = ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://example.org/old"]
        func save(_ children: [[String: String]]) throws {
            try write(PropertyListSerialization.data(fromPropertyList: ["Children": children], format: .binary, options: 0),
                      to: "Safari/Bookmarks.plist", in: root)
        }
        var selection = BrowserBookmarkSelection()
        try save([stable, old])
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: true)
        let initial = try XCTUnwrap(selection.target())
        try save([old, stable])
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: false)
        XCTAssertEqual(selection.target(expectedID: initial.id)?.url, initial.url)
        let legacy = try XCTUnwrap(selection.results.first)
        selection.select(legacy.id)
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: false)
        XCTAssertNil(selection.target(), "A legacy record cannot inherit selection even at the same location")
        XCTAssertFalse(selection.results.contains { $0.id == legacy.id })
        selection.select(initial.id)
        var duplicate = stable
        duplicate["URLString"] = "https://example.org/ambiguous"
        try save([stable, duplicate])
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search(""), reset: false)
        XCTAssertNil(selection.target())
        XCTAssertEqual(Set(selection.results.map(\.id)).count, 2)
    }

    func testSameTitleDifferentURLsSurviveRefreshAndReopenWithoutSwappingTargets() throws {
        let root = try temporaryLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = leaf("Same").merging(["url": "https://example.com/first"]) { _, value in value }
        let second = leaf("Same").merging(["url": "https://example.com/second"]) { _, value in value }
        try writeChromium([first, second], in: root)
        var selection = BrowserBookmarkSelection()
        selection.replace(with: BrowserBookmarkCatalog.load(library: root).search("Same"), reset: true)
        let target = try XCTUnwrap(selection.results.last)
        XCTAssertEqual(target.url.absoluteString, "https://example.com/second")
        XCTAssertEqual(Set(selection.results.map(\.id)).count, 2)
        selection.select(target.id)

        try writeChromium([second, first], in: root)
        let refreshed = BrowserBookmarkCatalog.load(library: root).search("Same")
        XCTAssertEqual(refreshed.first?.id, target.id, "The selected row moved with the source reorder")
        selection.replace(with: refreshed, reset: false)
        XCTAssertEqual(selection.target()?.url, target.url)
        XCTAssertEqual(selection.target(expectedID: target.id)?.url, target.url)

        // A new page visit loads the catalog again; it should keep stable
        // identities without carrying the previous page's selection state.
        var reopened = BrowserBookmarkSelection()
        reopened.replace(with: BrowserBookmarkCatalog.load(library: root).search("Same"), reset: true)
        XCTAssertEqual(Set(reopened.results.map(\.id)), Set(refreshed.map(\.id)))
        reopened.select(target.id)
        XCTAssertEqual(reopened.target()?.url, target.url)
    }

    func testDeniedSyntheticSafariSourceKeepsChromeReadable() throws {
        guard getuid() != 0 else { throw XCTSkip("A root process can read a mode-zero file") }
        let root = try temporaryLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "Safari/Bookmarks.plist"
        let url = root.appendingPathComponent(path)
        let safari = ["Children": [["WebBookmarkType": "WebBookmarkTypeLeaf",
                                    "URLString": "https://example.org/safari"]]]
        try write(PropertyListSerialization.data(fromPropertyList: safari, format: .binary, options: 0), to: path, in: root)
        try writeChromium([leaf("Chrome")], in: root)
        XCTAssertEqual(BrowserBookmarkCatalog.load(library: root).search("").count, 2)

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        let catalog = BrowserBookmarkCatalog.load(library: root)
        XCTAssertEqual(catalog.issues, [.safari: .permission])
        XCTAssertEqual(catalog.search("").map(\.title), ["Chrome"])
        XCTAssertTrue(catalog.search("", browser: .safari).isEmpty)
    }

    private func leaf(_ title: String, guid: String = UUID().uuidString) -> [String: String] {
        ["type": "url", "guid": guid, "name": title, "url": "https://example.com/" + title]
    }

    private func writeChromium(_ children: [[String: String]], rootPath: String = "Application Support/Google/Chrome",
                               profile: String = "Default", store: String = "Bookmarks", in root: URL) throws {
        let document = ["roots": ["bookmark_bar": ["type": "folder", "children": children] as [String: Any]]]
        try write(JSONSerialization.data(withJSONObject: document), to: [rootPath, profile, store].joined(separator: "/"), in: root)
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
