import XCTest
@testable import KeylaneCore

final class LauncherResizeTimelineTests: XCTestCase {
    func testExpandKeepsTheShortcutMergeAndResizeCurves() throws {
        let timeline = LauncherResizeTimeline(expands: true, startsAtCompactHeight: true, initialMerge: 0)
        let merging = timeline.frame(at: 0.08, endsCompact: false)
        XCTAssertEqual(merging.merge, 0.5, accuracy: 1e-9)
        XCTAssertNil(merging.resize)
        XCTAssertFalse(merging.complete)
        let halfway = timeline.frame(at: 0.16 + 0.17, endsCompact: false)
        XCTAssertEqual(halfway.merge, 1)
        XCTAssertEqual(try XCTUnwrap(halfway.resize), 0.5, accuracy: 1e-9)
        XCTAssertFalse(halfway.complete)
        let missedFrames = timeline.frame(at: 0.64, endsCompact: false)
        XCTAssertEqual(missedFrames.resize, 1)
        XCTAssertTrue(missedFrames.complete)
    }

    func testInterruptedMergeStartsFromItsVisibleProgress() throws {
        let timeline = LauncherResizeTimeline(expands: true, startsAtCompactHeight: true, initialMerge: 0.5)
        XCTAssertEqual(timeline.frame(at: -0.001, endsCompact: false).merge, 0.5)
        XCTAssertEqual(timeline.frame(at: 0.04, endsCompact: false).merge, 0.75, accuracy: 1e-9)
        let firstResize = timeline.frame(at: 0.08, endsCompact: false)
        XCTAssertEqual(try XCTUnwrap(firstResize.resize), 0, accuracy: 1e-9)
    }

    func testCollapseRestoresSeparatedControlsOnlyAtTheEnd() throws {
        let timeline = LauncherResizeTimeline(expands: false, startsAtCompactHeight: false, initialMerge: 1)
        let halfway = timeline.frame(at: 0.115, endsCompact: true)
        XCTAssertEqual(try XCTUnwrap(halfway.resize), 0.5, accuracy: 1e-9)
        XCTAssertEqual(halfway.merge, 1)
        XCTAssertEqual(timeline.frame(at: 0.24, endsCompact: true).merge, 0)
        XCTAssertEqual(timeline.frame(at: 0.24, endsCompact: false).merge, 1)
    }
}
