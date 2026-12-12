import Foundation
import XCTest
@testable import KeylaneCore
final class MenuSectionProductTests: XCTestCase {
 func testSyntheticMenuSessionAndActionGate() throws {
  let env=ProcessInfo.processInfo.environment
  guard let bundle=env["MENU_SECTION_BUNDLE"],let helper=env["MENU_SECTION_HELPER"] else {throw XCTSkip("Supply synthetic fixture")}
  typealias S=MacOSReviewedViewSession
  let source=try String(contentsOfFile:bundle,encoding:.utf8),mailbox=S.Mailbox()
  var launch=StoreGuestLaunchContext();launch.mode = .menuBar
  try S.run(helper:URL(fileURLWithPath:helper),source:source,process:MacOSOwnedHelperProcess(),timeout:.seconds(8),capabilities:["view.render"],launch:launch,mailbox:mailbox,isCurrent:{true},publish:{frame,revision in
   XCTAssertTrue((frame.effects ?? []).isEmpty && (frame.dataRequests ?? []).isEmpty)
   let menu=try XCTUnwrap(frame.menu);XCTAssertTrue(menu.valid)
   if revision==1 {XCTAssertEqual(menu.title,"synthetic-1");XCTAssertTrue(mailbox.submit(.finish,revision:revision));return}
   XCTAssertEqual(revision,0);XCTAssertEqual(menu.items.map(\.kind),[.item,.section,.section,.separator,.section,.section,.item,.submenu])
   XCTAssertNil(menu.items[1].title);XCTAssertEqual(menu.items[2].title,"Empty");XCTAssertTrue(menu.items[2].children!.isEmpty)
   let section=menu.items[1], separator=menu.items[3], child=try XCTUnwrap(section.children?.first)
   XCTAssertFalse(S.Event.menuAction(section.id).allowed(in:frame));XCTAssertFalse(S.Event.menuAction(separator.id).allowed(in:frame))
   let event=S.Event.menuAction(child.id);XCTAssertTrue(event.allowed(in:frame));XCTAssertTrue(mailbox.submit(.action(event),revision:revision))
  })
 }
}
