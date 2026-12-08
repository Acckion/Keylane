import Foundation
import XCTest
@testable import KeylaneCore

final class ModifierShortcutGestureTests: XCTestCase {
    func testSavedCarbonShortcutsRemainCompatibleAndGesturesCanBeBoundIndependently() throws {
        let old = Data(#"{"key":49,"modifiers":2048}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(Shortcut.self, from: old), .launcher)
        let bindings = Dictionary(uniqueKeysWithValues: ModifierShortcutGesture.presets.enumerated().map {
            (String($0.offset), Shortcut(gesture: $0.element))
        })
        XCTAssertNil(ShortcutValidation.conflict(in: bindings))
        let legacy = Data(#"{"key":0,"modifiers":0,"gesture":"doubleCommand"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(Shortcut.self, from: legacy), Shortcut(gesture: .doubleLeftCommand))
        let encoded = try JSONEncoder().encode(bindings)
        XCTAssertEqual(try JSONDecoder().decode([String: Shortcut].self, from: encoded), bindings)
        var invalid = bindings
        invalid["duplicate"] = Shortcut(gesture: .holdFn)
        XCTAssertNotNil(ShortcutValidation.conflict(in: invalid))
    }

    func testLegacyLauncherDoubleTapMigratesOnlyWithoutDisplacingCustomShortcuts() {
        let other = Shortcut(gesture: .holdFn)
        let cases: [(String, ModifierShortcutGesture)] = [
            ("command", .doubleLeftCommand), ("option", .doubleLeftOption),
            ("control", .doubleLeftControl), ("shift", .doubleLeftShift),
        ]
        for (legacy, gesture) in cases {
            let expected = ["launcher": Shortcut(gesture: gesture), "other": other]
            XCTAssertEqual(ShortcutValidation.migratingLauncherDoubleTap(legacy, in: ["other": other]), expected)
            XCTAssertEqual(ShortcutValidation.migratingLauncherDoubleTap(legacy, in: ["launcher": .launcher, "other": other]), expected)
            XCTAssertNil(ShortcutValidation.migratingLauncherDoubleTap(legacy, in: expected))
        }
        XCTAssertNil(ShortcutValidation.migratingLauncherDoubleTap("command", in: ["launcher": other]))
        XCTAssertNil(ShortcutValidation.migratingLauncherDoubleTap("command", in: ["other": Shortcut(gesture: .doubleLeftCommand)]))
        XCTAssertNil(ShortcutValidation.migratingLauncherDoubleTap("off", in: ["launcher": .launcher]))
        XCTAssertNil(ShortcutValidation.migratingLauncherDoubleTap("unknown", in: [:]))
    }

    func testDoubleTapRequiresTwoSoloTapsOnSamePhysicalSide() {
        let cases: [(PhysicalModifier, ModifierShortcutGesture)] = [
            (.leftCommand, .doubleLeftCommand), (.rightCommand, .doubleRightCommand),
            (.leftOption, .doubleLeftOption), (.rightOption, .doubleRightOption),
            (.leftControl, .doubleLeftControl), (.rightControl, .doubleRightControl),
            (.leftShift, .doubleLeftShift), (.rightShift, .doubleRightShift), (.fn, .doubleFn),
        ]
        for (key, gesture) in cases {
            var tracker = ModifierShortcutTracker()
            let configured = Set(ModifierShortcutGesture.presets)
            XCTAssertTrue(tracker.update(held: [key], time: 1, enabled: configured).isEmpty)
            XCTAssertTrue(tracker.update(held: [], time: 1.08, enabled: configured).isEmpty)
            XCTAssertTrue(tracker.update(held: [key], time: 1.15, enabled: configured).isEmpty)
            XCTAssertEqual(tracker.update(held: [], time: 1.20, enabled: configured), [.pulse(gesture)])
        }
        var tracker = ModifierShortcutTracker()
        let enabled: Set<ModifierShortcutGesture> = [.doubleLeftCommand, .doubleRightCommand]
        _ = tracker.update(held: [.leftCommand], time: 1, enabled: enabled)
        _ = tracker.update(held: [], time: 1.08, enabled: enabled)
        _ = tracker.update(held: [.rightCommand], time: 1.15, enabled: enabled)
        XCTAssertTrue(tracker.update(held: [], time: 1.20, enabled: enabled).isEmpty)
        _ = tracker.update(held: [.rightCommand], time: 1.25, enabled: enabled)
        tracker.interrupt()
        XCTAssertTrue(tracker.update(held: [], time: 1.30, enabled: enabled).isEmpty)
    }

    func testBothModifierSidesFireOnceInEitherOrderAndReleaseOnFirstKeyUp() {
        for (left, right, gesture): (PhysicalModifier, PhysicalModifier, ModifierShortcutGesture) in [
            (.leftCommand, .rightCommand, .bothCommand), (.leftOption, .rightOption, .bothOption),
            (.leftShift, .rightShift, .bothShift), (.leftControl, .rightControl, .bothControl),
        ] {
            for (first, second) in [(left, right), (right, left)] {
                var tracker = ModifierShortcutTracker()
                XCTAssertTrue(tracker.update(held: [first], time: 1, enabled: [gesture]).isEmpty)
                XCTAssertTrue(tracker.update(held: [first, second], time: 1.10, enabled: [gesture]).isEmpty)
                XCTAssertTrue(tracker.update(held: [first, second], time: 1.20, enabled: [gesture]).isEmpty)
                XCTAssertEqual(tracker.update(held: [second], time: 1.30, enabled: [gesture]), [.pulse(gesture)])
                XCTAssertTrue(tracker.update(held: [first, second], time: 1.40, enabled: [gesture]).isEmpty)
                XCTAssertTrue(tracker.update(held: [], time: 1.50, enabled: [gesture]).isEmpty)
            }
        }
    }

    func testHoldFnDoesNotDoubleTapAndCancellationInvalidatesItsTimer() {
        var tracker = ModifierShortcutTracker()
        let enabled: Set<ModifierShortcutGesture> = [.holdFn, .doubleFn]
        _ = tracker.update(held: [.fn], time: 1, enabled: enabled)
        XCTAssertTrue(tracker.tick(time: 1.29).isEmpty)
        XCTAssertEqual(tracker.tick(time: 1.30), [.press(.holdFn)])
        XCTAssertTrue(tracker.tick(time: 1.35).isEmpty)
        XCTAssertEqual(tracker.update(held: [], time: 1.40, enabled: enabled), [.release(.holdFn)])
        _ = tracker.update(held: [.fn], time: 2, enabled: enabled)
        tracker.interrupt()
        XCTAssertTrue(tracker.tick(time: 2.40).isEmpty)
        XCTAssertTrue(tracker.update(held: [], time: 2.45, enabled: enabled).isEmpty)
        _ = tracker.update(held: [.fn], time: 3, enabled: enabled)
        XCTAssertEqual(tracker.tick(time: 3.40), [.press(.holdFn)])
        XCTAssertEqual(tracker.reset(), [.release(.holdFn)])
        XCTAssertTrue(tracker.tick(time: 4).isEmpty)
    }
    func testSingleWaitsOnlyWhenCompetingWithDoubleAndHoldSuppressesBoth() {
        let single = ModifierShortcutGesture.chord([.rightOption])
        let double = ModifierShortcutGesture.double(.rightOption)
        let hold = ModifierShortcutGesture.hold(.rightOption)
        var tracker = ModifierShortcutTracker()
        let all: Set<ModifierShortcutGesture> = [single, double, hold]
        _ = tracker.update(held: [.rightOption], time: 1, enabled: all)
        XCTAssertTrue(tracker.update(held: [], time: 1.05, enabled: all).isEmpty)
        XCTAssertTrue(tracker.tick(time: 1.25).isEmpty)
        XCTAssertEqual(tracker.tick(time: 1.41), [.pulse(single)])
        _ = tracker.update(held: [.rightOption], time: 2, enabled: all)
        _ = tracker.update(held: [], time: 2.05, enabled: all)
        _ = tracker.update(held: [.rightOption], time: 2.12, enabled: all)
        XCTAssertEqual(tracker.update(held: [], time: 2.16, enabled: all), [.pulse(double)])
        _ = tracker.update(held: [.rightOption], time: 3, enabled: all)
        XCTAssertEqual(tracker.tick(time: 3.31), [.press(hold)])
        XCTAssertEqual(tracker.update(held: [], time: 3.50, enabled: all), [.release(hold)])
        XCTAssertTrue(tracker.tick(time: 4).isEmpty)
        _ = tracker.update(held: [.rightOption], time: 5, enabled: [single])
        XCTAssertEqual(tracker.update(held: [], time: 5.07, enabled: [single]), [.pulse(single)])
    }

    func testMixedChordWaitsAndPlainKeyCancelsWithBothSidesHeld() {
        let mixed = ModifierShortcutGesture.chord([.rightCommand, .rightOption, .leftShift])
        let pair = ModifierShortcutGesture.bothCommand
        let enabled: Set<ModifierShortcutGesture> = [mixed, pair]
        var tracker = ModifierShortcutTracker()
        _ = tracker.update(held: [.rightOption], time: 1, enabled: enabled)
        _ = tracker.update(held: [.rightOption, .leftShift], time: 1.1, enabled: enabled)
        XCTAssertTrue(tracker.update(held: mixed.keys, time: 1.2, enabled: enabled).isEmpty)
        XCTAssertEqual(tracker.update(held: [.rightOption, .rightCommand], time: 1.3, enabled: enabled), [.pulse(mixed)])
        _ = tracker.update(held: [], time: 1.4, enabled: enabled)
        _ = tracker.update(held: [.rightCommand], time: 2, enabled: enabled)
        _ = tracker.update(held: pair.keys, time: 2.1, enabled: enabled)
        tracker.interrupt() // S pressed while both Command keys are down.
        XCTAssertTrue(tracker.update(held: [.rightCommand], time: 2.2, enabled: enabled).isEmpty)
        XCTAssertTrue(tracker.update(held: [], time: 2.3, enabled: enabled).isEmpty)
    }

    func testSideLabelsAndFnOrStandaloneFunctionKeyValidation() {
        XCTAssertEqual(ModifierShortcutGesture.doubleRightCommand.keycaps, ["R⌘", "R⌘"])
        XCTAssertEqual(ModifierShortcutGesture.bothOption.keycaps, ["L⌥", "R⌥"])
        XCTAssertTrue(Shortcut(key: 0, modifiers: Shortcut.fnMask).isValid)
        XCTAssertTrue(Shortcut(key: 0, modifiers: Shortcut.fnMask | 4096).isValid)
        for key in Shortcut.extendedFunctionKeys { XCTAssertTrue(Shortcut(key: key, modifiers: 0).isValid) }
        XCTAssertFalse(Shortcut(key: 0, modifiers: 0).isValid)
    }
}
