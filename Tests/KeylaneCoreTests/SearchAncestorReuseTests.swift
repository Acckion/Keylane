import Foundation
import XCTest
import KeylaneCore

final class SearchAncestorReuseTests: XCTestCase {
    func testRepeatedParentsKeepLeafAndScopeBoundaries() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let parent = root.appendingPathComponent("Sources/Shared")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "*.private\nblocked/\n!safe.private\n".write(to: parent.appendingPathComponent(".ignore"), atomically: true, encoding: .utf8)
        var o = FileSearchOptions(roots:[root.path])
        o.ignorePatterns = []
        var policy = FileSearchLocation(options: o, automaticExclusions: [parent.path + "/denied"])
        func allowed(_ name: String, _ folder: Bool = false) -> Bool {
            policy.includesSavedResult(at: parent.path + "/" + name, directory: folder)
        }
        for _ in 0..<3 {
            XCTAssertTrue(allowed("ok"))
            XCTAssertTrue(allowed("safe.private"))
            XCTAssertFalse(allowed("secret.private"))
            XCTAssertFalse(allowed("blocked/data"))
            XCTAssertFalse(allowed(".hidden/data"))
            XCTAssertFalse(allowed("denied/data"))
            XCTAssertTrue(allowed("Demo.app", true))
            XCTAssertFalse(allowed("Demo.app/Contents/info"))
        }
        try "ok\n".write(to: parent.appendingPathComponent(".ignore"), atomically: true, encoding: .utf8)
        policy = FileSearchLocation(options: o, automaticExclusions: [])
        XCTAssertFalse(allowed("ok"))
        XCTAssertTrue(allowed("secret.private"))
    }
    func testDifferentOwnerCannotReuseNestedRootValidation() throws {
        let root = "/Users/fixture"
        let nested = root + "/.hidden/explicit"
        var policy = FileSearchLocation(options: .init(roots: [root,nested]), automaticExclusions: [])
        let path = nested + "/a/b.txt"
        XCTAssertTrue(policy.includesDeferredContent(at: path, ownedBy: nested))
        XCTAssertFalse(policy.includesDeferredContent(at: path, ownedBy: root))
    }
}
