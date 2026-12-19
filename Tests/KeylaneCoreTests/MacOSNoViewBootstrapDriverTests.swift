import Foundation
import XCTest
import os
@testable import KeylaneCore

final class MacOSNoViewBootstrapDriverTests: XCTestCase {
    private func ticket(_ lease: OSAllocatedUnfairLock<Bool>, live: @escaping @Sendable () -> Bool) -> StoreGuestRunTicket {
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
        let provenance = StoreRuntimeBridge.Provenance(installation: installation, entry: "src/test.js", projectDigest: String(repeating:"a",count:64), runtimeDigest: String(repeating:"b",count:64))
        let receipt = StoreRuntimeBridge.Receipt(provenance: provenance, artifactDigest: String(repeating:"c",count:64))
        let ticket = StoreGuestRunTicket(id:UUID(),profileID:UUID(),installation:installation,receipt:receipt,commandID:"synthetic",capabilities:[MacOSNoViewCapabilities.timers],launchContext:.init(),macOSLease:lease,liveLease:live)
        XCTAssertTrue(ticket.consumeForStart()); return ticket
    }
    func testActualDebugHelperCommittedAndRevoked() throws {
        guard let path = ProcessInfo.processInfo.environment["BOOTSTRAP_DEBUG_HELPER"] else { throw XCTSkip("debug helper required") }
        let marker = "synthetic-bootstrap-marker", script = "keylane.toast(\"synthetic-bootstrap-marker\"); globalThis.__keylaneCommandExports={default:()=>{}};"
        let request = try JSONSerialization.data(withJSONObject:["source":script,"preferences":[:],"toast":true,"clipboard":false,"padding":String(repeating:"x",count:120_000)])
        let active = OSAllocatedUnfairLock(initialState:true), allowed = ticket(active,live:{active.withLock{$0}})
        let output = try MacOSRestrictedNoViewDriver.runBootstrapProcess(process:.init(),helper:URL(fileURLWithPath:path),request:request,ticket:allowed,capability:MacOSNoViewCapabilities.timers,ownership:nil)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with:output) as? [String:Any])
        let effects = try XCTUnwrap(json["effects"] as? [[String:String]])
        XCTAssertEqual(effects.first?["value"],marker)
        let deniedLease = OSAllocatedUnfairLock(initialState:true), denied = ticket(deniedLease,live:{deniedLease.withLock{$0}})
        XCTAssertThrowsError(try MacOSRestrictedNoViewDriver.runBootstrapProcess(process:.init(),helper:URL(fileURLWithPath:path),request:request,ticket:denied,capability:"synthetic.missing",ownership:nil))
        let revoked = OSAllocatedUnfairLock(initialState:true), calls = OSAllocatedUnfairLock(initialState:0)
        let stopped = ticket(revoked,live:{
            let n=calls.withLock { value in value += 1; return value }
            if n >= 12 { revoked.withLock { $0=false } }
            return revoked.withLock { $0 }
        })
        XCTAssertThrowsError(try MacOSRestrictedNoViewDriver.runBootstrapProcess(process:.init(),helper:URL(fileURLWithPath:path),request:request,ticket:stopped,capability:MacOSNoViewCapabilities.timers,ownership:nil))
        XCTAssertFalse(stopped.isCurrent())
    }
}
