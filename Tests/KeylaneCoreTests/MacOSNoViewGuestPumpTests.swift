import Foundation
import XCTest
import os
import KeylaneBootstrapWire
@testable import KeylaneCore

final class MacOSNoViewGuestPumpTests: XCTestCase {
    private func ticket(_ lease: OSAllocatedUnfairLock<Bool>) -> StoreGuestRunTicket {
        let installation=StoreRuntimeBridge.Installation(id:UUID().uuidString,generation:1)
        let provenance=StoreRuntimeBridge.Provenance(installation:installation,entry:"src/test.js",projectDigest:String(repeating:"a",count:64),runtimeDigest:String(repeating:"b",count:64))
        let receipt=StoreRuntimeBridge.Receipt(provenance:provenance,artifactDigest:String(repeating:"c",count:64))
        let result=StoreGuestRunTicket(id:UUID(),profileID:UUID(),installation:installation,receipt:receipt,commandID:"synthetic",capabilities:[MacOSNoViewCapabilities.timers],launchContext:.init(),macOSLease:lease,liveLease:{lease.withLock{$0}})
        XCTAssertTrue(result.consumeForStart());return result
    }
    func testRealDebugHelperCancelAndTwoDistinctReplies() throws {
        guard let path=ProcessInfo.processInfo.environment["GUEST_PUMP_DEBUG_HELPER"] else {throw XCTSkip("debug helper required")}
        let session=UUID(),lease=OSAllocatedUnfairLock(initialState:true),t=ticket(lease)
        let script = #"""
        globalThis.__keylaneCommandExports={default:async()=>{
          let denied=false; try { await keylane.syntheticRead('x'.repeat(400)).promise } catch (_) { denied=true } if(!denied)throw Error('oversized accepted');
          const cancel=keylane.syntheticRead('cancel-me'); const discarded=cancel.promise.catch(()=>{}); if(!cancel.cancel())throw Error('cancel failed'); await discarded;
          if(await keylane.syntheticRead('first').promise!=='reply-one')throw Error('first mismatch');
          if(await keylane.syntheticRead('second').promise!=='reply-two')throw Error('second mismatch');
        }};
        """#
        let input=try JSONSerialization.data(withJSONObject:["source":script,"preferences":[:],"toast":false,"clipboard":false,"duplexSession":session.uuidString])
        var bootstrap=try BootstrapFrames.Sender(input);let first=try XCTUnwrap(bootstrap.next())
        var host=MacOSNoViewDuplexHost(session:session), events=[MacOSNoViewDuplexHost.Event](), results=[(Int,Data)](), finished=false
        let duplex=MacOSOwnedHelperProcess.Duplex(ticket:t,capability:MacOSNoViewCapabilities.timers,receive:{frame in
            let event=try host.receive(frame);events.append(event)
            switch event {
            case .request(let id,let data):
                let text=String(decoding:data,as:UTF8.self)
                results.append((id,Data((text=="first" ? "reply-one" : text=="second" ? "reply-two" : "retired").utf8)))
            case .finish: finished=true; return .finish
            default: break
            }
            return .wait
        },poll:{
            if let frame=bootstrap.next(){return .send(frame)}
            guard !results.isEmpty else{return .wait}
            let item=results.removeFirst()
            return try host.complete(id:item.0,payload:item.1).map{.send($0)} ?? .wait
        })
        _ = try MacOSOwnedHelperProcess().run(helper:URL(fileURLWithPath:path),input:first,timeout:.seconds(5),outputLimit:4096,frameInputLimit:512,arguments:["--reviewed-no-view-synthetic-duplex"],duplex:duplex)
        XCTAssertTrue(finished)
        XCTAssertEqual(events,[.request(id:1,payload:Data("cancel-me".utf8)),.cancel(id:1),.request(id:2,payload:Data("first".utf8)),.request(id:3,payload:Data("second".utf8)),.finish])
    }
    func testRevocationDropsPendingRead() throws {
        guard let path=ProcessInfo.processInfo.environment["GUEST_PUMP_DEBUG_HELPER"] else {throw XCTSkip("debug helper required")}
        let session=UUID(),lease=OSAllocatedUnfairLock(initialState:true),t=ticket(lease)
        let script="globalThis.__keylaneCommandExports={default:async()=>{await keylane.syntheticRead('first').promise}};"
        let input=try JSONSerialization.data(withJSONObject:["source":script,"preferences":[:],"toast":false,"clipboard":false,"duplexSession":session.uuidString])
        var bootstrap=try BootstrapFrames.Sender(input);let first=try XCTUnwrap(bootstrap.next())
        var host=MacOSNoViewDuplexHost(session:session), events=[MacOSNoViewDuplexHost.Event]()
        let duplex=MacOSOwnedHelperProcess.Duplex(ticket:t,capability:MacOSNoViewCapabilities.timers,receive:{frame in
            let event=try host.receive(frame);events.append(event);lease.withLock{$0=false};return .wait
        },poll:{if let frame=bootstrap.next(){return .send(frame)};return .wait})
        XCTAssertThrowsError(try MacOSOwnedHelperProcess().run(helper:URL(fileURLWithPath:path),input:first,timeout:.seconds(5),outputLimit:4096,frameInputLimit:512,arguments:["--reviewed-no-view-synthetic-duplex"],duplex:duplex))
        XCTAssertEqual(events,[.request(id:1,payload:Data("first".utf8))])
    }

}
