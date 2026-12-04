import XCTest
import Observation
import Synchronization
@testable import KeylaneCore

final class LauncherResizeTimelineTests: XCTestCase {
    func testReverseRequestDiscardsOldTickBeforeCoalescedUpdate() {
        let expanding = LauncherResizeIntent(compact: false, scale: 1)
        let collapsing = LauncherResizeIntent(compact: true, scale: 1)
        // A nonempty query edited to another nonempty query keeps the same target.
        XCTAssertEqual(expanding.disposition(latest: expanding, ownsCallback: true), .proceed)
        // A clear request changes the target before the debounced update has swapped the callback.
        XCTAssertEqual(expanding.disposition(latest: collapsing, ownsCallback: true), .retarget)
        // The same gate also protects a change to the AppKit viewport scale.
        XCTAssertEqual(expanding.disposition(latest: .init(compact: false, scale: 0.9),
                                              ownsCallback: true), .retarget)
    }

    func testReturningOldCallCannotFinishReplacementEvenWithIdenticalTarget() {
        let target = LauncherResizeIntent(compact: false, scale: 1)
        let changed = LauncherResizeIntent(compact: true, scale: 1)
        XCTAssertEqual(target.disposition(latest: target, ownsCallback: false), .superseded)
        XCTAssertEqual(target.disposition(latest: changed, ownsCallback: false), .superseded)
        XCTAssertEqual(changed.disposition(latest: changed, ownsCallback: true), .proceed)
    }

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
