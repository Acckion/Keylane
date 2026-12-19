import Foundation
import XCTest
@testable import KeylaneCore

final class MenuArtworkProductTests: XCTestCase {
    private typealias S = MacOSReviewedViewSession

    func testStatusArtworkBoundsAndLegacyIcon() throws {
        func decode(_ artwork: String) throws -> S.Menu {
            let json = #"{"visible":true,"items":[],"icon":"star","iconArtwork":\#(artwork)}"#
            return try JSONDecoder().decode(S.Menu.self, from: Data(json.utf8))
        }
        let legacy = try decode("null")
        XCTAssertTrue(legacy.valid)
        XCTAssertEqual(legacy.icon, "star")
        XCTAssertNil(legacy.iconArtwork)
        let menu = try decode(#"{"source":"day.png","darkSource":"night.png","fallback":"star"}"#)
        XCTAssertTrue(menu.valid)
        XCTAssertEqual(menu.iconArtwork?.darkSource, "night.png")
        XCTAssertFalse(try decode(#"{"source":""}"#).valid)
        XCTAssertFalse(try decode(#"{"source":"day.png","darkSource":""}"#).valid)
        let long = String(repeating: "界", count: 86)
        XCTAssertFalse(try decode(#"{"source":"day.png","fallback":"\#(long)"}"#).valid)
    }

    func testAlternateArtworkBoundsAndLegacyIcon() throws {
        func decode(_ dark: String) throws -> S.Menu {
            let json = #"""
            {"visible":true,"items":[{"id":"one","kind":"item","title":"One","icon":"star",
              "alternates":[{"id":"alt","kind":"item","title":"Two","enabled":true,
                "iconArtwork":{"source":"day.png","darkSource":"\#(dark)","tintColor":"red"}}]}]}
            """#
            return try JSONDecoder().decode(S.Menu.self, from: Data(json.utf8))
        }
        let menu = try decode("night.png")
        XCTAssertTrue(menu.valid)
        XCTAssertEqual(menu.items.first?.icon, "star")
        XCTAssertNil(menu.items.first?.iconArtwork)
        XCTAssertFalse(menu.contains("one"))
        XCTAssertTrue(menu.contains("alt"))
        XCTAssertFalse(try decode("").valid)
        XCTAssertFalse(try decode(String(repeating: "界", count: 683)).valid)
    }

    func testArtworkProjectionAndActionAuthority() throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["MENU_ARTWORK_BUNDLE"], let helper = env["MENU_ARTWORK_HELPER"] else {
            throw XCTSkip("Supply synthetic fixture")
        }
        let source = try String(contentsOfFile: bundle, encoding: .utf8)
        let mailbox = S.Mailbox()
        var launch = StoreGuestLaunchContext()
        launch.mode = .menuBar
        try S.run(helper: URL(fileURLWithPath: helper), source: source, process: MacOSOwnedHelperProcess(),
                  timeout: .seconds(8), capabilities: ["view.render"], launch: launch, mailbox: mailbox,
                  isCurrent: { true }, publish: { frame, revision in
            XCTAssertEqual(revision, 0)
            XCTAssertTrue((frame.effects ?? []).isEmpty && (frame.dataRequests ?? []).isEmpty)
            let menu = try XCTUnwrap(frame.menu)
            if env["MENU_STATUS_ARTWORK"] == "1" {
                XCTAssertEqual(menu.icon, "/assets/day.png")
                XCTAssertEqual(menu.iconArtwork?.source, "/assets/day.png")
                XCTAssertEqual(menu.iconArtwork?.darkSource, "/assets/night.png")
                XCTAssertEqual(menu.iconArtwork?.fallback, "star")
            }
            let row = try XCTUnwrap(menu.items.first)
            let child = try XCTUnwrap(row.children?.first)
            let alternate = try XCTUnwrap(child.alternates?.first)
            XCTAssertEqual(alternate.iconArtwork?.source, "/assets/day.png")
            XCTAssertTrue(S.Event.menuAction(alternate.id).allowed(in: frame))
            XCTAssertTrue(menu.valid)
            XCTAssertEqual(row.id, "m-0")
            XCTAssertEqual(child.id, "m-0-0")
            XCTAssertEqual(row.iconArtwork?.source, "/assets/day.png")
            XCTAssertEqual(row.iconArtwork?.darkSource, "/assets/night.png")
            XCTAssertEqual(row.iconArtwork?.fallback, "star")
            XCTAssertEqual(row.iconArtwork?.tintColor, "red")
            XCTAssertEqual(row.iconArtwork?.darkTintColor, "blue")
            XCTAssertFalse(S.Event.menuAction(row.id).allowed(in: frame))
            XCTAssertTrue(S.Event.menuAction(child.id).allowed(in: frame))
            XCTAssertTrue(mailbox.submit(.finish, revision: revision))
        })
    }
}
