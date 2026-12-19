import XCTest
@testable import KeylaneCore

final class ExtensionListPointerActivationTests: XCTestCase {
    func testAlreadySelectedAndAcknowledgedNewRowAreConsumedOnce() {
        var state = ExtensionListPointerActivation()
        state.request(rowID: "a", at: 0)
        XCTAssertEqual(state.actionRow(acknowledgedRow: "a", revision: 0, ready: true), "a")
        XCTAssertNil(state.actionRow(acknowledgedRow: "a", revision: 0, ready: true))
        state.request(rowID: "b", at: 0)
        XCTAssertNil(state.actionRow(acknowledgedRow: "a", revision: 0, ready: true))
        state.didSubmitSelection(rowID: "b", at: 0)
        XCTAssertNil(state.actionRow(acknowledgedRow: "b", revision: 0, ready: true))
        XCTAssertEqual(state.actionRow(acknowledgedRow: "b", revision: 1, ready: true), "b")
        XCTAssertNil(state.actionRow(acknowledgedRow: "b", revision: 2, ready: true))
    }

    func testWrongReplyLaterFrameAndBlockedFrameCannotReviveClick() {
        var state = ExtensionListPointerActivation()
        for (row, revision, ready) in [("a", 2, true), ("b", 3, true), ("b", 2, false)] {
            state.request(rowID: "b", at: 1)
            state.didSubmitSelection(rowID: "b", at: 1)
            XCTAssertNil(state.actionRow(acknowledgedRow: row, revision: revision, ready: ready))
            XCTAssertNil(state.actionRow(acknowledgedRow: "b", revision: 4, ready: true))
        }
    }

    func testUnsubmittedGestureCannotActivateFromUnrelatedNewFrame() {
        var state = ExtensionListPointerActivation()
        state.request(rowID: "a", at: 3)
        XCTAssertNil(state.actionRow(acknowledgedRow: "a", revision: 4, ready: true))
        XCTAssertNil(state.actionRow(acknowledgedRow: "a", revision: 3, ready: true))
        state.request(rowID: "a", at: 3)
        state.didSubmitSelection(rowID: "a", at: 4)
        XCTAssertNil(state.actionRow(acknowledgedRow: "a", revision: 5, ready: true))
    }

    func testNewClickSupersedesOldAndExplicitCancelDiscardsIt() {
        var state = ExtensionListPointerActivation()
        state.request(rowID: "a", at: 0)
        state.didSubmitSelection(rowID: "a", at: 0)
        state.request(rowID: "c", at: 1)
        XCTAssertNil(state.actionRow(acknowledgedRow: "a", revision: 1, ready: true))
        state.didSubmitSelection(rowID: "c", at: 1)
        XCTAssertEqual(state.actionRow(acknowledgedRow: "c", revision: 2, ready: true), "c")
        state.request(rowID: "c", at: 2)
        state.cancel()
        XCTAssertNil(state.actionRow(acknowledgedRow: "c", revision: 2, ready: true))
    }
}
