import Foundation
import XCTest
@testable import KeylaneCore

final class PasswordProductTests: XCTestCase {
 func testPasswordSubmitAndSnapshotBoundaryThroughActualSession() throws {
  let env=ProcessInfo.processInfo.environment
  guard let bundle=env["PASSWORD_BUNDLE"],let helper=env["PASSWORD_HELPER"] else {throw XCTSkip("Supply synthetic fixture")}
  typealias View=MacOSReviewedViewSession
  let source=try String(contentsOfFile:bundle,encoding:.utf8), mailbox=View.Mailbox()
  var launch=StoreGuestLaunchContext();launch.mode = .view
  try View.run(helper:URL(fileURLWithPath:helper),source:source,process:MacOSOwnedHelperProcess(),timeout:.seconds(8),capabilities:["view.render"],launch:launch,mailbox:mailbox,isCurrent:{true},publish:{frame,revision in
   XCTAssertTrue((frame.effects ?? []).isEmpty && (frame.dataRequests ?? []).isEmpty)
   if revision==1 {XCTAssertEqual(frame.markdown,"accepted");XCTAssertTrue(mailbox.submit(.finish,revision:revision));return}
   XCTAssertEqual(revision,0)
   let field=try XCTUnwrap(frame.form?.fields.first);XCTAssertEqual(field.kind,.password);XCTAssertNil(field.value)
   let payload:View.FieldValue = .text("TEST-PASS-ONLY")
   XCTAssertFalse(View.Event.formEdit("secret",value:payload).allowed(in:frame))
   XCTAssertFalse(View.Event.formEdit("secret",value:payload,blur:true).allowed(in:frame))
   XCTAssertFalse(View.Event.formFocus("secret",value:payload).allowed(in:frame))
   let action=try XCTUnwrap(frame.actions.first).id
   XCTAssertFalse(View.Event.formSubmit(action,values:["secret":.text(String(repeating:"x",count:1025))]).allowed(in:frame))
   XCTAssertFalse(View.Event.formSubmit(action,values:["secret":.toggle(true)]).allowed(in:frame))
   let event=View.Event.formSubmit(action,values:["secret":payload]);XCTAssertTrue(event.allowed(in:frame));XCTAssertTrue(mailbox.submit(.action(event),revision:revision))
  })
 }
}
