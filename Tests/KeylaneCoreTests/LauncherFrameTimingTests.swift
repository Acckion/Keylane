import XCTest
@testable import KeylaneCore

final class LauncherFrameTimingTests: XCTestCase {
    func testSeparatesCallbackLatenessAndNativeResizeCost() {
        var timing = LauncherFrameTiming()
        timing.record(entry: 0, expectedStep: 0.008, nativeCost: nil)
        timing.record(entry: 0.008, expectedStep: 0.008, nativeCost: 0.002)
        timing.record(entry: 0.024, expectedStep: 0.008, nativeCost: 0.011)
        timing.record(entry: 0.040, expectedStep: 0.016, nativeCost: 0.004)
        let stats = timing.summary()
        XCTAssertEqual(stats.callbacks, 4)
        XCTAssertEqual(stats.gaps, 3)
        XCTAssertEqual(stats.lateGaps, 1)
        XCTAssertEqual(stats.maxGapMS, 16, accuracy: 0.001)
        XCTAssertEqual(stats.resizeCalls, 3)
        XCTAssertEqual(stats.resizeP95MS, 11, accuracy: 0.001)
        XCTAssertEqual(stats.resizeMaxMS, 11, accuracy: 0.001)
    }

    func testBoundedBufferAndEmptySummary() {
        var timing = LauncherFrameTiming()
        XCTAssertEqual(timing.summary().callbacks, 0)
        XCTAssertEqual(timing.summary().resizeP95MS, 0)
        for i in 0..<400 { timing.record(entry: Double(i) * 0.016, expectedStep: 0.016, nativeCost: nil) }
        let stats = timing.summary()
        XCTAssertEqual(stats.callbacks, 256)
        XCTAssertEqual(stats.gaps, 255)
        XCTAssertEqual(stats.lateGaps, 0)
        XCTAssertTrue(stats.truncated)
    }
}
