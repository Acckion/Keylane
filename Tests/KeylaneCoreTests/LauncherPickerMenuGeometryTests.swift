import XCTest
@testable import KeylaneCore

final class LauncherPickerMenuGeometryTests: XCTestCase {
    let viewport = CGRect(x: 10, y: 67, width: 740, height: 345)
    func testFullViewportShowsSixRowsInsteadOfTheTriggersTwoRowGap() {
        XCTAssertEqual(LauncherPickerMenuGeometry.visibleRows(in: viewport), 6)
        let frame = LauncherPickerMenuGeometry.frame(trigger: .init(x: 197, y: 245, width: 366, height: 38),
            menu: .init(width: 366, height: 6 * 43 + 66), viewport: viewport)
        XCTAssertEqual(frame.height, 324)
        XCTAssertTrue(viewport.contains(frame))
    }
    func testFieldAnchoredListUsesAvailableAreaWithoutCoveringField() {
        let trigger = CGRect(x: 197, y: 136, width: 366, height: 38)
        let below = LauncherPickerMenuGeometry.adjacentViewport(trigger: trigger, viewport: viewport)
        XCTAssertEqual(below.minY, trigger.maxY + 6)
        let rows = LauncherPickerMenuGeometry.visibleRows(in: below, chromeHeight: 80)
        XCTAssertEqual(rows, 3)
        let frame = LauncherPickerMenuGeometry.frame(trigger: trigger, menu: .init(width: 366, height: CGFloat(43 * rows + 80)), viewport: below)
        XCTAssertEqual(frame.minX, trigger.minX)
        XCTAssertEqual(frame.minY, trigger.maxY + 6)
        XCTAssertFalse(frame.intersects(trigger))
        let low = CGRect(x: 197, y: 350, width: 366, height: 38)
        let above = LauncherPickerMenuGeometry.adjacentViewport(trigger: low, viewport: viewport)
        XCTAssertEqual(above.maxY, low.minY - 6)
    }
    func testSmallMenusStayAdjacentWhenThereIsRoom() {
        let trigger = CGRect(x: 197, y: 135, width: 366, height: 36)
        let frame = LauncherPickerMenuGeometry.frame(trigger: trigger, menu: .init(width: 366, height: 152), viewport: viewport)
        XCTAssertEqual(frame.minY, trigger.maxY + 6)
        let lower = CGRect(x: 197, y: 340, width: 366, height: 36)
        XCTAssertEqual(LauncherPickerMenuGeometry.frame(trigger: lower, menu: .init(width: 366, height: 152), viewport: viewport).maxY, lower.minY - 6)
    }
    func testWideIconMenuAndOversizedContentStayInsideViewport() {
        let frame = LauncherPickerMenuGeometry.frame(trigger: .init(x: 700, y: 180, width: 40, height: 36),
            menu: .init(width: 230, height: 324), viewport: viewport)
        XCTAssertEqual(frame.maxX, viewport.maxX)
        XCTAssertEqual(frame.width, 230)
        XCTAssertTrue(viewport.contains(frame))
        let clipped = LauncherPickerMenuGeometry.frame(trigger: .zero, menu: .init(width: 900, height: 900), viewport: viewport)
        XCTAssertEqual(clipped, viewport)
    }
    func testLargerViewportCapsAtEightAndTinyViewportStillHasOneRow() {
        XCTAssertEqual(LauncherPickerMenuGeometry.visibleRows(in: .init(x: 0, y: 0, width: 700, height: 700)), 8)
        XCTAssertEqual(LauncherPickerMenuGeometry.visibleRows(in: .init(x: 0, y: 0, width: 400, height: 50)), 1)
    }
}
