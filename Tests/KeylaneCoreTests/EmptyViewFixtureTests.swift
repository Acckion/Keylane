import Foundation
import XCTest
import os
@testable import KeylaneCore
final class EmptyViewFixtureTests:XCTestCase {
 func testActualSessionsAndDecodedFrames() throws {
  let env=ProcessInfo.processInfo.environment
  guard let bundle=env["EMPTY_BUNDLE"],let helper=env["EMPTY_HELPER"] else {throw XCTSkip("synthetic fixture required")}
  let source=try String(contentsOfFile:bundle,encoding:.utf8)
  for kind in ["list","grid"] {
   let mailbox=MacOSReviewedViewSession.Mailbox(), frames=OSAllocatedUnfairLock(initialState:[MacOSReviewedViewSession.Detail]())
   var launch=StoreGuestLaunchContext(arguments:["kind":kind,"mode":"normal"]);launch.mode = .view
   try MacOSReviewedViewSession.run(helper:URL(fileURLWithPath:helper),source:source,process:MacOSOwnedHelperProcess(),timeout:.seconds(5),capabilities:["view.render"],launch:launch,mailbox:mailbox,isCurrent:{true},publish:{ frame,revision in
    frames.withLock{$0.append(frame)}
    let event:MacOSReviewedViewSession.Mailbox.Selection
    if revision<2 {let a=try XCTUnwrap(frame.actions.first);let e=MacOSReviewedViewSession.Event.action(a.id);XCTAssertTrue(e.allowed(in:frame));event = .action(e)} else {event = .finish}
    XCTAssertTrue(mailbox.submit(event,revision:revision))
   })
   let result=frames.withLock{$0};XCTAssertEqual(result.count,3)
   XCTAssertEqual(result.map{$0.list?.empty?.title},["Empty 0","Empty 1","Empty 2"])
   XCTAssertEqual(result.map{$0.actions.first?.title},["Create","Clear","Create"])
   XCTAssertEqual(result[0].list?.empty?.description,"Synthetic explanation");XCTAssertEqual(result[0].list?.empty?.icon?.source,"star-16")
   XCTAssertTrue(result.allSatisfy{$0.list?.valid == true && ($0.effects ?? []).isEmpty && ($0.dataRequests ?? []).isEmpty})
   XCTAssertEqual(result[0].list?.rows.count,0);XCTAssertEqual(result[1].list?.rows.first?.title,"Present 1");XCTAssertEqual(result[2].list?.rows.count,0)
   XCTAssertEqual(result[0].list?.grid != nil,kind == "grid")
  }
 }
 func testFilteredEmptyRecoveryAndStaleFrameRejection() throws {
  let env=ProcessInfo.processInfo.environment
  guard let bundle=env["EMPTY_BUNDLE"],let helper=env["EMPTY_HELPER"] else {throw XCTSkip("synthetic fixture required")}
  let source=try String(contentsOfFile:bundle,encoding:.utf8)
  for kind in ["list","grid"] {
   let mailbox=MacOSReviewedViewSession.Mailbox(),frames=OSAllocatedUnfairLock(initialState:[MacOSReviewedViewSession.Detail]())
   var launch=StoreGuestLaunchContext(arguments:["kind":kind,"mode":"filtered"]);launch.mode = .view
   try MacOSReviewedViewSession.run(helper:URL(fileURLWithPath:helper),source:source,process:MacOSOwnedHelperProcess(),timeout:.seconds(5),capabilities:["view.render"],launch:launch,mailbox:mailbox,isCurrent:{true},publish:{frame,revision in
    frames.withLock{$0.append(frame)};let list=try XCTUnwrap(frame.list)
    switch revision {
    case 0:
     XCTAssertEqual(list.matchingSections("").flatMap(\.rows).map(\.id),["a"]);XCTAssertTrue(list.matchingSections("not-a-match").isEmpty)
     XCTAssertEqual(frame.actions.first?.title,"Clear");let e=MacOSReviewedViewSession.Event.listSelect(nil);XCTAssertTrue(e.allowed(in:frame));XCTAssertTrue(mailbox.submit(.action(e),revision:revision))
    case 1:
     XCTAssertNil(list.selectedID);XCTAssertEqual(frame.actions.first?.title,"Create")
     let stale=MacOSReviewedViewSession.Event.action("a-0");XCTAssertFalse(mailbox.submit(.action(stale),revision:0))
     let e=MacOSReviewedViewSession.Event.listSelect("a");XCTAssertTrue(e.allowed(in:frame));XCTAssertTrue(mailbox.submit(.action(e),revision:revision))
    case 2:
     XCTAssertEqual(list.selectedID,"a");XCTAssertEqual(frame.actions.first?.title,"Clear")
     XCTAssertFalse(mailbox.submit(.action(.action("a-0")),revision:1));XCTAssertTrue(mailbox.submit(.finish,revision:revision))
    default:XCTFail("unexpected frame");_ = mailbox.submit(.finish,revision:revision)
    }
   })
   XCTAssertEqual(frames.withLock{$0.count},3)
  }
 }
 func testHiddenLoadingActionsRejectedByActualSession() throws {
  let env=ProcessInfo.processInfo.environment
  guard let bundle=env["EMPTY_BUNDLE"], let helper=env["EMPTY_HELPER"] else {throw XCTSkip("synthetic fixture required")}
  let source=try String(contentsOfFile:bundle,encoding:.utf8)
  for kind in ["list","grid"] { for mode in ["loading", "loading-noroot", "loading-search"] {
   let mailbox=MacOSReviewedViewSession.Mailbox()
   var launch=StoreGuestLaunchContext(arguments:["kind":kind,"mode":mode]); launch.mode = .view
   try MacOSReviewedViewSession.run(helper:URL(fileURLWithPath:helper),source:source,process:MacOSOwnedHelperProcess(),timeout:.seconds(5),capabilities:["view.render"],launch:launch,mailbox:mailbox,isCurrent:{true},publish:{frame,revision in
    XCTAssertEqual(frame.isLoading,true)
    XCTAssertEqual(frame.actions.map(\.title),mode == "loading-noroot" ? [] : ["Root fallback"])
    if mode == "loading-noroot" { XCTAssertFalse(MacOSReviewedViewSession.Event.action("a-0").allowed(in:frame)) }
    XCTAssertTrue((frame.effects ?? []).isEmpty); XCTAssertTrue((frame.dataRequests ?? []).isEmpty)
    XCTAssertTrue(mailbox.submit(.finish,revision:revision))
   })
  }}
 }

}
