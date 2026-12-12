import Foundation
import XCTest
@testable import KeylaneCore
final class GridItemCurrentTests:XCTestCase {
 func testActualSession() throws {
  let env=ProcessInfo.processInfo.environment
  guard let bundle=env["GRID_ITEM_BUNDLE"], let helper=env["GRID_ITEM_HELPER"] else {
   throw XCTSkip("Run the Grid.Item fixture to obtain an actual compiled bundle")
  }
  let source=try String(contentsOfFile:bundle,encoding:.utf8),mailbox=MacOSReviewedViewSession.Mailbox()
  var launch=StoreGuestLaunchContext();launch.mode = .view;var count=0
  try MacOSReviewedViewSession.run(helper:URL(fileURLWithPath:helper),source:source,process:MacOSOwnedHelperProcess(),timeout:.seconds(8),capabilities:["view.render"],launch:launch,mailbox:mailbox,isCurrent:{true},publish:{frame,revision in
   count += 1;let list=try XCTUnwrap(frame.list);XCTAssertTrue(list.valid)
   let event:MacOSReviewedViewSession.Mailbox.Selection
   switch revision {
   case 0:
    XCTAssertEqual(list.selectedID,"b");XCTAssertEqual(frame.actions.first?.title,"Run B");XCTAssertEqual(list.grid?.fit,"contain");XCTAssertEqual(list.sections[1].grid?.fit,"fill")
    XCTAssertEqual(list.rows[0].glyph,"☕");XCTAssertEqual(list.rows[1].icon?.source,"star-16");XCTAssertEqual(list.rows[2].icon?.source,"/assets/synthetic.png");XCTAssertEqual(list.rows[2].subtitle,"Sub C")
    XCTAssertFalse(MacOSReviewedViewSession.Event.action("unknown-action").allowed(in:frame))
    XCTAssertEqual(list.rows[1].gridTitle,"Symbol");XCTAssertNil(list.rows[4].gridTitle)
    XCTAssertEqual(list.rows[2].gridTooltip,"Image hint");XCTAssertEqual(list.rows[3].gridTooltip,"Swatch hint")
    XCTAssertEqual(list.rows[3].color,"#112233");XCTAssertEqual(list.rows[3].darkColor,"#aabbcc")
    XCTAssertEqual(list.rows[5].icon?.source,"/assets/light.png");XCTAssertEqual(list.rows[5].icon?.darkSource,"/assets/dark.png")
    XCTAssertEqual(list.rows[5].icon?.tintColor,"#111111");XCTAssertEqual(list.rows[5].icon?.darkTintColor,"#eeeeee")
    event = .action(.action(frame.actions[0].id))
   case 1: XCTAssertEqual(list.rows[0].title,"Glyph 1");event = .action(.listSelect("c"))
   case 2: XCTAssertEqual(list.selectedID,"c");XCTAssertEqual(frame.actions.first?.title,"Run Root");XCTAssertFalse(MacOSReviewedViewSession.Event.listSelect("bad").allowed(in:frame));event = .action(.action(frame.actions[0].id))
   case 3: XCTAssertEqual(list.rows[0].title,"Glyph 2");XCTAssertFalse(mailbox.submit(.action(.action("a-0")),revision:0));event = .finish
   default:XCTFail("unexpected");event = .finish
   }
   if case .action(let action)=event {XCTAssertTrue(action.allowed(in:frame))}
   XCTAssertTrue(mailbox.submit(event,revision:revision))
  })
  XCTAssertEqual(count,4)
 }
}
