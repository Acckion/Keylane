import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSVerifiedTextPasteTests: XCTestCase {
    func testReceiptRequiresExactPreflightAndExpectedUTF16Caret() throws {
        let proof = try XCTUnwrap(MacOSVerifiedTextPaste(baseline: "x🙂ßz", location: 1, length: 3, replacement: "🌙中"))
        XCTAssertTrue(proof.matchesBefore(text: "x🙂ßz", location: 1, length: 3))
        XCTAssertFalse(proof.matchesBefore(text: "y🙂ßz", location: 1, length: 3))
        XCTAssertFalse(proof.matchesBefore(text: "x🙂ßz", location: 3, length: 1))
        XCTAssertTrue(proof.matchesAfter(text: "x🌙中z", location: 4, length: 0))
        XCTAssertFalse(proof.matchesAfter(text: "x🌙中z", location: 3, length: 0))
        XCTAssertFalse(proof.matchesAfter(text: "x🌙中z", location: 4, length: 1))
        XCTAssertFalse(proof.matchesAfter(text: "x🙂ßz", location: 4, length: 0))
    }

    func testCanonicalEquivalenceDoesNotConfirmTheWrongCodeUnits() throws {
        let proof = try XCTUnwrap(MacOSVerifiedTextPaste(baseline: "x", location: 0, length: 1, replacement: "é"))
        XCTAssertTrue(proof.matchesAfter(text: "é", location: 1, length: 0))
        XCTAssertFalse(proof.matchesAfter(text: "e\u{301}", location: 1, length: 0))
    }

    func testRejectsUnobservableReplacementAndInvalidOrOversizedInputs() {
        XCTAssertNil(MacOSVerifiedTextPaste(baseline: "same", location: 0, length: 4, replacement: "same"))
        XCTAssertNil(MacOSVerifiedTextPaste(baseline: "🙂", location: 1, length: 1, replacement: "x"))
        XCTAssertNil(MacOSVerifiedTextPaste(baseline: "x", location: 2, length: 0, replacement: "x"))
        XCTAssertNil(MacOSVerifiedTextPaste(baseline: "x", location: 0, length: 0, replacement: ""))
        XCTAssertNil(MacOSVerifiedTextPaste(baseline: String(repeating: "x", count: 65537), location: 0, length: 1, replacement: "y"))
    }

    func testTransformSelectionUsesUTF16AndRejectsFileTokens() {
        XCTAssertEqual(MacOSVerifiedTextPaste.selectedText(in: "a🙂z", location: 1, length: 2), "🙂")
        XCTAssertNil(MacOSVerifiedTextPaste.selectedText(in: "a🙂z", location: 1, length: 1))
        XCTAssertNil(MacOSVerifiedTextPaste.selectedText(in: "a🙂z", location: 1, length: 0))
        let read = MacOSReviewedDesktopAction.Interaction(method: "query", payload: "transformSelection")
        XCTAssertEqual(read?.capability, MacOSVerifiedTextPaste.selectionCapability)
        XCTAssertNil(MacOSReviewedDesktopAction.Interaction(method: "query", payload: "transformSelection:token"))
        let grants: Set<String> = [MacOSVerifiedTextPaste.selectionCapability, "clipboard.paste"]
        XCTAssertEqual(try? MacOSRestrictedNoViewDriver.desktopGrants(commandID: "fixture", capabilities: grants, foreground: true), grants)
        XCTAssertEqual(try? MacOSRestrictedNoViewDriver.desktopGrants(commandID: "fixture", capabilities: grants, foreground: false), [])
    }
}
