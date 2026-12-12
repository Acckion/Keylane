import Foundation
import XCTest
@testable import KeylaneCore
final class MenuSubmenuProductTests: XCTestCase {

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
