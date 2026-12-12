import Foundation
import XCTest
import os
@testable import KeylaneCore
final class NavigationSessionFixtureTests: XCTestCase {
 func testNavigationRealHostSession() throws {
  let env = ProcessInfo.processInfo.environment
  guard let bundle = env["NAVIGATION_BUNDLE"], let runner = env["NAVIGATION_HELPER"] else {
   throw XCTSkip("Supply the offline navigation bundle and isolated helper")
  }
  let source = try String(contentsOfFile: bundle, encoding: .utf8)
  let helper = URL(fileURLWithPath: runner)
  let mailbox=MacOSReviewedViewSession.Mailbox(), observed=OSAllocatedUnfairLock(initialState:[String]())
  var launch=StoreGuestLaunchContext();launch.mode = .view
  try MacOSReviewedViewSession.run(helper:helper,source:source,process:MacOSOwnedHelperProcess(),timeout:.seconds(6),capabilities:["view.render"],launch:launch,mailbox:mailbox,isCurrent:{true},publish:{detail,revision in
   observed.withLock { $0.append(detail.markdown) }
   let plan=["Pop","Increment","Push","Increment","Push","Pop","BACK","Pop","Push action","Pop"]
   if revision >= plan.count { XCTAssertTrue(mailbox.submit(.finish,revision:revision));return }
   if plan[revision] == "BACK" {XCTAssertTrue(MacOSReviewedViewSession.Event.back.allowed(in:detail));XCTAssertTrue(mailbox.submit(.action(.back),revision:revision));return}
   let action=try XCTUnwrap(detail.actions.first { $0.title == plan[revision] })
   XCTAssertTrue(MacOSReviewedViewSession.Event.action(action.id).allowed(in:detail))
   XCTAssertTrue(mailbox.submit(.action(.action(action.id)),revision:revision))
  })
  XCTAssertEqual(observed.withLock{$0},["page:0;state:0;popped:","page:0;state:0;popped:","page:0;state:1;popped:","page:1;state:0;popped:","page:1;state:1;popped:","page:2;state:0;popped:","page:1;state:1;popped:2","page:0;state:1;popped:1","page:0;state:1;popped:1","page:1;state:0;popped:","page:0;state:11;popped:1,99"])
 }
}
