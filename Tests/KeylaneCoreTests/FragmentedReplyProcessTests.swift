import Foundation
import XCTest
import os
import KeylaneBootstrapWire
@testable import KeylaneCore

final class FragmentedReplyProcessTests: XCTestCase {
 private func ticket(_ lease:OSAllocatedUnfairLock<Bool>)->StoreGuestRunTicket {
  let installation=StoreRuntimeBridge.Installation(id:UUID().uuidString,generation:1)
  let provenance=StoreRuntimeBridge.Provenance(installation:installation,entry:"src/test.js",projectDigest:String(repeating:"a",count:64),runtimeDigest:String(repeating:"b",count:64))
  let receipt=StoreRuntimeBridge.Receipt(provenance:provenance,artifactDigest:String(repeating:"c",count:64))
  let ticket=StoreGuestRunTicket(id:UUID(),profileID:UUID(),installation:installation,receipt:receipt,commandID:"synthetic",capabilities:[MacOSNoViewCapabilities.timers],launchContext:.init(),macOSLease:lease,liveLease:{lease.withLock{$0}})
  XCTAssertTrue(ticket.consumeForStart());return ticket
 }
 func testRealLeaseAndSyntheticChild() throws {
  guard let path=ProcessInfo.processInfo.environment["FRAGMENT_SYNTHETIC_HELPER"] else {throw XCTSkip("synthetic child required")}
  let session=UUID(),lease=OSAllocatedUnfairLock(initialState:true),t=ticket(lease),body=Data(repeating:9,count:65_536)
  var sender=try FragmentedReply.Sender(session:session,id:1,body:body);let first=try XCTUnwrap(sender.next());var output=""
  let duplex=MacOSOwnedHelperProcess.Duplex(ticket:t,capability:MacOSNoViewCapabilities.timers,receive:{bytes in output=String(decoding:bytes,as:UTF8.self);return .finish},poll:{sender.next().map{.send($0)} ?? .wait})
  _ = try MacOSOwnedHelperProcess().run(helper:URL(fileURLWithPath:path),input:first,timeout:.seconds(5),outputLimit:4096,frameInputLimit:512,arguments:[session.uuidString,"1"],duplex:duplex)
  XCTAssertEqual(output,"complete 65536\n")
 }
 func testRevokedMidTransferNeverCommits() throws {
  guard let path=ProcessInfo.processInfo.environment["FRAGMENT_SYNTHETIC_HELPER"] else {throw XCTSkip("synthetic child required")}
  let session=UUID(),lease=OSAllocatedUnfairLock(initialState:true),t=ticket(lease)
  var sender=try FragmentedReply.Sender(session:session,id:1,body:Data(repeating:9,count:20_000));let first=try XCTUnwrap(sender.next());var count=0,output=0
  let duplex=MacOSOwnedHelperProcess.Duplex(ticket:t,capability:MacOSNoViewCapabilities.timers,receive:{_ in output += 1;return .finish},poll:{guard let frame=sender.next() else{return .wait};count += 1;if count==4 {lease.withLock{$0=false}};return .send(frame)})
  XCTAssertThrowsError(try MacOSOwnedHelperProcess().run(helper:URL(fileURLWithPath:path),input:first,timeout:.seconds(5),outputLimit:4096,frameInputLimit:512,arguments:[session.uuidString,"1"],duplex:duplex))
  XCTAssertEqual(count,4);XCTAssertEqual(output,0)
 }
}
