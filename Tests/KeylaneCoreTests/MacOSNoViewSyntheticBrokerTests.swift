#if DEBUG
import Foundation
import Network
import XCTest
import os
import KeylaneBootstrapWire
@testable import KeylaneCore

final class MacOSNoViewSyntheticBrokerTests: XCTestCase {
    private func ticket(_ lease:OSAllocatedUnfairLock<Bool>, grants:Set<String>)->StoreGuestRunTicket {
        let install=StoreRuntimeBridge.Installation(id:UUID().uuidString,generation:1)
        let prov=StoreRuntimeBridge.Provenance(installation:install,entry:"src/test.js",projectDigest:String(repeating:"a",count:64),runtimeDigest:String(repeating:"b",count:64))
        let receipt=StoreRuntimeBridge.Receipt(provenance:prov,artifactDigest:String(repeating:"c",count:64))
        let t=StoreGuestRunTicket(id:UUID(),profileID:UUID(),installation:install,receipt:receipt,commandID:"synthetic",capabilities:grants,launchContext:.init(),macOSLease:lease,liveLease:{lease.withLock{$0}})
        XCTAssertTrue(t.consumeForStart());return t
    }
    func testDebugHelperThroughRealBrokerAndSyntheticHTTP() throws {
        guard let path=ProcessInfo.processInfo.environment["GUEST_PUMP_DEBUG_HELPER"] else {throw XCTSkip("debug helper required")}
        let lease=OSAllocatedUnfairLock(initialState:true),t=ticket(lease,grants:[MacOSReviewedHTTP.capability]),calls=OSAllocatedUnfairLock(initialState:[String]())
        let ip=try XCTUnwrap(IPv4Address("93.184.216.34"))
        let http=MacOSReviewedHTTP(hosts:["example.com"],resolve:{_ in [ip]},exchange:{dest,_,_ in
            calls.withLock{$0.append(dest.target)}
            let text=dest.target == "/one" ? "one" : "two"
            return Data("HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\n\(text)".utf8)
        },openStream:{_,_,_ in throw MacOSReviewedHTTP.Failure.denied})
        let broker=MacOSReviewedDataBroker(transport:http,authorized:{t.allowsEffect(MacOSReviewedHTTP.capability)}), adapter=MacOSNoViewSyntheticBroker(broker:broker,ticket:t)
        defer {adapter.stop()}
        let session=UUID()
        let script = #"""
        globalThis.__keylaneCommandExports={default:async()=>{
          const cmd=(id,url)=>JSON.stringify({kind:'fetch',id,url,method:'GET',headers:{}});
          const x=keylane.syntheticRead(cmd(1,'https://example.com/cancel'));const done=x.promise.catch(()=>{});if(!x.cancel())throw Error('cancel');await done;
          const a=JSON.parse(await keylane.syntheticRead(cmd(2,'https://example.com/one')).promise);
          const b=JSON.parse(await keylane.syntheticRead(cmd(3,'https://example.com/two')).promise);
          if(a.id!==2||a.body!=='b25l'||b.id!==3||b.body!=='dHdv')throw Error('bad replies');
        }};
        """#
        let request=try JSONSerialization.data(withJSONObject:["source":script,"preferences":[:],"toast":false,"clipboard":false,"duplexSession":session.uuidString])
        var sender=try BootstrapFrames.Sender(request);let first=try XCTUnwrap(sender.next());var host=MacOSNoViewDuplexHost(session:session),events=[MacOSNoViewDuplexHost.Event]()
        let callbacks=MacOSOwnedHelperProcess.Duplex(ticket:t,capability:MacOSReviewedHTTP.capability,receive:{frame in
            let event=try host.receive(frame);events.append(event);try adapter.accept(event);if event == .finish{return .finish};return .wait
        },poll:{
            if let frame=sender.next(){return .send(frame)}
            guard let completion=try adapter.poll(),let bytes=try host.complete(id:completion.id,payload:completion.payload) else{return .wait}
            guard bytes.count <= 512 else {throw MacOSNoViewSyntheticBroker.Failure.limit};return .send(bytes)
        })
        _ = try MacOSOwnedHelperProcess().run(helper:URL(fileURLWithPath:path),input:first,timeout:.seconds(5),outputLimit:4096,frameInputLimit:512,arguments:["--reviewed-no-view-synthetic-duplex"],duplex:callbacks)
        XCTAssertTrue(events.contains(.cancel(id:1)));XCTAssertEqual(events.last,.finish)
        let seen=calls.withLock{$0};XCTAssertTrue(seen.contains("/one"));XCTAssertTrue(seen.contains("/two"))
    }
    func testDeniedAndMalformedNeverReachSyntheticTransport() throws {
        let lease=OSAllocatedUnfairLock(initialState:true),t=ticket(lease,grants:[MacOSReviewedHTTP.capability]),calls=OSAllocatedUnfairLock(initialState:0)
        let ip=try XCTUnwrap(IPv4Address("93.184.216.34"))
        let http=MacOSReviewedHTTP(hosts:["example.com"],resolve:{_ in [ip]},exchange:{_,_,_ in calls.withLock{$0 += 1};return Data()},openStream:{_,_,_ in throw MacOSReviewedHTTP.Failure.denied})
        let broker=MacOSReviewedDataBroker(transport:http,authorized:{t.allowsEffect(MacOSReviewedHTTP.capability)}),a=MacOSNoViewSyntheticBroker(broker:broker,ticket:t);defer{a.stop()}
        let invalid=Data(#"{"kind":"fetch","id":1,"url":"https://example.com/","method":"POST","headers":{}}"#.utf8)
        XCTAssertThrowsError(try a.accept(.request(id:1,payload:invalid)))
        let extra=Data(#"{"kind":"fetch","id":1,"url":"https://example.com/","method":"GET","headers":{},"extra":1}"#.utf8)
        XCTAssertThrowsError(try a.accept(.request(id:1,payload:extra)))
        let huge=Data(repeating:65,count:257);XCTAssertThrowsError(try a.accept(.request(id:1,payload:huge)))
        lease.withLock{$0=false}
        let valid=Data(#"{"kind":"fetch","id":1,"url":"https://example.com/","method":"GET","headers":{}}"#.utf8)
        XCTAssertThrowsError(try a.accept(.request(id:1,payload:valid)));XCTAssertThrowsError(try a.poll())
        XCTAssertEqual(calls.withLock{$0},0)
    }
    func testOversizedBrokerReplyFailsClosed() async throws {
        let lease=OSAllocatedUnfairLock(initialState:true),t=ticket(lease,grants:[MacOSReviewedHTTP.capability])
        let ip=try XCTUnwrap(IPv4Address("93.184.216.34"))
        let http=MacOSReviewedHTTP(hosts:["example.com"],resolve:{_ in [ip]},exchange:{_,_,_ in
            Data(("HTTP/1.1 200 OK\r\nContent-Length: 300\r\n\r\n"+String(repeating:"x",count:300)).utf8)
        },openStream:{_,_,_ in throw MacOSReviewedHTTP.Failure.denied})
        let broker=MacOSReviewedDataBroker(transport:http,authorized:{t.allowsEffect(MacOSReviewedHTTP.capability)}),adapter=MacOSNoViewSyntheticBroker(broker:broker,ticket:t);defer{adapter.stop()}
        let request=Data(#"{"kind":"fetch","id":1,"url":"https://example.com/","method":"GET","headers":{}}"#.utf8)
        try adapter.accept(.request(id:1,payload:request))
        var rejected=false
        for _ in 0..<100 {
            do { if try adapter.poll() != nil {XCTFail("oversize returned");break} }
            catch MacOSNoViewSyntheticBroker.Failure.limit {rejected=true;break}
            try await Task.sleep(for:.milliseconds(5))
        }
        XCTAssertTrue(rejected)
    }
    func testReplyIsNotDeliveredAfterLeaseRetired() async throws {
        let lease=OSAllocatedUnfairLock(initialState:true),t=ticket(lease,grants:[MacOSReviewedHTTP.capability]),called=OSAllocatedUnfairLock(initialState:false)
        let ip=try XCTUnwrap(IPv4Address("93.184.216.34"))
        let http=MacOSReviewedHTTP(hosts:["example.com"],resolve:{_ in [ip]},exchange:{_,_,_ in called.withLock{$0=true};return Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8)},openStream:{_,_,_ in throw MacOSReviewedHTTP.Failure.denied})
        let broker=MacOSReviewedDataBroker(transport:http,authorized:{t.allowsEffect(MacOSReviewedHTTP.capability)}),adapter=MacOSNoViewSyntheticBroker(broker:broker,ticket:t);defer{adapter.stop()}
        let request=Data(#"{"kind":"fetch","id":1,"url":"https://example.com/","method":"GET","headers":{}}"#.utf8);try adapter.accept(.request(id:1,payload:request))
        for _ in 0..<100 { if called.withLock({$0}) {break}; try await Task.sleep(for:.milliseconds(5)) }
        XCTAssertTrue(called.withLock{$0});lease.withLock{$0=false};XCTAssertThrowsError(try adapter.poll())
    }

    func testConcurrentCancelPollAndStopDoNotRepublish() throws {
        let lease=OSAllocatedUnfairLock(initialState:true),t=ticket(lease,grants:[MacOSReviewedHTTP.capability])
        let ip=try XCTUnwrap(IPv4Address("93.184.216.34"))
        let http=MacOSReviewedHTTP(hosts:["example.com"],resolve:{_ in [ip]},exchange:{_,_,_ in
            Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8)
        },openStream:{_,_,_ in throw MacOSReviewedHTTP.Failure.denied})
        let adapter=MacOSNoViewSyntheticBroker(syntheticTransport:http,ticket:t)
        let request=Data(#"{"kind":"fetch","id":1,"url":"https://example.com/","method":"GET","headers":{}}"#.utf8)
        try adapter.accept(.request(id:1,payload:request))
        DispatchQueue.concurrentPerform(iterations:96) { i in
            switch i % 3 {
            case 0: try? adapter.accept(.cancel(id:1))
            case 1: _ = try? adapter.poll()
            default: adapter.stop()
            }
        }
        adapter.stop()
        XCTAssertThrowsError(try adapter.poll())
        XCTAssertThrowsError(try adapter.accept(.request(id:2,payload:request)))
    }

}
#endif
