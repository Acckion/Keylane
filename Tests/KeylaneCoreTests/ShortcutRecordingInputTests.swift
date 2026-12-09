import XCTest
@testable import KeylaneCore

final class ShortcutRecordingInputTests: XCTestCase {
    func testOpeningExistingBindingStartsLockedWhileUnassignedStartsIdle() {
        let unassigned = ShortcutRecordingInput()
        XCTAssertEqual(unassigned.phase, .idle)
        XCTAssertNil(unassigned.draft)

        let existing = Shortcut(gesture: .doubleRightCommand)
        var input = ShortcutRecordingInput(existing: existing)
        XCTAssertEqual(input.phase, .locked)
        XCTAssertEqual(input.draft, existing)
        XCTAssertTrue(input.liveKeycaps.isEmpty)
        input.completePendingSingle()
        XCTAssertEqual(input.draft, existing)
    }

    func testOrdinaryChordLocksOnKeyDownAndSurvivesEitherReleaseOrder() {
        let commandA = Shortcut(key: 0, modifiers: 256)
        let commandB = Shortcut(key: 11, modifiers: 256)
        for releaseModifierFirst in [false, true] {
            var input = ShortcutRecordingInput()
            input.modifiersChanged([.rightCommand], time: 1)
            XCTAssertEqual(input.phase, .capturing)
            XCTAssertEqual(input.liveKeycaps, ["R⌘"])
            input.ordinaryKeyDown(commandA)
            XCTAssertEqual(input.phase, .locked)
            XCTAssertEqual(input.draft, commandA)
            if releaseModifierFirst {
                input.modifiersChanged([], time: 1.2)
                input.ordinaryKeyUp(commandA.key)
            } else {
                input.ordinaryKeyUp(commandA.key)
                input.modifiersChanged([], time: 1.2)
            }
            XCTAssertEqual(input.phase, .locked)
            XCTAssertEqual(input.draft, commandA)
            input.modifiersChanged([.leftCommand], time: 2)
            XCTAssertEqual(input.phase, .capturing)
            input.ordinaryKeyDown(commandB)
            XCTAssertEqual(input.draft, commandB)
        }
    }

    func testPureCombinationWaitsForLastModifierAndDoesNotDiscardExistingBindingWhilePreviewing() {
        var input = ShortcutRecordingInput(existing: .launcher)
        input.modifiersChanged([.leftOption], time: 1)
        input.modifiersChanged([.leftOption, .rightOption], time: 1.05)
        input.modifiersChanged([.rightOption], time: 1.1)
        XCTAssertEqual(input.phase, .capturing)
        XCTAssertEqual(input.draft, .launcher)
        XCTAssertEqual(input.liveKeycaps, ["R⌥"])
        input.modifiersChanged([], time: 1.2)
        XCTAssertEqual(input.phase, .locked)
        XCTAssertEqual(input.draft?.gesture, .bothOption)
    }

    func testDoubleTapSupersedesPendingSingleAndShortTapCanBeConfirmed() {
        var input = ShortcutRecordingInput()
        input.modifiersChanged([.rightCommand], time: 1)
        input.modifiersChanged([], time: 1.06)
        XCTAssertEqual(input.phase, .capturing)
        XCTAssertNil(input.draft)
        input.modifiersChanged([.rightCommand], time: 1.16)
        input.advance(time: 1.5)
        XCTAssertEqual(input.phase, .capturing)
        input.modifiersChanged([], time: 1.21)
        XCTAssertEqual(input.phase, .locked)
        XCTAssertEqual(input.draft?.gesture, .doubleRightCommand)
        input.modifiersChanged([.leftOption], time: 2)
        input.modifiersChanged([], time: 2.06)
        input.completePendingSingle()
        XCTAssertEqual(input.draft?.gesture, .chord([.leftOption]))
        XCTAssertEqual(input.phase, .locked)
        input.replace(nil)
        XCTAssertNil(input.draft)
        XCTAssertEqual(input.phase, .locked)
    }

    func testHoldingModifierDoesNotFinishBeforeRelease() {
        var input = ShortcutRecordingInput()
        input.modifiersChanged([.fn], time: 1)
        input.advance(time: 3)
        XCTAssertEqual(input.phase, .capturing)
        XCTAssertNil(input.draft)
        input.modifiersChanged([], time: 3.1)
        XCTAssertEqual(input.phase, .locked)
        XCTAssertEqual(input.draft?.gesture, .holdFn)
    }
}
