import Foundation
import XCTest
import os
@testable import KeylaneCore

final class ActionSubmenuLifecycleTests: XCTestCase {
    func testSubmenuEventsAuthorizeOnlyCurrentSubmenuWithCallback() throws {
        typealias View = MacOSReviewedViewSession
        let data = Data(#"{"pageID":1,"markdown":"","actions":[{"id":"open","title":"Open","style":"regular","opensSubmenu":true,"children":[]},{"id":"loading","title":"Loading","style":"regular","isLoading":true,"children":[]},{"id":"leaf","title":"Leaf","style":"regular"}]}"#.utf8)
        let snapshot = try JSONDecoder().decode(View.Detail.self, from: data)
        var ids = Set<String>()
        XCTAssertTrue(snapshot.actions.allSatisfy { $0.collectIDs(&ids) })
        XCTAssertTrue(View.Event.submenuOpen("open").allowed(in: snapshot))
        for name in ["leaf", "loading", "unknown"] { XCTAssertFalse(View.Event.submenuOpen(name).allowed(in: snapshot)) }
        XCTAssertFalse(View.Event.action("open").allowed(in: snapshot))
        let modal = Data(#"{"markdown":"","confirmation":{"title":"Confirmation","acceptTitle":"OK"},"actions":[{"id":"open","title":"Open","style":"regular","opensSubmenu":true,"children":[]}]}"#.utf8)
        XCTAssertFalse(View.Event.submenuOpen("open").allowed(in: try JSONDecoder().decode(View.Detail.self, from: modal)))
    }

    func testActualSubmenuOpenSessionUpdatesLoadingWithoutLeafEffects() throws {
        typealias View = MacOSReviewedViewSession
        let env = ProcessInfo.processInfo.environment
        guard let path = env["SUBMENU_BUNDLE"], let runner = env["SUBMENU_HELPER"] else {
            throw XCTSkip("Supply synthetic submenu bundle and isolated helper")
        }
        let source = try String(contentsOfFile: path, encoding: .utf8)
        var launch = StoreGuestLaunchContext()
        launch.mode = .view
        let mailbox = View.Mailbox()
        let frames = OSAllocatedUnfairLock(initialState: [View.Detail]())
        try View.run(helper: URL(fileURLWithPath: runner), source: source, process: MacOSOwnedHelperProcess(),
            timeout: .seconds(7), capabilities: ["view.render"], launch: launch, mailbox: mailbox, isCurrent: { true },
            publish: { detail, revision in
                frames.withLock { $0.append(detail) }
                let first = try XCTUnwrap(detail.actions.first)
                let event: View.Event
                switch revision {
                case 0: event = .submenuOpen(first.id)
                case 1: event = .search(first.id, query: "ready")
                case 2: event = .action(try XCTUnwrap(first.children?.first?.id))
                case 3: event = .submenuOpen(try XCTUnwrap(detail.actions.last?.id))
                default:
                    XCTAssertTrue(mailbox.submit(.finish, revision: revision))
                    return
                }
                XCTAssertTrue(event.allowed(in: detail))
                XCTAssertTrue(mailbox.submit(.action(event), revision: revision))
            })
        let actual = frames.withLock { $0 }
        XCTAssertEqual(actual.map(\.markdown), ["opens:0;actions:0;load:false", "opens:1;actions:0;load:true",
            "opens:1;actions:0;load:false", "opens:1;actions:1;load:false", "opens:2;actions:1;load:false"])
        XCTAssertTrue(actual.allSatisfy { ($0.effects ?? []).isEmpty && ($0.dataRequests ?? []).isEmpty })
    }
}
