#if DEBUG
import Foundation
import Network
import XCTest
import os
@testable import KeylaneCore

final class MacOSNoViewSharedFetchTests: XCTestCase {
    // Only the DEBUG bootstrap provides the installer. Normal No-View scripts have no HTTP grant.
    private let source = MacOSReviewedRaycastDataAPI.httpPrimitives + "\n" + MacOSReviewedFetchInstaller.source + #"""

    function decodeFetchBytes(body) {
      return Uint8Array.from(atob(body), c => c.charCodeAt(0));
    }
    async function requestData(request, [signal]) {
      const task = keylane.syntheticFetchRead(JSON.stringify(request));
      const abort = () => task.cancel();
      signal?.addEventListener("abort", abort, { once: true });
      try {
        const reply = JSON.parse(await task.promise);
        if (reply.id !== task.id || reply.error) throw new Error("broker rejected");
        return reply;
      } catch (error) {
        throw signal?.aborted ? signal.reason : error;
      } finally {
        signal?.removeEventListener("abort", abort);
      }
    }
    installReviewedFetch();
    globalThis.__keylaneCommandExports = {default: async () => {
      const url = "https://example.com/";
      async function rejected(promise, reason) {
        try { await promise; } catch (e) {
          if (reason !== undefined && e !== reason) throw e;
          return;
        }
        throw Error("expected rejection");
      }
      if (keylane.syntheticRead !== undefined) throw Error("raw channel exposed");
      const pre = new AbortController();
      pre.abort("pre");
      await rejected(fetch(url, {signal: pre.signal}), "pre");
      await rejected(fetch(url, {method: "HEAD"}));
      await rejected(fetch(url, {redirect: "error"}));
      await rejected(fetch(url + "x".repeat(180)));
      for (const extra of [{id: 1}, {kind: "fetch"}, {headers: {accept: 1}}]) {
        await rejected(keylane.syntheticFetchRead(JSON.stringify({url, method: "GET", headers: {}, ...extra})).promise);
      }
      const controller = new AbortController();
      const pending = fetch(url + "cancel", {signal: controller.signal});
      controller.abort("stop");
      await rejected(pending, "stop");
      const first = fetch(url + "large", {headers: {accept: "text/plain"}});
      const busy = fetch(url + "busy");
      await rejected(busy);
      const a = await first;
      if (a.status !== 200 || await a.text() !== "a".repeat(4096)) throw Error("large");
      const b = await fetch(url + "small");
      if (await b.text() !== "ok") throw Error("small");
    }};
    """#

    func testTerminalFrameRequiresOneBoundedResultObject() throws {
        for invalid in ["{}", "[]", #"{"result":false}"#, #"{"result":{},"extra":1}"#,
                        #"{"result":{}}{}"#] {
            XCTAssertThrowsError(try MacOSRestrictedNoViewDriver.decodeResultFrame(Data(invalid.utf8)))
        }
        let oversized = try JSONSerialization.data(withJSONObject: ["result": ["v": String(repeating: "x", count: 192 * 1024)]])
        XCTAssertThrowsError(try MacOSRestrictedNoViewDriver.decodeResultFrame(oversized))
    }

    func testSharedFetchRequestSequenceAndRejections() throws {
        guard let path = ProcessInfo.processInfo.environment["GUEST_PUMP_DEBUG_HELPER"] else {
            throw XCTSkip("debug helper required")
        }
        let session = UUID()
        let lease = OSAllocatedUnfairLock(initialState: true)
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
        let provenance = StoreRuntimeBridge.Provenance(installation: installation, entry: "src/test.js",
            projectDigest: String(repeating: "a", count: 64), runtimeDigest: String(repeating: "b", count: 64))
        let receipt = StoreRuntimeBridge.Receipt(provenance: provenance, artifactDigest: String(repeating: "c", count: 64))
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: installation,
            receipt: receipt, commandID: "synthetic", capabilities: [MacOSReviewedHTTP.capability],
            launchContext: .init(), macOSLease: lease, liveLease: { lease.withLock { $0 } })
        XCTAssertTrue(ticket.consumeForStart())
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let ip = try XCTUnwrap(IPv4Address("93.184.216.34"))
        let http = MacOSReviewedHTTP(hosts: ["example.com"], resolve: { _ in [ip] }, exchange: { dest, _, _ in
            calls.withLock { $0.append(dest.target) }
            let body = dest.target == "/large" ? String(repeating: "a", count: 4096) : "ok"
            return Data("HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
        }, openStream: { _, _, _ in throw MacOSReviewedHTTP.Failure.denied })
        let adapter = MacOSNoViewSyntheticBroker(syntheticTransport: http, ticket: ticket)
        let request = try JSONSerialization.data(withJSONObject: ["source": source, "preferences": [:],
            "toast": false, "clipboard": false, "duplexSession": session.uuidString])
        var events = [MacOSNoViewDuplexHost.Event]()
        let result = try XCTUnwrap(try MacOSNoViewDuplexSession.run(
            helper: URL(fileURLWithPath: path), bootstrap: Data(), session: session, ticket: ticket,
            capability: MacOSReviewedHTTP.capability, process: .init(), timeout: .seconds(8),
            arguments: ["--reviewed-no-view-synthetic-fetch"], bootstrapPayload: request,
            fragmentReplies: true, requireBufferedHTTPProof: true, expectsResult: true,
            onEvent: { event in
                events.append(event)
                try adapter.accept(event)
            }, pollCompletion: {
                // Serialize immediate cancellation ahead of any synthetic transport completion.
                guard events.count >= 2 else { return nil }
                return try adapter.poll()
            }, onStop: { adapter.stop() }))
        let response = try JSONDecoder().decode(MacOSNoViewCapabilities.Response.self, from: result)
        XCTAssertTrue(response.effects.isEmpty)
        XCTAssertNil(response.cache)
        XCTAssertNil(response.localStorage)
        XCTAssertNil(response.supportFiles)
        XCTAssertNil(response.supportMetadata)
        XCTAssertNil(response.diagnostics)
        guard events.count == 5 else { return XCTFail("unexpected frame count \(events.count)") }
        XCTAssertEqual(events[1], .cancel(id: 1))
        XCTAssertEqual(events.last, .finish)
        for (index, number, path) in [(0, 1, "cancel"), (2, 2, "large"), (3, 3, "small")] {
            guard case let .request(id, payload) = events[index] else { return XCTFail("missing request") }
            XCTAssertEqual(id, number)
            let command = try JSONDecoder().decode(MacOSReviewedDataBroker.Command.self, from: payload)
            XCTAssertEqual(command.id, number)
            XCTAssertEqual(command.url, "https://example.com/" + path)
            XCTAssertEqual(command.headers, number == 2 ? ["accept": "text/plain"] : [:])
        }
        let targets = calls.withLock { $0 }
        XCTAssertEqual(targets.filter { $0 != "/cancel" }, ["/large", "/small"])
        XCTAssertLessThanOrEqual(targets.filter { $0 == "/cancel" }.count, 1)
    }
}
#endif
