import XCTest
import Observation
import Synchronization
@testable import KeylaneCore

final class LauncherResizeTimelineTests: XCTestCase {
    func testOnlyLayoutThresholdsInvalidateTheLauncherStructure() {
        let resize = LauncherResizePresentation(height: 61, compactHeight: 61, footerHeight: 113)
        let structureChanges = Mutex(0)
        let mergeChanges = Mutex(0)
        let heightChanges = Mutex(0)
        func observeStructure() {
            withObservationTracking {
                _ = resize.isCompactSurface
                _ = resize.showsFooter
            } onChange: {
                structureChanges.withLock { $0 += 1 }
            }
        }
        observeStructure()
        withObservationTracking {
            _ = resize.merge
        } onChange: {
            mergeChanges.withLock { $0 += 1 }
        }
        withObservationTracking {
            _ = resize.height
        } onChange: {
            heightChanges.withLock { $0 += 1 }
        }

        for step in 0...120 { resize.update(height: 61, merge: CGFloat(step) / 120) }
        XCTAssertEqual(mergeChanges.withLock { $0 }, 1)
        XCTAssertEqual(heightChanges.withLock { $0 }, 0)
        XCTAssertEqual(structureChanges.withLock { $0 }, 0)
        resize.update(height: 62, merge: 1)
        XCTAssertEqual(heightChanges.withLock { $0 }, 1)
        XCTAssertEqual(structureChanges.withLock { $0 }, 1)
        observeStructure()
        for height in 63...112 { resize.update(height: CGFloat(height), merge: 1) }
        XCTAssertEqual(structureChanges.withLock { $0 }, 1)
        resize.update(height: 113, merge: 1)
        XCTAssertEqual(structureChanges.withLock { $0 }, 2)
        observeStructure()
        for height in 114...470 { resize.update(height: CGFloat(height), merge: 1) }
        XCTAssertEqual(structureChanges.withLock { $0 }, 2)
        resize.update(height: 112, merge: 1)
        XCTAssertEqual(structureChanges.withLock { $0 }, 3)
        observeStructure()
        resize.update(height: 61, merge: 0)
        XCTAssertEqual(structureChanges.withLock { $0 }, 4)
    }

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
