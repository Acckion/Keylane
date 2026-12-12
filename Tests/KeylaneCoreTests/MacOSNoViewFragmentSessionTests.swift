import Foundation
import Darwin
import XCTest
import os
import Network
import KeylaneBootstrapWire
@testable import KeylaneCore

final class MacOSNoViewFragmentSessionTests: XCTestCase {
 private func ticket(_ lease: OSAllocatedUnfairLock<Bool>) -> StoreGuestRunTicket {
  let installation=StoreRuntimeBridge.Installation(id:UUID().uuidString,generation:1)
  let provenance=StoreRuntimeBridge.Provenance(installation:installation,entry:"src/test.js",projectDigest:String(repeating:"a",count:64),runtimeDigest:String(repeating:"b",count:64))
  let receipt=StoreRuntimeBridge.Receipt(provenance:provenance,artifactDigest:String(repeating:"c",count:64))
  let t=StoreGuestRunTicket(id:UUID(),profileID:UUID(),installation:installation,receipt:receipt,commandID:"synthetic",capabilities:[MacOSNoViewCapabilities.timers,MacOSReviewedHTTP.capability],launchContext:.init(),macOSLease:lease,liveLease:{lease.withLock{$0}});XCTAssertTrue(t.consumeForStart());return t
 }
 func testFragmentThenLegacySingleFrameUsingActualHelper() throws {
  guard let path=ProcessInfo.processInfo.environment["GUEST_PUMP_DEBUG_HELPER"] else{throw XCTSkip("debug helper required")}
  let session=UUID(),lease=OSAllocatedUnfairLock(initialState:true),t=ticket(lease)
  let source = #"""
  globalThis.__keylaneCommandExports={default:async()=>{
    const a=await keylane.syntheticRead('large').promise;if(a.length!==5000||a[0]!=='x')throw Error('large');
    const b=await keylane.syntheticRead('small').promise;if(b!=='ok')throw Error('small');
  }};
  """#
  let bootstrap=try JSONSerialization.data(withJSONObject:["source":source,"preferences":[:],"toast":false,"clipboard":false,"duplexSession":session.uuidString])
  var completions=[MacOSNoViewDuplexSession.Completion](),events=[MacOSNoViewDuplexHost.Event](),stops=0
  try MacOSNoViewDuplexSession.run(helper:URL(fileURLWithPath:path),bootstrap:Data(),session:session,ticket:t,capability:MacOSNoViewCapabilities.timers,process:.init(),timeout:.seconds(5),arguments:["--reviewed-no-view-synthetic-duplex"],bootstrapPayload:bootstrap,fragmentReplies:true,onEvent:{event in
   events.append(event);if case .request(let id,let body)=event {let proof=t.beginBufferedHTTP(request:id,http:.init(url:"https://example.invalid",method:"GET",headers:[:]))!;completions.append(.init(id:id,payload:Data((String(decoding:body,as:UTF8.self)=="large" ? String(repeating:"x",count:5000):"ok").utf8),proof:proof))}
  },pollCompletion:{completions.isEmpty ? nil : completions.removeFirst()},onStop:{stops += 1})
  XCTAssertEqual(events,[.request(id:1,payload:Data("large".utf8)),.request(id:2,payload:Data("small".utf8)),.finish]);XCTAssertEqual(stops,1)
 }
 func testRealDebugBrokerLargeAndSmallReplies() throws {
  guard let path=ProcessInfo.processInfo.environment["GUEST_PUMP_DEBUG_HELPER"] else{throw XCTSkip("debug helper required")}
  let lease=OSAllocatedUnfairLock(initialState:true),installation=StoreRuntimeBridge.Installation(id:UUID().uuidString,generation:1)
  let prov=StoreRuntimeBridge.Provenance(installation:installation,entry:"src/test.js",projectDigest:String(repeating:"a",count:64),runtimeDigest:String(repeating:"b",count:64))
  let receipt=StoreRuntimeBridge.Receipt(provenance:prov,artifactDigest:String(repeating:"c",count:64))
  let t=StoreGuestRunTicket(id:UUID(),profileID:UUID(),installation:installation,receipt:receipt,commandID:"synthetic",capabilities:[MacOSReviewedHTTP.capability],launchContext:.init(),macOSLease:lease,liveLease:{lease.withLock{$0}});XCTAssertTrue(t.consumeForStart())
  let ip=try XCTUnwrap(IPv4Address("93.184.216.34")), calls=OSAllocatedUnfairLock(initialState:[String]())
  let transport=MacOSReviewedHTTP(hosts:["example.com"],resolve:{_ in [ip]},exchange:{dest,_,_ in
    calls.withLock{$0.append(dest.target)};let body=dest.target=="/large" ? String(repeating:"x",count:32_768) : "ok"
    return Data(("HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\n\r\n"+body).utf8)
  },openStream:{_,_,_ in throw MacOSReviewedHTTP.Failure.denied})
  let adapter=MacOSNoViewSyntheticBroker(syntheticTransport:transport,ticket:t)
  let session=UUID()
  let source = #"""
  globalThis.__keylaneCommandExports={default:async()=>{
    const req=(id,url)=>JSON.stringify({kind:'fetch',id,url,method:'GET',headers:{}});
    const a=JSON.parse(await keylane.syntheticRead(req(1,'https://example.com/large')).promise);if(a.body.length!==43692)throw Error('large');
    const b=JSON.parse(await keylane.syntheticRead(req(2,'https://example.com/small')).promise);if(b.body!=='b2s=')throw Error('small');
  }};
  """#
  let bootstrap=try JSONSerialization.data(withJSONObject:["source":source,"preferences":[:],"toast":false,"clipboard":false,"duplexSession":session.uuidString])
  var events=[MacOSNoViewDuplexHost.Event]()
  try MacOSNoViewDuplexSession.run(helper:URL(fileURLWithPath:path),bootstrap:Data(),session:session,ticket:t,capability:MacOSReviewedHTTP.capability,process:.init(),timeout:.seconds(5),arguments:["--reviewed-no-view-synthetic-duplex"],bootstrapPayload:bootstrap,fragmentReplies:true,requireBufferedHTTPProof:true,onEvent:{event in events.append(event);try adapter.accept(event)},pollCompletion:{try adapter.poll()},onStop:{adapter.stop()})
  XCTAssertEqual(events.last,.finish);XCTAssertEqual(calls.withLock{$0},["/large","/small"])
 }
 func testRealDebugCancellationDuringFragments() throws {
  guard let path=ProcessInfo.processInfo.environment["GUEST_PUMP_DEBUG_HELPER"] else{throw XCTSkip("debug helper required")}
  let session=UUID(),lease=OSAllocatedUnfairLock(initialState:true),t=ticket(lease)
  let source = #"""
  globalThis.__keylaneCommandExports={default:async()=>{
    const task=keylane.syntheticRead('cancel-large');setTimeout(()=>task.cancel(),10);
    let cancelled=false;try{await task.promise}catch(e){cancelled=true}if(!cancelled)throw Error('partial delivered');
  }};
  """#
  let bootstrap=try JSONSerialization.data(withJSONObject:["source":source,"preferences":[:],"toast":false,"clipboard":false,"shortTimers":true,"duplexSession":session.uuidString])
  var queue=[MacOSNoViewDuplexSession.Completion](),events=[MacOSNoViewDuplexHost.Event](),stops=0,fragmentChecks=0
  let process=MacOSOwnedHelperProcess();process.fragmentReady={fragmentChecks += 1;Thread.sleep(forTimeInterval:0.003);return true}
  XCTAssertThrowsError(try MacOSNoViewDuplexSession.run(helper:URL(fileURLWithPath:path),bootstrap:Data(),session:session,ticket:t,capability:MacOSNoViewCapabilities.timers,process:process,timeout:.seconds(5),arguments:["--reviewed-no-view-synthetic-duplex"],bootstrapPayload:bootstrap,fragmentReplies:true,onEvent:{event in
    events.append(event);if case .request(let id,_)=event {let proof=t.beginBufferedHTTP(request:id,http:.init(url:"https://example.invalid",method:"GET",headers:[:]))!;queue.append(.init(id:id,payload:Data(repeating:120,count:60_000),proof:proof))}
  },pollCompletion:{queue.isEmpty ? nil : queue.removeFirst()},onStop:{stops += 1})) { error in
    guard case MacOSNoViewDuplexSession.Failure.cancelledDuringFragments = error else { return XCTFail("unexpected error: \(error)") }
  }
  XCTAssertEqual(events,[.request(id:1,payload:Data("cancel-large".utf8)), .discard(id:1)]);XCTAssertGreaterThan(fragmentChecks,0);XCTAssertEqual(stops,1)
 }

 func testRealDebugRevocationDuringFragmentsDoesNotDeliverBody() throws {
  guard let path=ProcessInfo.processInfo.environment["GUEST_PUMP_DEBUG_HELPER"] else{throw XCTSkip("debug helper required")}
  let session=UUID(),lease=OSAllocatedUnfairLock(initialState:true),t=ticket(lease)
  let source = #"""
  globalThis.__keylaneCommandExports={default:async()=>{
    await keylane.syntheticRead('large').promise;
    await keylane.syntheticRead('body-was-delivered').promise;
  }};
  """#
  let bootstrap=try JSONSerialization.data(withJSONObject:["source":source,"preferences":[:],"toast":false,"clipboard":false,"duplexSession":session.uuidString])
  var queue=[MacOSNoViewDuplexSession.Completion](),events=[MacOSNoViewDuplexHost.Event](),stops=0,fragments=0
  let process=MacOSOwnedHelperProcess();process.fragmentReady={fragments += 1;if fragments==3 {lease.withLock{$0=false}};return true}
  XCTAssertThrowsError(try MacOSNoViewDuplexSession.run(helper:URL(fileURLWithPath:path),bootstrap:Data(),session:session,ticket:t,capability:MacOSNoViewCapabilities.timers,process:process,timeout:.seconds(5),arguments:["--reviewed-no-view-synthetic-duplex"],bootstrapPayload:bootstrap,fragmentReplies:true,onEvent:{event in
    events.append(event);if case .request(let id,_)=event {let proof=t.beginBufferedHTTP(request:id,http:.init(url:"https://example.invalid",method:"GET",headers:[:]))!;queue.append(.init(id:id,payload:Data(repeating:120,count:5000),proof:proof))}
  },pollCompletion:{queue.isEmpty ? nil : queue.removeFirst()},onStop:{stops += 1}))
  XCTAssertEqual(events,[.request(id:1,payload:Data("large".utf8))]);XCTAssertEqual(fragments,3);XCTAssertEqual(stops,1)
 }

 func testGenericGrantCannotEnterFragmentedRoute() throws {
  guard let path=ProcessInfo.processInfo.environment["GUEST_PUMP_DEBUG_HELPER"] else{throw XCTSkip("debug helper required")}
  let lease=OSAllocatedUnfairLock(initialState:true), grant=OSAllocatedUnfairLock(initialState:true),installation=StoreRuntimeBridge.Installation(id:UUID().uuidString,generation:1)
  let prov=StoreRuntimeBridge.Provenance(installation:installation,entry:"src/test.js",projectDigest:String(repeating:"a",count:64),runtimeDigest:String(repeating:"b",count:64))
  let receipt=StoreRuntimeBridge.Receipt(provenance:prov,artifactDigest:String(repeating:"c",count:64))
  let t=StoreGuestRunTicket(id:UUID(),profileID:UUID(),installation:installation,receipt:receipt,commandID:"synthetic",capabilities:[MacOSReviewedHTTP.capability],launchContext:.init(),macOSLease:lease,liveLease:{lease.withLock{$0}});XCTAssertTrue(t.consumeForStart())
  let ip=try XCTUnwrap(IPv4Address("93.184.216.34"))
  let transport=MacOSReviewedHTTP(hosts:["example.com"],resolve:{_ in [ip]},exchange:{_,_,_ in
    Data(("HTTP/1.1 200 OK\r\nContent-Length: 20000\r\n\r\n"+String(repeating:"x",count:20_000)).utf8)
  },openStream:{_,_,_ in throw MacOSReviewedHTTP.Failure.denied})
  let broker=MacOSReviewedDataBroker(transport:transport,authorized:{t.allowsEffect(MacOSReviewedHTTP.capability) && grant.withLock{$0}}),adapter=MacOSNoViewSyntheticBroker(broker:broker,ticket:t,fragmentedReplies:true)
  let session=UUID(),source = #"""
  globalThis.__keylaneCommandExports={default:async()=>{
    await keylane.syntheticRead(JSON.stringify({kind:'fetch',id:1,url:'https://example.com/large',method:'GET',headers:{}})).promise;
    await keylane.syntheticRead('body-was-delivered').promise;
  }};
  """#
  let bootstrap=try JSONSerialization.data(withJSONObject:["source":source,"preferences":[:],"toast":false,"clipboard":false,"duplexSession":session.uuidString])
  var events=[MacOSNoViewDuplexHost.Event](),fragments=0,stops=0
  let process=MacOSOwnedHelperProcess();process.fragmentReady={fragments += 1;if fragments==3 {grant.withLock{$0=false}};return true}
  XCTAssertThrowsError(try MacOSNoViewDuplexSession.run(helper:URL(fileURLWithPath:path),bootstrap:Data(),session:session,ticket:t,capability:MacOSReviewedHTTP.capability,process:process,timeout:.seconds(5),arguments:["--reviewed-no-view-synthetic-duplex"],bootstrapPayload:bootstrap,fragmentReplies:true,onEvent:{event in events.append(event);try adapter.accept(event)},pollCompletion:{try adapter.poll()},onStop:{stops += 1;adapter.stop()})) { error in
    guard case MacOSNoViewDuplexSession.Failure.publicationRetired = error else {return XCTFail("unexpected error: \(error)")}
  }
  XCTAssertTrue(t.isCurrent());XCTAssertTrue(grant.withLock{$0});XCTAssertEqual(fragments,0);XCTAssertEqual(events.count,1);XCTAssertEqual(stops,1)
 }

 func testUnscopedPublicationRejectedBeforeAnyFragment() throws {
  guard let path=ProcessInfo.processInfo.environment["GUEST_PUMP_DEBUG_HELPER"] else{throw XCTSkip("debug helper required")}
  let session=UUID(),lease=OSAllocatedUnfairLock(initialState:true),grant=OSAllocatedUnfairLock(initialState:true),t=ticket(lease),body=Data(repeating:120,count:5000)
  var guest=MacOSNoViewDuplexCodec(role:.guest,session:session),host=MacOSNoViewDuplexCodec(role:.host,session:session)
  let request=try guest.encode(.init(kind:.request,id:1,payload:Data("large".utf8)));_ = try host.accept(request)
  let typed=try host.encode(.init(kind:.reply,id:1,payload:body));var sender=try FragmentedReply.Sender(session:session,id:1,body:typed),count=0
  while sender.next() != nil { count += 1 }
  let source = #"""
  globalThis.__keylaneCommandExports={default:async()=>{await keylane.syntheticRead('large').promise;await keylane.syntheticRead('body-was-delivered').promise;}};
  """#
  let bootstrap=try JSONSerialization.data(withJSONObject:["source":source,"preferences":[:],"toast":false,"clipboard":false,"duplexSession":session.uuidString])
  var queue=[MacOSNoViewDuplexSession.Completion](),events=[MacOSNoViewDuplexHost.Event](),checks=0
  let process=MacOSOwnedHelperProcess();process.fragmentReady={checks += 1;if checks==count-1 {grant.withLock{$0=false}};return true}
  XCTAssertThrowsError(try MacOSNoViewDuplexSession.run(helper:URL(fileURLWithPath:path),bootstrap:Data(),session:session,ticket:t,capability:MacOSNoViewCapabilities.timers,process:process,timeout:.seconds(5),arguments:["--reviewed-no-view-synthetic-duplex"],bootstrapPayload:bootstrap,fragmentReplies:true,onEvent:{event in events.append(event);if case .request(let id,_)=event {queue.append(.init(id:id,payload:body,publication:{grant.withLock{$0}}))}},pollCompletion:{queue.isEmpty ? nil : queue.removeFirst()},onStop:{})) { error in
   guard case MacOSNoViewDuplexSession.Failure.publicationRetired = error else{return XCTFail("unexpected: \(error)")}
  }
  XCTAssertEqual(checks,0);XCTAssertTrue(t.isCurrent());XCTAssertEqual(events,[.request(id:1,payload:Data("large".utf8))])
 }

 func testTicketOnlyBrokerCancelAtQueuedFinalUsingRealHelper() throws {
  guard let path=ProcessInfo.processInfo.environment["GUEST_PUMP_DEBUG_HELPER"] else {throw XCTSkip("debug helper required")}
  let lease=OSAllocatedUnfairLock(initialState:true), installation=StoreRuntimeBridge.Installation(id:UUID().uuidString,generation:1)
  let prov=StoreRuntimeBridge.Provenance(installation:installation,entry:"src/test.js",projectDigest:String(repeating:"a",count:64),runtimeDigest:String(repeating:"b",count:64))
  let receipt=StoreRuntimeBridge.Receipt(provenance:prov,artifactDigest:String(repeating:"c",count:64))
  let t=StoreGuestRunTicket(id:UUID(),profileID:UUID(),installation:installation,receipt:receipt,commandID:"synthetic",capabilities:[MacOSReviewedHTTP.capability],launchContext:.init(),macOSLease:lease,liveLease:{lease.withLock{$0}});XCTAssertTrue(t.consumeForStart())
  let ip=try XCTUnwrap(IPv4Address("93.184.216.34")), session=UUID()
  let transport=MacOSReviewedHTTP(hosts:["example.com"],resolve:{_ in [ip]},exchange:{_,_,_ in
    Data(("HTTP/1.1 200 OK\r\nContent-Length: 5000\r\n\r\n"+String(repeating:"x",count:5000)).utf8)
  },openStream:{_,_,_ in throw MacOSReviewedHTTP.Failure.denied})
  let adapter=MacOSNoViewSyntheticBroker(syntheticTransport:transport,ticket:t)
  let source = #"""
  globalThis.__keylaneCommandExports={default:async()=>{
    await keylane.syntheticRead(JSON.stringify({kind:'fetch',id:1,url:'https://example.com/test',method:'GET',headers:{}})).promise;
    await keylane.syntheticRead('body-was-delivered').promise;
  }};
  """#
  let bootstrap=try JSONSerialization.data(withJSONObject:["source":source,"preferences":[:],"toast":false,"clipboard":false,"duplexSession":session.uuidString])
  let cancelled=OSAllocatedUnfairLock(initialState:false)
  var events=[MacOSNoViewDuplexHost.Event](), callbackCount=0
  let process=MacOSOwnedHelperProcess()
  process.beforeGuardedWrite={
    callbackCount += 1
    let done=DispatchSemaphore(value:0)
    DispatchQueue.global().async { defer { done.signal() }; do { try adapter.accept(.cancel(id:1)); cancelled.withLock { $0 = true } } catch {} }
    XCTAssertEqual(done.wait(timeout:.now()+2),.success)
  }
  XCTAssertThrowsError(try MacOSNoViewDuplexSession.run(helper:URL(fileURLWithPath:path),bootstrap:Data(),session:session,ticket:t,capability:MacOSReviewedHTTP.capability,process:process,timeout:.seconds(5),arguments:["--reviewed-no-view-synthetic-duplex"],bootstrapPayload:bootstrap,fragmentReplies:true,requireBufferedHTTPProof:true,onEvent:{event in events.append(event);try adapter.accept(event)},pollCompletion:{try adapter.poll()},onStop:{adapter.stop()})) { error in
    XCTAssertEqual(error as? MacOSExtensionRunAdmission.Failure, .retired)
  }
  XCTAssertTrue(cancelled.withLock { $0 })
  XCTAssertEqual(callbackCount,1)
  XCTAssertEqual(events.count,1)
  if case .request(id:1,payload:_)=events.first {} else { XCTFail("unexpected guest events") }
 }

 func testGuestCancelDuringBufferedBrokerFragments() throws {
  guard let path=ProcessInfo.processInfo.environment["GUEST_PUMP_DEBUG_HELPER"] else {throw XCTSkip("debug helper required")}
  let lease=OSAllocatedUnfairLock(initialState:true), t=ticket(lease), session=UUID()
  let ip=try XCTUnwrap(IPv4Address("93.184.216.34"))
  let transport=MacOSReviewedHTTP(hosts:["example.com"],resolve:{_ in [ip]},exchange:{_,_,_ in
   Data(("HTTP/1.1 200 OK\r\nContent-Length: 20000\r\n\r\n"+String(repeating:"x",count:20000)).utf8)
  },openStream:{_,_,_ in throw MacOSReviewedHTTP.Failure.denied})
  let adapter=MacOSNoViewSyntheticBroker(syntheticTransport:transport,ticket:t)
  let source = #"""
  globalThis.__keylaneCommandExports={default:async()=>{
   const req=JSON.stringify({kind:'fetch',id:1,url:'https://example.com/test',method:'GET',headers:{}});
   const task=keylane.syntheticRead(req);setTimeout(()=>task.cancel(),100);
   try { await task.promise; await keylane.syntheticRead('body-was-delivered').promise; } catch (_) {}
  }};
  """#
  let bootstrap=try JSONSerialization.data(withJSONObject:["source":source,"preferences":[:],"toast":false,"clipboard":false,"shortTimers":true,"duplexSession":session.uuidString])
  var events=[MacOSNoViewDuplexHost.Event](), fragments=0
  let process=MacOSOwnedHelperProcess();process.fragmentReady={fragments += 1;Thread.sleep(forTimeInterval:0.003);return true}
  XCTAssertThrowsError(try MacOSNoViewDuplexSession.run(helper:URL(fileURLWithPath:path),bootstrap:Data(),session:session,ticket:t,capability:MacOSReviewedHTTP.capability,process:process,timeout:.seconds(5),arguments:["--reviewed-no-view-synthetic-duplex"],bootstrapPayload:bootstrap,fragmentReplies:true,requireBufferedHTTPProof:true,onEvent:{event in events.append(event);try adapter.accept(event)},pollCompletion:{try adapter.poll()},onStop:{adapter.stop()})) { error in
   guard case MacOSNoViewDuplexSession.Failure.cancelledDuringFragments = error else { return XCTFail("unexpected: \(error)") }
  }
  XCTAssertGreaterThan(fragments,0)
  XCTAssertEqual(events.count,2)
  XCTAssertEqual(events.last,.discard(id:1))
 }

 func testQueuedGuestCancelReadyBeforeGuardedFinal() throws {
  guard let path=ProcessInfo.processInfo.environment["GUEST_PUMP_DEBUG_HELPER"] else {throw XCTSkip("debug helper required")}
  let lease=OSAllocatedUnfairLock(initialState:true), t=ticket(lease), session=UUID(), process=MacOSOwnedHelperProcess()
  let ip=try XCTUnwrap(IPv4Address("93.184.216.34"))
  let transport=MacOSReviewedHTTP(hosts:["example.com"],resolve:{_ in [ip]},exchange:{_,_,_ in
   Data(("HTTP/1.1 200 OK\r\nContent-Length: 600\r\n\r\n"+String(repeating:"x",count:600)).utf8)
  },openStream:{_,_,_ in throw MacOSReviewedHTTP.Failure.denied})
  let adapter=MacOSNoViewSyntheticBroker(syntheticTransport:transport,ticket:t)
  let source = #"""
  globalThis.__keylaneCommandExports={default:async()=>{
   const req=JSON.stringify({kind:'fetch',id:1,url:'https://example.com/test',method:'GET',headers:{}});
   const task=keylane.syntheticRead(req);setTimeout(()=>task.cancel(),2000);
   try { await task.promise; await keylane.syntheticRead('body-was-delivered').promise; } catch (_) { await new Promise(()=>{}); }
  }};
  """#
  let bootstrap=try JSONSerialization.data(withJSONObject:["source":source,"preferences":[:],"toast":false,"clipboard":false,"shortTimers":true,"duplexSession":session.uuidString])
  var events=[MacOSNoViewDuplexHost.Event](), bothReady=false, writeAttempts=0, pollInvocations=0, lastRevents=""
  process.beforeGuardedWrite={ writeAttempts += 1 }
  process.beforeGuardedPoll={ writeFD, readFD in
   pollInvocations += 1
   var incoming=pollfd(fd:readFD,events:Int16(POLLIN),revents:0)
   XCTAssertEqual(Darwin.poll(&incoming,1,2000),1)
   var pair=[pollfd(fd:writeFD,events:Int16(POLLOUT),revents:0),pollfd(fd:readFD,events:Int16(POLLIN),revents:0)]
   _ = Darwin.poll(&pair,2,0)
   lastRevents = "\(pair[0].revents),\(pair[1].revents)"
   bothReady = bothReady || (pair[0].revents & Int16(POLLOUT) != 0 && pair[1].revents & Int16(POLLIN) != 0)
  }
  XCTAssertThrowsError(try MacOSNoViewDuplexSession.run(helper:URL(fileURLWithPath:path),bootstrap:Data(),session:session,ticket:t,capability:MacOSReviewedHTTP.capability,process:process,timeout:.seconds(5),arguments:["--reviewed-no-view-synthetic-duplex"],bootstrapPayload:bootstrap,fragmentReplies:true,requireBufferedHTTPProof:true,onEvent:{event in events.append(event);try adapter.accept(event)},pollCompletion:{try adapter.poll()},onStop:{adapter.stop()})) { error in
   guard case MacOSNoViewDuplexSession.Failure.cancelledDuringFragments = error else { return XCTFail("unexpected: \(error)") }
  }
  XCTAssertTrue(bothReady, "polls=\(pollInvocations), flags=\(lastRevents)")
  XCTAssertEqual(writeAttempts,0)
  XCTAssertEqual(events.count,2)
  XCTAssertEqual(events.last,.discard(id:1))
 }

}
