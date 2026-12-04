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

    func testWindowCallSpanningARequestRetainsItsOriginalTransition() throws {
        var events = LauncherFrameOrdering()
        events.append(.begin(id: 1, expands: true), at: 1)
        events.append(.request(source: "query_empty_crossing", active: 1), at: 1.04)
        events.append(.end(id: 1, completed: false), at: 1.05)
        events.append(.begin(id: 2, expands: false), at: 1.05)
        events.append(.slowResize(id: 1, began: 1.02), at: 1.13)
        let trace = events.chronologicalEntries
        XCTAssertEqual(trace.count, 5)
        XCTAssertEqual(trace.last?.event, .slowResize(id: 1, began: 1.02))
        XCTAssertEqual(trace[1].event, .request(source: "query_empty_crossing", active: 1))
        XCTAssertEqual(trace.last?.at, 1.13)
        for i in 0..<300 { events.append(.end(id: UInt64(i + 3), completed: true), at: Double(i + 2)) }
        XCTAssertEqual(events.chronologicalEntries.count, 256)
        XCTAssertEqual(events.discarded, 49)
        XCTAssertEqual(events.chronologicalEntries.first?.at, 46)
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
