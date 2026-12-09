import Carbon
import XCTest
import KeylaneCore

final class HyperFunctionKeyTests: XCTestCase {
    func testMenuOffersExactlyTheStandardFunctionKeysInOrder() {
        let codes = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
                     kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        XCTAssertEqual(HyperKeySource.available.compactMap(\.keyCode), codes.map(UInt16.init))
        XCTAssertEqual(HyperKeySource.available.map(\.title), (1...12).map { "F\($0)" })
        XCTAssertNil(HyperKeySource.capsLock.keyCode)
        for family in ["Command", "Option", "Control", "Shift"] {
            XCTAssertNil(HyperKeySource(rawValue: "left" + family))
            XCTAssertNil(HyperKeySource(rawValue: "right" + family))
        }
    }

    func testSourceTappedAloneReplaysButAfterAChordDoesNot() {
        var tracker = HyperFunctionKeyTracker()
        XCTAssertEqual(tracker.releaseSource(), .passThrough)
        tracker.beginSource(viaFn: false)
        XCTAssertEqual(tracker.releaseSource(), .replay)
        tracker.beginSource(viaFn: false)
        XCTAssertEqual(tracker.keyDown(0, isRepeat: false), .hyper)
        XCTAssertEqual(tracker.keyUp(0), .hyper)
        XCTAssertEqual(tracker.releaseSource(), .suppress)
        XCTAssertEqual(tracker.releaseSource(), .passThrough)
        tracker.beginSource(viaFn: true)
        XCTAssertEqual(tracker.releaseSource(), .replay)
    }

    func testReleasingSourceFirstPreservesMappedRepeatsAndKeyUpIncludingFnPolicy() {
        var tracker = HyperFunctionKeyTracker()
        XCTAssertNil(tracker.keyDown(0, isRepeat: false))
        tracker.beginSource(viaFn: true)
        XCTAssertNil(tracker.keyDown(0, isRepeat: true))
        XCTAssertEqual(tracker.keyDown(38, isRepeat: false), .hyperWithoutFn)
        XCTAssertEqual(tracker.keyDown(40, isRepeat: false), .hyperWithoutFn)
        XCTAssertEqual(tracker.releaseSource(), .suppress)
        XCTAssertEqual(tracker.keyDown(38, isRepeat: true), .hyperWithoutFn)
        XCTAssertEqual(tracker.keyUp(38), .hyperWithoutFn)
        XCTAssertNil(tracker.keyUp(0))
        tracker.beginSource(viaFn: false)
        XCTAssertEqual(tracker.keyUp(40), .hyperWithoutFn)
        XCTAssertEqual(tracker.keyDown(38, isRepeat: false), .hyper)
        XCTAssertEqual(tracker.keyUp(38), .hyper)
    }

    func testKeyHeldBeforeSourceDoesNotPreventSoloReplay() {
        var tracker = HyperFunctionKeyTracker()
        _ = tracker.keyDown(0, isRepeat: false)
        tracker.beginSource(viaFn: false)
        XCTAssertNil(tracker.keyDown(0, isRepeat: true))
        XCTAssertNil(tracker.keyUp(0))
        XCTAssertEqual(tracker.releaseSource(), .replay)
    }
}
