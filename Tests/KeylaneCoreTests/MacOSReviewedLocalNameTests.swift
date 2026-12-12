import Foundation
import XCTest
import os
@testable import KeylaneCore

final class MacOSReviewedLocalNameTests: XCTestCase {
    func testScopeAndDelivery() throws {
        let grant = OSAllocatedUnfairLock(initialState: true)
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let resolver = try XCTUnwrap(MacOSReviewedLocalName(approvedName: "Fixture.LOCAL",
            authorized: { grant.withLock { $0 } }, resolve: { name in
                calls.withLock { $0.append(name) }
                return ["192.0.2.7", "192.0.2.7", "::1", "not an address"]
            }))
        for bad in ["x.example", "a.b.local", "ß.local", "-a.local", "a-.local", "*.local", "x.local.", "x.local\0"] {
            XCTAssertNil(MacOSReviewedLocalName.canonical(bad))
        }
        func request(_ name: String, _ approved: Bool = true) throws -> MacOSReviewedDataBroker.Reply {
            let broker = MacOSReviewedDataBroker(transport: nil, localName: approved ? resolver : nil,
                writeAuthorized: { true }, authorized: { true })
            defer { broker.stop() }
            let command = MacOSReviewedDataBroker.Command(kind: .localName, id: 1, url: name, method: nil,
                headers: nil, body: nil, redirect: nil, stream: nil, statement: nil)
            try broker.validate([command])
            try broker.accept([command])
            for _ in 0..<500 {
                if let reply = broker.take() { return reply }
                Thread.sleep(forTimeInterval: 0.002)
            }
            throw MacOSReviewedViewSession.Failure.invalidReply
        }
        XCTAssertThrowsError(try request("example.org"))
        XCTAssertNotNil(try request("fixture.local", false).error)
        XCTAssertNotNil(try request("wrong.local").error)
        let reply = try request("fixture.local")
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: XCTUnwrap(reply.checkedForDelivery().body)), ["192.0.2.7"])
        grant.withLock { $0 = false }
        XCTAssertNil(reply.checkedForDelivery().body)
        XCTAssertNotNil(try request("fixture.local").error)
        XCTAssertEqual(calls.withLock { $0 }, ["fixture.local"])
    }

    func testRevocationDuringLookup() async throws {
        let grant = OSAllocatedUnfairLock(initialState: true)
        let resolver = try XCTUnwrap(MacOSReviewedLocalName(approvedName: "fixture.local",
            authorized: { grant.withLock { $0 } }, resolve: { _ in
                grant.withLock { $0 = false }
                return ["192.0.2.7"]
            }))
        do {
            _ = try await resolver.lookup("fixture.local")
            XCTFail("Revoked lookup delivered an address")
        } catch {
            XCTAssertFalse(grant.withLock { $0 })
        }
    }

    func testGuestLocalName() throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["KEYLANE_MDNS_BUNDLE"], let helper = env["KEYLANE_SOCKET_HELPER"] else {
            throw XCTSkip("Needs the synthetic local-name bundle and the view helper")
        }
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let resolver = try XCTUnwrap(MacOSReviewedLocalName(approvedName: "fixture.local",
            authorized: { true }, resolve: { name in
                calls.withLock { $0.append(name) }
                return ["192.0.2.7"]
            }))
        let broker = MacOSReviewedDataBroker(transport: nil, localName: resolver, writeAuthorized: { true }, authorized: { true })
        defer { broker.stop() }
        let mailbox = MacOSReviewedViewSession.Mailbox()
        var launch = StoreGuestLaunchContext()
        launch.mode = .view
        let capabilities: Set<String> = ["view.render", "data.http.read", "data.http.write", MacOSNoViewCapabilities.timers]
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
        let provenance = StoreRuntimeBridge.Provenance(installation: installation, entry: "src/test.js",
            projectDigest: String(repeating: "a", count: 64), runtimeDigest: String(repeating: "b", count: 64))
        let receipt = StoreRuntimeBridge.Receipt(provenance: provenance, artifactDigest: String(repeating: "c", count: 64))
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: installation, receipt: receipt,
            commandID: "synthetic", capabilities: capabilities, launchContext: launch,
            macOSLease: .init(initialState: true), liveLease: { true })
        XCTAssertTrue(ticket.consumeForStart())
        try MacOSReviewedViewSession.run(helper: URL(fileURLWithPath: helper),
            source: String(contentsOfFile: bundle, encoding: .utf8), process: MacOSOwnedHelperProcess(),
            timeout: .seconds(6), capabilities: capabilities,
            launch: launch, timerTicket: ticket, broker: broker, mailbox: mailbox, isCurrent: { true }, publish: { frame, revision in
                try broker.accept(frame.dataRequests ?? [])
                if frame.markdown != "pending" {
                    XCTAssertEqual(frame.markdown, "ok")
                    XCTAssertTrue(mailbox.submit(.finish, revision: revision))
                }
            })
        XCTAssertEqual(calls.withLock { $0 }, Array(repeating: "fixture.local", count: 3))
    }
}
