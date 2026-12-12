import Foundation
import XCTest
@testable import KeylaneCore
final class ListItemContractTests:XCTestCase {
 func testActualSessionSelectionAndActions() throws {
  let env=ProcessInfo.processInfo.environment
  guard let bundle=env["ITEM_BUNDLE"], let helper=env["ITEM_HELPER"] else {
   throw XCTSkip("Run the list-item fixture to obtain an actual compiled bundle")
  }
  let source=try String(contentsOfFile:bundle,encoding:.utf8)
  let mailbox=MacOSReviewedViewSession.Mailbox()
  var launch=StoreGuestLaunchContext();launch.mode = .view
  var observed=0
  try MacOSReviewedViewSession.run(helper:URL(fileURLWithPath:helper),source:source,process:MacOSOwnedHelperProcess(),timeout:.seconds(8),capabilities:["view.render"],launch:launch,mailbox:mailbox,isCurrent:{true},publish:{frame,revision in
   observed += 1;let list=try XCTUnwrap(frame.list);XCTAssertTrue(list.valid)
   let event:MacOSReviewedViewSession.Mailbox.Selection
   switch revision {
   case 0:
    XCTAssertEqual(list.selectedID,"b");XCTAssertEqual(list.requestedSelection,"b");XCTAssertEqual(frame.actions.first?.title,"Root")
    let row=list.rows[0];XCTAssertEqual(row.title,"Alpha 0");XCTAssertEqual(row.subtitle,"Sub");XCTAssertEqual(row.icon?.source,"star-16")
    if env["EXPECT_CURRENT_ACCESSORIES"] == "1" {
     let accessories=try XCTUnwrap(row.accessories)
     XCTAssertEqual(accessories[1].date?.timeIntervalSince1970,1772668800);XCTAssertNil(accessories[1].text)
     XCTAssertEqual(accessories[2].tag,"Flag");XCTAssertEqual(accessories[2].tagColor,"#112233");XCTAssertEqual(accessories[2].tagDarkColor,"#aabbcc")
     XCTAssertEqual(accessories[3].text,"Both");XCTAssertEqual(accessories[3].color,"#010203");XCTAssertEqual(accessories[3].darkColor,"#040506")
     XCTAssertEqual(accessories[3].date?.timeIntervalSince1970,1772668800);XCTAssertEqual(accessories[3].tagDate?.timeIntervalSince1970,1735776000)
     XCTAssertNil(accessories[3].tag);XCTAssertEqual(accessories[3].tagColor,"#223344");XCTAssertEqual(accessories[3].tagDarkColor,"#556677")
    } else { XCTAssertEqual(row.accessories?[1].text,"2026-03-05T00:00:00.000Z");XCTAssertEqual(row.accessories?[2].darkColor,"#aabbcc") }
    for query in ["needle", "Sub", "needle Sub"] {
     XCTAssertEqual(list.matchingSections(query).flatMap(\.rows).map(\.id),["a"])
    }
    let e=MacOSReviewedViewSession.Event.action(frame.actions[0].id);XCTAssertTrue(e.allowed(in:frame));event = .action(e)
   case 1:
    XCTAssertEqual(list.selectedID,"a");XCTAssertEqual(frame.actions.first?.title,"Row A")
    let e=MacOSReviewedViewSession.Event.action(frame.actions[0].id);XCTAssertTrue(e.allowed(in:frame));event = .action(e)
   case 2:
    XCTAssertEqual(list.rows[0].title,"Alpha 11");let e=MacOSReviewedViewSession.Event.listSelect("b");XCTAssertTrue(e.allowed(in:frame));XCTAssertFalse(MacOSReviewedViewSession.Event.listSelect("missing").allowed(in:frame));event = .action(e)
   case 3:
    XCTAssertEqual(list.selectedID,"b");XCTAssertEqual(list.rows[1].title,"Beta b,a,b");XCTAssertEqual(frame.actions.first?.title,"Root");XCTAssertFalse(mailbox.submit(.action(.action("a-0")),revision:0));event = .finish
   default:XCTFail("unexpected frame");event = .finish
   }
   XCTAssertTrue(mailbox.submit(event,revision:revision))
  })
  XCTAssertEqual(observed,4)
 }
}
