import Foundation
import XCTest
@testable import KeylaneCore
final class MenuSubmenuProductTests: XCTestCase {

    func testMenuSessionLifetimeRemainsBounded() {
        var launch = StoreGuestLaunchContext()
        launch.mode = .menuBar
        XCTAssertEqual(MacOSRestrictedNoViewDriver.viewSessionTimeout(launch), .seconds(12))
        launch.isLocalTrialCommand = true
        XCTAssertEqual(MacOSRestrictedNoViewDriver.viewSessionTimeout(launch), .seconds(180))
        launch.mode = .view
        launch.isLocalTrialCommand = false
        XCTAssertEqual(MacOSRestrictedNoViewDriver.viewSessionTimeout(launch), .seconds(180))
    }

    func testSustainedMenuInteractionsRejectStaleAndDuplicateClicks() throws {
        typealias Session = MacOSReviewedViewSession
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["MENU_SUBMENU_BUNDLE"], let helper = env["MENU_SUBMENU_HELPER"] else {
            throw XCTSkip("Supply synthetic fixture")
        }
        let seconds = try XCTUnwrap(Int(env["MENU_SUBMENU_DURATION_SECONDS"] ?? "0"))
        guard (0...150).contains(seconds) else { return XCTFail("Expected 0...150 seconds") }
        let source = try String(contentsOfFile: bundle, encoding: .utf8)
        let mailbox = Session.Mailbox()
        var launch = StoreGuestLaunchContext()
        launch.mode = .menuBar
        launch.isLocalTrialCommand = true
        launch.invocation = .init(type: .background)
        let clicks = 12
        var started: ContinuousClock.Instant?
        var frames = 0
        var hits = 0
        var kind = "none"
        var lastID = ""
        try Session.run(helper: URL(fileURLWithPath: helper), source: source, process: MacOSOwnedHelperProcess(),
                        timeout: MacOSRestrictedNoViewDriver.viewSessionTimeout(launch),
                        capabilities: ["view.render"], launch: launch, mailbox: mailbox,
                        isCurrent: { true }, canAdvance: { revision in
            // Pace live frames without blocking the supervisor or its cancellation checks.
            guard let started else { return false }
            if revision == clicks { return true }
            let due = Duration.milliseconds(seconds * 1000 * (revision + 1) / clicks)
            guard started.duration(to: .now) >= due else { return false }
            let right = !revision.isMultiple(of: 2)
            XCTAssertTrue(mailbox.submitMenuClick(lastID, rightClick: right, revision: revision))
            XCTAssertFalse(mailbox.submitMenuClick(lastID, rightClick: !right, revision: revision))
            return true
        }, publish: { frame, revision in
            if started == nil { started = .now }
            XCTAssertEqual(revision, frames)
            frames += 1
            let menu = try XCTUnwrap(frame.menu)
            XCTAssertTrue(menu.valid && (frame.effects ?? []).isEmpty && (frame.dataRequests ?? []).isEmpty)
            XCTAssertEqual(menu.title, "synthetic-\(hits)-\(kind)")
            if revision > 0 {
                XCTAssertFalse(mailbox.submitMenuClick(lastID, rightClick: true, revision: revision - 1))
                XCTAssertFalse(mailbox.submit(.finish, revision: revision - 1))
            }
            if revision == clicks {
                XCTAssertTrue(mailbox.submit(.finish, revision: revision))
                XCTAssertFalse(mailbox.submitMenuClick(lastID, rightClick: false, revision: revision))
                return
            }
            let children = try XCTUnwrap(menu.items.first?.children)
            let primary = try XCTUnwrap(children.first)
            let right = !revision.isMultiple(of: 2)
            switch revision % 3 {
            case 0: lastID = primary.id; hits += 1
            case 1: lastID = try XCTUnwrap(primary.alternates?.first?.id); hits += 10
            default: lastID = try XCTUnwrap(children.last?.children?.first?.id); hits += 1000
            }
            kind = right ? "right-click" : "left-click"
            XCTAssertFalse(mailbox.submitMenuClick(lastID, rightClick: right, revision: revision + 1))
        })
        XCTAssertEqual(frames, clicks + 1)
        XCTAssertEqual(hits, 4044)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(started).duration(to: .now), .seconds(seconds))
        XCTAssertFalse(mailbox.submitMenuClick(lastID, rightClick: true, revision: clicks))
    }

    func testBackgroundMenuClickRequiresMatchingRevisionAndSafeGrants() throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["MENU_SUBMENU_BUNDLE"], let helper = env["MENU_SUBMENU_HELPER"] else {
            throw XCTSkip("Supply synthetic fixture")
        }
        typealias S = MacOSReviewedViewSession
        let source = try String(contentsOfFile: bundle, encoding: .utf8)
        for restricted in [false, true] {
            let mailbox = S.Mailbox()
            var launch = StoreGuestLaunchContext()
            launch.mode = .menuBar
            launch.invocation = .init(type: .background)
            let grants: Set<String> = restricted ? ["view.render", "preferences.open"] : ["view.render"]
            try S.run(helper: URL(fileURLWithPath: helper), source: source, process: MacOSOwnedHelperProcess(),
                      timeout: .seconds(8), capabilities: grants, launch: launch, mailbox: mailbox,
                      isCurrent: { true }, publish: { frame, revision in
                let id = try XCTUnwrap(frame.menu?.items.first?.children?.first?.id)
                if revision == 0 {
                    XCTAssertFalse(mailbox.submitMenuClick(id, rightClick: true, revision: 1))
                    XCTAssertEqual(mailbox.submitMenuClick(id, rightClick: true, revision: 0), !restricted)
                    if !restricted {
                        XCTAssertFalse(mailbox.submitMenuClick(id, rightClick: true, revision: 0))
                        return
                    }
                } else {
                    XCTAssertFalse(restricted)
                    XCTAssertEqual(revision, 1)
                    XCTAssertEqual(frame.menu?.title, "synthetic-1-right-click")
                }
                XCTAssertTrue(mailbox.submit(.finish, revision: revision))
            })
        }
    }

 func testSyntheticNestedMenuAndAlternateActionGate() throws {
  let env=ProcessInfo.processInfo.environment
  guard let bundle=env["MENU_SUBMENU_BUNDLE"],let helper=env["MENU_SUBMENU_HELPER"] else {throw XCTSkip("Supply synthetic fixture")}
  typealias S=MacOSReviewedViewSession
  let source=try String(contentsOfFile:bundle,encoding:.utf8),mailbox=S.Mailbox()
  var launch=StoreGuestLaunchContext();launch.mode = .menuBar
  try S.run(helper:URL(fileURLWithPath:helper),source:source,process:MacOSOwnedHelperProcess(),timeout:.seconds(8),capabilities:["view.render"],launch:launch,mailbox:mailbox,isCurrent:{true},publish:{frame,revision in
   XCTAssertTrue((frame.effects ?? []).isEmpty && (frame.dataRequests ?? []).isEmpty)
   let menu=try XCTUnwrap(frame.menu);XCTAssertTrue(menu.valid)
   if revision==2 {XCTAssertEqual(menu.title,"synthetic-1010-right-click");XCTAssertTrue(mailbox.submit(.finish,revision:revision));return}
   let outer=menu.items[0],children=try XCTUnwrap(outer.children),primary=children[0],alternate=try XCTUnwrap(primary.alternates?.first),disabled=children[1],inner=children[2],deep=try XCTUnwrap(inner.children?.first)
   XCTAssertEqual(menu.items[1].children?.count,0);XCTAssertFalse(S.Event.menuAction(outer.id).allowed(in:frame));XCTAssertFalse(S.Event.menuAction(disabled.id).allowed(in:frame));XCTAssertFalse(S.Event.menuAction(menu.items[1].id).allowed(in:frame))
   let event:S.Event
   if revision==0 {event = .menuAction(alternate.id)}
   else {XCTAssertEqual(menu.title,"synthetic-10-left-click");event = .menuAction(deep.id,rightClick:true)}
   XCTAssertTrue(event.allowed(in:frame));XCTAssertTrue(mailbox.submit(.action(event),revision:revision))
  })
 }
}
