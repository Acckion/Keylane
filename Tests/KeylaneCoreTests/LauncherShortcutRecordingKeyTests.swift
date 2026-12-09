import KeylaneCore
import XCTest

final class LauncherShortcutRecordingKeyTests: XCTestCase {
    func testOnlyExplicitUnmodifiedConfirmationCanSave() {
        func route(_ key: UInt16, modified: Bool = false, repeatEvent: Bool = false) -> LauncherShortcutRecordingKey {
            .init(key: key, hasModifiers: modified, isRepeat: repeatEvent)
        }
        XCTAssertEqual(route(53), .cancel)
        XCTAssertEqual(route(36), .confirm)
        XCTAssertEqual(route(76), .confirm)
        XCTAssertEqual(route(51), .clear)
        XCTAssertEqual(route(117), .clear)
        for key: UInt16 in [0, 1, 36, 51, 53, 76, 117] {
            XCTAssertEqual(route(key, modified: true), .record)
            XCTAssertEqual(route(key, modified: true, repeatEvent: true), .consumeRepeat)
        }
        XCTAssertEqual(route(36, repeatEvent: true), .consumeRepeat)
        XCTAssertEqual(route(0), .record)
    }

    func testCaptureKeepsTheExactFnAndSideBinding() throws {
        let old = Shortcut(gesture: .doubleRightOption)
        var draft = ShortcutRecordingInput(existing: old)
        let chord = Shortcut(key: 0, modifiers: Shortcut.fnMask | ShortcutModifierFamily.option.rawValue)
        XCTAssertEqual(LauncherShortcutRecordingKey(key: 0, hasModifiers: true, isRepeat: false), .record)
        draft.ordinaryKeyDown(chord)
        draft.replace(chord.cyclingSide(of: .option).cyclingSide(of: .option))
        draft.ordinaryKeyUp(0)
        let stored = try XCTUnwrap(draft.draft)
        XCTAssertTrue(stored.usesFn)
        XCTAssertEqual(stored.modifierSides?[.option], .right)
        XCTAssertEqual(draft.phase, .locked)
        XCTAssertNotEqual(stored, old)
    }
}
