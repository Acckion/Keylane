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
    func testWindowMutationValidationAndPartialGeometry() throws {
        typealias Interaction = MacOSReviewedDesktopAction.Interaction
        let id = "00000000-0000-0000-0000-000000000001"
        func decode(_ bounds: String, extra: String = "") -> Interaction? {
            .init(method: "setWindowBounds", payload: "{\"id\":\"\(id)\",\"bounds\":\(bounds)\(extra)}")
        }
        let valid = try XCTUnwrap(decode(#"{"position":{"x":-100},"size":{"height":300}}"#))
        guard case .setWindowBounds(let change) = valid, case .geometry(let patch) = change.bounds else {
            return XCTFail("Unexpected desktop protocol")
        }
        XCTAssertEqual(valid.capability, "desktop.windows.write")
        let display = CGRect(x: -500, y: 0, width: 1000, height: 1000)
        let original = CGRect(x: 80, y: 40, width: 450, height: 600)
        XCTAssertEqual(patch.applying(to: original, displays: [display]), CGRect(x: -100, y: 40, width: 450, height: 300))
        XCTAssertNil(patch.applying(to: original, displays: [CGRect(x: 1000, y: 0, width: 1000, height: 1000)]))
        XCTAssertNotNil(decode(#""fullscreen""#))
        XCTAssertNil(decode(#"{}"#))
        XCTAssertNil(decode(#"{"size":{"width":0}}"#))
        XCTAssertNil(decode(#"{"position":{"x":500000}}"#))
        XCTAssertNil(decode(#""fullscreen""#, extra: #","desktopId":"foreign""#))
    }
    func testDisablingTheHostInvalidatesQueuedLeasesEvenAfterReenable() throws {
        let authorization = MacOSReviewedWindowHostAuthorization()
        XCTAssertNil(authorization.lease())
        authorization.setEnabled(true)
        let old = try XCTUnwrap(authorization.lease())
        XCTAssertTrue(old())
        authorization.setEnabled(false)
        XCTAssertFalse(old())
        authorization.setEnabled(true)
        XCTAssertFalse(old())
        XCTAssertTrue(try XCTUnwrap(authorization.lease())())
    }
}
