import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSClipboardTextTransformTests: XCTestCase {
    private func action(_ content: String = #"{"kind":"copy","text":"result"}"#) throws -> MacOSReviewedDesktopAction {
        try JSONDecoder().decode(MacOSReviewedDesktopAction.self, from: Data(content.utf8))
    }

    func testOnlyOneTextSnapshotAndOneUnchangedGenerationWrite() throws {
        var session = MacOSClipboardTextTransform()
        let expected = try XCTUnwrap(session.read("中文 / text", generation: 42, isPrivate: false))
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: expected), ["text": "中文 / text"])
        XCTAssertNil(session.read("later", generation: 43, isPrivate: false))
        let copy = try action()
        XCTAssertTrue(session.consumeCopy(copy, generation: 42))
        XCTAssertFalse(session.consumeCopy(copy, generation: 42))
    }

    func testNoOverwriteForChangedPrivateMissingAndOversizedClipboard() throws {
        let copy = try action()
        var changed = MacOSClipboardTextTransform()
        XCTAssertNotNil(changed.read("old", generation: 1, isPrivate: false))
        XCTAssertFalse(changed.consumeCopy(copy, generation: 2))
        XCTAssertFalse(changed.consumeCopy(copy, generation: 1))

        for (text, isPrivate) in [("private", true), (nil, false), ("", false),
                                  (String(repeating: "x", count: 4097), false),
                                  (String(repeating: "\n", count: 4096), false)] as [(String?, Bool)] {
            var session = MacOSClipboardTextTransform()
            let value = session.read(text, generation: 99, isPrivate: isPrivate)
            XCTAssertEqual(value, text == nil || text == "" ? Data("{}".utf8) : nil)
            XCTAssertFalse(session.consumeCopy(copy, generation: 99))
        }
    }

    func testNoRichTextFileTokenOrHistoryGrant() throws {
        for json in [#"{"kind":"copy","text":"x","html":"<b>x</b>"}"#,
                     #"{"kind":"copy","text":"x","target":"token"}"#,
                     #"{"kind":"paste","text":"x"}"#] {
            var session = MacOSClipboardTextTransform()
            _ = session.read("original", generation: 1, isPrivate: false)
            XCTAssertFalse(try session.consumeCopy(action(json), generation: 1))
        }
        let text = MacOSReviewedDesktopAction.Interaction(method: "query", payload: "clipboardText")
        let history = MacOSReviewedDesktopAction.Interaction(method: "clipboardHistory", payload: "1")
        let rich = MacOSReviewedDesktopAction.Interaction(method: "query", payload: "clipboard")
        XCTAssertEqual(text?.capability, "clipboard.text.read")
        XCTAssertNotEqual(history?.capability, text?.capability)
        XCTAssertNotEqual(rich?.capability, text?.capability)
        XCTAssertNil(MacOSReviewedDesktopAction.Interaction(method: "query", payload: "clipboardText:fake"))
        let grants: Set<String> = ["clipboard.text.read", "clipboard.write"]
        XCTAssertEqual(try MacOSRestrictedNoViewDriver.desktopGrants(commandID: "fixture", capabilities: grants, foreground: true), grants)
        XCTAssertTrue(try MacOSRestrictedNoViewDriver.desktopGrants(commandID: "fixture", capabilities: grants, foreground: false).isEmpty)
    }
}
