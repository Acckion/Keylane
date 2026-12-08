import Foundation
import XCTest
@testable import KeylaneCore

final class ShortcutModifierSideTests: XCTestCase {
    func testOrdinaryChordDefaultsToEitherAndCanBindTwoDifferentSides() throws {
        let generic = Shortcut(key: 0, modifiers: 256)
        let left = generic.cyclingSide(of: .command)
        let right = left.cyclingSide(of: .command)
        XCTAssertEqual(right.cyclingSide(of: .command), generic)
        XCTAssertEqual(left.modifierSides, [.command: .left])
        XCTAssertEqual(right.modifierSides, [.command: .right])
        XCTAssertNil(ShortcutValidation.conflict(in: ["left": left, "right": right]))
        XCTAssertTrue(generic.overlaps(left))
        XCTAssertTrue(generic.overlaps(right))
        XCTAssertFalse(left.overlaps(right))
        let stored = try JSONEncoder().encode(right)
        XCTAssertEqual(try JSONDecoder().decode(Shortcut.self, from: stored), right)
    }

    func testOrdinaryChordMatchesOnlySelectedSideAndCannotDispatchBothActions() {
        let generic = Shortcut(key: 1, modifiers: 256 | 2048)
        let left = generic.cyclingSide(of: .command)
        let right = left.cyclingSide(of: .command)
        XCTAssertTrue(right.matchesPhysicalChord(generic, held: [.rightCommand, .leftOption]))
        XCTAssertFalse(right.matchesPhysicalChord(generic, held: [.leftCommand, .rightOption]))
        let both: Set<PhysicalModifier> = [.leftCommand, .rightCommand, .leftOption]
        XCTAssertFalse(left.matchesPhysicalChord(generic, held: both))
        XCTAssertFalse(right.matchesPhysicalChord(generic, held: both))
        XCTAssertTrue(generic.matchesPhysicalChord(generic, held: both))
        XCTAssertNotNil(ShortcutValidation.conflict(in: ["either": generic, "right": right]))
    }

    func testBothSideKeysStayFixedWhileOtherModifierInTheChordCanCycle() {
        let original = ModifierShortcutGesture.chord([.leftCommand, .rightCommand, .rightOption])
        XCTAssertFalse(original.canCycleSide(of: .command))
        XCTAssertEqual(original.cyclingSide(of: .command), original)
        let next = original.cyclingSide(of: .option)
        XCTAssertEqual(Set(next.keycaps), ["L⌘", "R⌘", "⌥"])
        XCTAssertTrue(next.overlaps(original))
        XCTAssertTrue(next.overlaps(.chord([.leftCommand, .rightCommand, .leftOption])))
        XCTAssertFalse(next.overlaps(.chord([.leftCommand, .leftOption])))
    }

    func testDoubleTapCyclesAsOneGestureAndEitherStillRequiresTwoTapsOnSameSide() throws {
        let left = ModifierShortcutGesture.doubleLeftCommand
        let right = left.cyclingSide(of: .command)
        let either = right.cyclingSide(of: .command)
        XCTAssertEqual(left.keycaps, ["L⌘", "L⌘"])
        XCTAssertEqual(right.keycaps, ["R⌘", "R⌘"])
        XCTAssertEqual(either.keycaps, ["⌘", "⌘"])
        XCTAssertEqual(either.cyclingSide(of: .command), left)
        XCTAssertEqual(try JSONDecoder().decode(ModifierShortcutGesture.self, from: JSONEncoder().encode(either)), either)
        let enabled: Set<ModifierShortcutGesture> = [either]
        var tracker = ModifierShortcutTracker()
        _ = tracker.update(held: [.leftCommand], time: 1, enabled: enabled)
        _ = tracker.update(held: [], time: 1.02, enabled: enabled)
        _ = tracker.update(held: [.rightCommand], time: 1.04, enabled: enabled)
        XCTAssertTrue(tracker.update(held: [], time: 1.06, enabled: enabled).isEmpty)
        _ = tracker.update(held: [.rightCommand], time: 1.10, enabled: enabled)
        XCTAssertEqual(tracker.update(held: [], time: 1.12, enabled: enabled), [.pulse(right)])
    }

    func testSingleAndHoldCanMoveBetweenLeftRightAndEither() {
        let single = ModifierShortcutGesture.chord([.leftOption])
        let either = single.cyclingSide(of: .option).cyclingSide(of: .option)
        XCTAssertEqual(either.keycaps, ["⌥"])
        XCTAssertTrue(either.overlaps(.chord([.rightOption])))
        XCTAssertFalse(either.overlaps(.bothOption))
        let hold = ModifierShortcutGesture.hold(.leftControl).cyclingSide(of: .control).cyclingSide(of: .control)
        var tracker = ModifierShortcutTracker()
        _ = tracker.update(held: [.rightControl], time: 2, enabled: [hold])
        XCTAssertEqual(tracker.tick(time: 2.31), [.press(.hold(.rightControl))])
        XCTAssertEqual(tracker.update(held: [], time: 2.45, enabled: [hold]), [.release(.hold(.rightControl))])
    }
}
