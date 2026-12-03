import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSReviewedWindowTests: XCTestCase {
    func testProjectionContainsOnlyReadOnlyOpaqueWindowData() throws {
        let id = UUID()
        let projection = try XCTUnwrap(MacOSReviewedWindow(id: id, active: true,
            application: .init(name: "Synthetic Editor", bundleID: "fixture.editor"),
            frame: CGRect(x: -240, y: -20, width: 600, height: 400), fullScreen: false))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(projection)) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["id", "active", "application", "bounds", "positionable", "resizable", "fullScreenSettable"])
        XCTAssertEqual(fields["id"] as? String, id.uuidString)
        XCTAssertEqual(fields["positionable"] as? Bool, false)
        XCTAssertEqual(fields["resizable"] as? Bool, false)
        XCTAssertEqual(fields["fullScreenSettable"] as? Bool, false)
        let bounds = try XCTUnwrap(fields["bounds"] as? [String: [String: Double]])
        XCTAssertEqual(bounds["position"], ["x": -240, "y": -20])
        XCTAssertEqual(bounds["size"], ["width": 600, "height": 400])
    }

    func testFullscreenAndMalformedBounds() throws {
        let app = MacOSReviewedWindow.Application(name: "Editor", bundleID: nil)
        let projection = try XCTUnwrap(MacOSReviewedWindow(id: UUID(), active: false, application: app,
            frame: CGRect(x: 0, y: 0, width: 600, height: 400), fullScreen: true))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(projection)) as? [String: Any])
        XCTAssertEqual(fields["bounds"] as? String, "fullscreen")
        XCTAssertNil(MacOSReviewedWindow(id: UUID(), active: false, application: app, frame: .null, fullScreen: false))
        XCTAssertNil(MacOSReviewedWindow(id: UUID(), active: false, application: app,
            frame: CGRect(x: 0, y: 0, width: -1, height: 1), fullScreen: false))
    }

    func testVisibleGeometryRejectsAmbiguousAndOffscreenWindows() {
        let visible = CGRect(x: -240, y: 80, width: 600, height: 400)
        let unrelated = CGRect(x: 1000, y: 80, width: 600, height: 400)
        let close = visible.offsetBy(dx: 1, dy: 0)
        XCTAssertEqual(MacOSReviewedWindow.uniquelyVisibleIndices(candidates: [unrelated, close], onScreen: [visible]), [1])
        XCTAssertTrue(MacOSReviewedWindow.uniquelyVisibleIndices(candidates: [close, visible], onScreen: [visible]).isEmpty)
        XCTAssertTrue(MacOSReviewedWindow.uniquelyVisibleIndices(candidates: [visible], onScreen: [close, visible]).isEmpty)
    }

    func testWindowQueriesHaveIndependentReadGrantsAndRejectATargetParameter() {
        typealias Desktop = MacOSReviewedDesktopAction.Interaction
        XCTAssertEqual(Desktop(method: "query", payload: "activeWindow")?.capability, "desktop.windows.active.read")
        XCTAssertEqual(Desktop(method: "query", payload: "visibleWindows")?.capability, "desktop.windows.visible.read")
        XCTAssertNil(Desktop(method: "query", payload: "activeWindow:42"))
        XCTAssertNil(Desktop(method: "query", payload: "visibleWindows:/selection/00000000-0000-0000-0000-000000000001"))
    }
}
