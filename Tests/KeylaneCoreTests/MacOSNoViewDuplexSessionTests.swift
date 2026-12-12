import Foundation
import XCTest
import os
@testable import KeylaneCore

final class MacOSNoViewDuplexSessionTests: XCTestCase {
    func testTypedSessionSyntheticChildAndRealTicket() throws {
        guard let path = ProcessInfo.processInfo.environment["DUPLEX_TYPED_HELPER"] else { throw XCTSkip("synthetic child required") }
        let lease = OSAllocatedUnfairLock(initialState: true)
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
        let provenance = StoreRuntimeBridge.Provenance(installation: installation, entry: "src/test.js", projectDigest: String(repeating:"a",count:64), runtimeDigest: String(repeating:"b",count:64))
        let receipt = StoreRuntimeBridge.Receipt(provenance: provenance, artifactDigest: String(repeating:"c",count:64))
        let ticket = StoreGuestRunTicket(id:UUID(),profileID:UUID(),installation:installation,receipt:receipt,commandID:"synthetic",capabilities:[MacOSNoViewCapabilities.timers],launchContext:.init(),macOSLease:lease,liveLease:{lease.withLock{$0}})
        XCTAssertTrue(ticket.consumeForStart())
        let session=UUID();var events=[MacOSNoViewDuplexHost.Event](), completions=[MacOSNoViewDuplexSession.Completion](),stops=0
        try MacOSNoViewDuplexSession.run(helper: URL(fileURLWithPath:path),bootstrap:Data((session.uuidString+"\n").utf8),session:session,ticket:ticket,capability:MacOSNoViewCapabilities.timers,process:MacOSOwnedHelperProcess(),timeout:.seconds(4),onEvent:{ event in
            events.append(event)
            if case .request(id:2, payload:_) = event { completions.append(.init(id:1,payload:Data("retired".utf8)));completions.append(.init(id:2,payload:Data("ok".utf8))) }
        },pollCompletion:{ completions.isEmpty ? nil : completions.removeFirst() },onStop:{stops += 1})
        XCTAssertEqual(events,[.request(id:1,payload:Data("first".utf8)),.cancel(id:1),.request(id:2,payload:Data("second".utf8)),.finish])
        XCTAssertEqual(stops,1)
    }
    func testRevocationRetiresSessionAndCallsStopOnce() throws {
        guard let path = ProcessInfo.processInfo.environment["DUPLEX_TYPED_HELPER"] else { throw XCTSkip("synthetic child required") }
        let lease=OSAllocatedUnfairLock(initialState:true), installation=StoreRuntimeBridge.Installation(id:UUID().uuidString,generation:1)
        let provenance=StoreRuntimeBridge.Provenance(installation:installation,entry:"src/test.js",projectDigest:String(repeating:"a",count:64),runtimeDigest:String(repeating:"b",count:64))
        let receipt=StoreRuntimeBridge.Receipt(provenance:provenance,artifactDigest:String(repeating:"c",count:64))
        let ticket=StoreGuestRunTicket(id:UUID(),profileID:UUID(),installation:installation,receipt:receipt,commandID:"synthetic",capabilities:[MacOSNoViewCapabilities.timers],launchContext:.init(),macOSLease:lease,liveLease:{lease.withLock{$0}})
        XCTAssertTrue(ticket.consumeForStart());let session=UUID();var events=[MacOSNoViewDuplexHost.Event](),stops=0
        XCTAssertThrowsError(try MacOSNoViewDuplexSession.run(helper:URL(fileURLWithPath:path),bootstrap:Data((session.uuidString+"\n").utf8),session:session,ticket:ticket,capability:MacOSNoViewCapabilities.timers,process:MacOSOwnedHelperProcess(),timeout:.seconds(3),onEvent:{event in
            events.append(event);lease.withLock{$0=false}
        },pollCompletion:{ .init(id:1,payload:Data("must not deliver".utf8)) },onStop:{stops += 1}))
        XCTAssertEqual(events,[.request(id:1,payload:Data("first".utf8))]);XCTAssertEqual(stops,1)
    }

}
