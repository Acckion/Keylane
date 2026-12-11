import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSClipboardTextTransformTests: XCTestCase {
    private func action(_ content: String = #"{"kind":"copy","text":"result"}"#) throws -> MacOSReviewedDesktopAction {
        try JSONDecoder().decode(MacOSReviewedDesktopAction.self, from: Data(content.utf8))
    }

    private func read(_ source: MacOSClipboardTextTransform.Source, _ text: String?, generation: Int,
                      in session: inout MacOSClipboardTextTransform) -> Data? {
        guard session.begin(source) else { return nil }
        return session.finish(source, text: text, generation: generation)
    }

    func testOnlyOneTextSnapshotAndOneUnchangedGenerationWrite() throws {
        var session = MacOSClipboardTextTransform()
        let expected = try XCTUnwrap(read(.clipboard, "中文 / text", generation: 42, in: &session))
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: expected), ["text": "中文 / text"])
        XCTAssertFalse(session.begin(.clipboard))
        XCTAssertFalse(session.begin(.selection))
        let copy = try action()
        XCTAssertEqual(session.consumeWrite(copy, generation: 42), .clipboard)
        XCTAssertNil(session.consumeWrite(copy, generation: 42))
    }

    func testFallbackAllowedInEitherOrderButOnlyForMissingInput() throws {
        let inputs: [(MacOSClipboardTextTransform.Source, MacOSClipboardTextTransform.Source)] =
            [(.clipboard, .selection), (.selection, .clipboard)]
        let paste = try action(#"{"kind":"paste","text":"modified"}"#)
        for (preferred, alternate) in inputs {
            var session = MacOSClipboardTextTransform()
            let empty = read(preferred, nil, generation: 1, in: &session)
            if let empty { XCTAssertFalse(MacOSClipboardTextTransform.containsText(empty, from: preferred)) }
            XCTAssertFalse(session.begin(preferred))
            let text = try XCTUnwrap(read(alternate, "fallback", generation: 2, in: &session))
            XCTAssertTrue(MacOSClipboardTextTransform.containsText(text, from: alternate))
            XCTAssertEqual(session.consumeWrite(paste, generation: 2), alternate)
            XCTAssertNil(session.consumeWrite(paste, generation: 2))
        }
    }

    func testNoOverwriteForChangedMissingOrOversizedSnapshot() throws {
        let copy = try action()
        let sources: [MacOSClipboardTextTransform.Source] = [.clipboard, .selection]
        for source in sources {
            var changed = MacOSClipboardTextTransform()
            XCTAssertNotNil(read(source, "old", generation: 1, in: &changed))
            XCTAssertNil(changed.consumeWrite(copy, generation: 2))
            XCTAssertNil(changed.consumeWrite(copy, generation: 1))

            for text in [nil, "", String(repeating: "x", count: 4097), String(repeating: "\n", count: 4096), "a\0"] {
                var session = MacOSClipboardTextTransform()
                let data = read(source, text, generation: 99, in: &session)
                if let data { XCTAssertFalse(MacOSClipboardTextTransform.containsText(data, from: source)) }
                XCTAssertNil(session.consumeWrite(copy, generation: 99))
            }
        }
        var notRead = MacOSClipboardTextTransform()
        XCTAssertNil(notRead.consumeWrite(copy, generation: 99))
        XCTAssertFalse(notRead.begin(.selection))
    }

    func testNoRichTextFileTokenOrHistoryGrant() throws {
        for json in [#"{"kind":"copy","text":"x","html":"<b>x</b>"}"#,
                     #"{"kind":"copy","text":"x","target":"token"}"#,
                     #"{"kind":"paste","text":""}"#] {
            var session = MacOSClipboardTextTransform()
            _ = read(.clipboard, "original", generation: 1, in: &session)
            XCTAssertNil(try session.consumeWrite(action(json), generation: 1))
            XCTAssertNil(try session.consumeWrite(action(), generation: 1))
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
