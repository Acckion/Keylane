#if KEYLANE_LOCAL_STORE_TEST
import Foundation
import Network
import XCTest
import os
@testable import KeylaneCore

final class TrialFetchTests: XCTestCase {
    private func helper() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["TEST_RUN_HELPER"] else {
            throw XCTSkip("Set TEST_RUN_HELPER to the trial helper")
        }
        return URL(fileURLWithPath: path)
    }

    private func fixture() -> TrialFetch {
        TrialFetch(hosts: ["example.com", "private.example.com"], allowed: { true }, makeTransport: { host in
            .init(hosts: [host], resolve: { name in
                [IPv4Address(name == "private.example.com" ? "127.0.0.1" : "93.184.216.34")!]
            }, exchange: { destination, _, bytes in
                XCTAssertEqual(destination.host, "example.com")
                if destination.target == "/write" {
                    let text = String(decoding: bytes, as: UTF8.self)
                    XCTAssertTrue(text.hasPrefix("POST /write "))
                    XCTAssertTrue(text.lowercased().contains("authorization: bearer synthetic"))
                    XCTAssertTrue(text.lowercased().contains("x-api-key: synthetic"))
                    XCTAssertTrue(text.hasSuffix("fixture"))
                }
                return Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8)
            })
        })
    }

    func testScopedNetworkLease() throws {
        let grants = TrialNetworkGrants()
        let app = StoreRuntimeBridge.Installation(id: "one", generation: 1)
        func lease(_ id: String = "one", _ generation: UInt64 = 1) -> TrialFetch? {
            grants.lease(.init(id: id, generation: generation), mode: .view, input: .init(), current: { true })
        }
        XCTAssertNil(lease())
        for bad in ["", "*.example.com", "localhost", "10.0.0.1", "a.example.com/path", "example.com:443", "a.local"] {
            XCTAssertNil(TrialNetworkGrants.validated(bad))
        }
        grants.set(app, domains: "example.com, api.example.com")
        let first = try XCTUnwrap(lease())
        XCTAssertNil(lease("two"))
        XCTAssertNil(lease("one", 2))
        XCTAssertNotNil(first.transport(for: "https://example.com/"))
        XCTAssertNil(first.transport(for: "https://untrusted.example.com/"))
        XCTAssertNil(first.transport(for: "http://example.com/"))
        XCTAssertNil(grants.lease(app, mode: .noView, input: .init(type: .background), current: { true }))
        XCTAssertNil(grants.lease(app, mode: .view, input: .init(forwarded: true), current: { true }))
        XCTAssertNil(grants.lease(app, mode: .menuBar, input: .init(), current: { true }))
        XCTAssertNil(grants.lease(app, mode: .view, input: .init(), current: { false }))
        grants.set(app, domains: "")
        XCTAssertNil(lease())
        grants.set(app, domains: "example.com")
        XCTAssertFalse(first.allowed())
        grants.clear()
        XCTAssertNil(lease())
    }

    func testFakeAndMixedDNSDenied() async {
        for addresses in [["198.18.0.1"], ["93.184.216.34", "10.0.0.1"]] {
            let client = MacOSReviewedHTTP(hosts: ["example.com"], resolve: { _ in addresses.map { IPv4Address($0)! } },
                exchange: { _, _, _ in XCTFail("unexpected connection"); return Data() })
            do {
                _ = try await client.fetch(.init(url: "https://example.com/", method: "GET", headers: [:]))
                XCTFail("unexpected success")
            } catch {}
        }
    }

    func testNoViewBothLaunchTypes() throws {
        let script = #"""
        globalThis.__keylaneCommandExports = { default: async ({launchType}) => {
          const url = "https://example.com/";
          async function denied(p, reason) {
            try { await p; } catch (e) { if (reason && e !== reason) throw e; return; }
            throw Error("unexpected access");
          }
          await denied(fetch("http://example.com/"));
          await denied(fetch("https://private.example.com/"));
          const ac = new AbortController();
          const pending = fetch(url, {signal:ac.signal});
          ac.abort("stop");
          await denied(pending,"stop");
          const [a,b] = await Promise.all([fetch(url),fetch(url+"write", {
            method:"POST",headers:{Authorization:"Bearer synthetic","X-API-Key":"synthetic"},body:"fixture"
          })]);
          if (await a.text() === "ok" && await b.text() === "ok") keylane.toast(launchType);
        }};
        """#
        for mode in ["userInitiated", "background"] {
            let process = MacOSOwnedHelperProcess()
            process.trialFetch = fixture()
            let data = try MacOSRestrictedNoViewDriver.prebuiltRequest(source: TrialFetch.source + script)
            var input = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            input["invocation"] = ["type": mode]
            let output = try process.run(helper: helper(), input: JSONSerialization.data(withJSONObject: input),
                                         timeout: .seconds(5), outputLimit: 192 * 1024)
            let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: output) as? [String: Any])
            XCTAssertEqual((reply["effects"] as? [[String:String]])?.first?["value"], mode)
        }
    }

    func testViewAndMenuFetch() throws {
        let adapter = String(decoding: MacOSReviewedRaycastViewAdapter.files(for: .tinycast)[0].body, as: UTF8.self)
        let start = try XCTUnwrap(adapter.range(of: "function requestData(")).lowerBound
        let end = try XCTUnwrap(adapter.range(of: "function retireAIRequests(")).lowerBound
        let script = """
        const grants = new Set(), host = __keylaneInvocation, requestedData = new Map(), dataRequests = [];
        let dataSequence = 0;
        \(adapter[start..<end])
        function frame(title) {
          return {markdown:host.mode === "view" ? title : "",actions:[],dataRequests:dataRequests.splice(0),
            menu:host.mode === "menu-bar" ? {visible:true,title,items:[]} : undefined};
        }
        globalThis.__keylaneCommandExports = {
          default() { fetch("https://example.com/"); return frame("wait"); },
          onEvent({data}) {
            const task = requestedData.get(data.id);
            task.resolve(data);
            return frame(new TextDecoder().decode(decodeFetchBytes(data.body)));
          }
        };
        """
        for menu in [false,true] {
            var launch = StoreGuestLaunchContext()
            launch.mode = menu ? .menuBar : .view
            let process = MacOSOwnedHelperProcess()
            process.viewFetchEnabled = true
            let broker = MacOSReviewedDataBroker(transport: nil, authorized: { false })
            broker.trialFetch = fixture()
            defer { broker.stop() }
            let mailbox = MacOSReviewedViewSession.Mailbox()
            try MacOSReviewedViewSession.run(helper: helper(), source: script, process: process,
                timeout: .seconds(5), capabilities: ["view.render"], launch: launch, broker: broker,
                mailbox: mailbox, isCurrent: { true }, publish: { detail, revision in
                    if revision == 0 {
                        XCTAssertEqual(detail.dataRequests?.count, 1)
                        try broker.accept(detail.dataRequests ?? [])
                    } else {
                        XCTAssertEqual(detail.menu?.title ?? detail.markdown, "ok")
                        XCTAssertTrue(mailbox.submit(.finish, revision: revision))
                    }
                })
        }
    }

    func testCancelAndRevocationStopTransport() async throws {
        for revoke in [false,true] {
            let active = OSAllocatedUnfairLock(initialState: true)
            let stage = OSAllocatedUnfairLock(initialState: 0)
            let broker = MacOSReviewedDataBroker(transport: nil, authorized: { false })
            defer { broker.stop() }
            broker.trialFetch = TrialFetch(hosts: ["example.com", "private.example.com"], allowed: { active.withLock { $0 } }, makeTransport: { host in
                .init(hosts: [host], resolve: { _ in [IPv4Address("93.184.216.34")!] }, exchange: { _, _, _ in
                    stage.withLock { $0 = 1 }
                    defer { stage.withLock { $0 = 2 } }
                    try await Task.sleep(for: .seconds(10))
                    return Data()
                })
            })
            func send(_ text: String) throws {
                try broker.accept([JSONDecoder().decode(MacOSReviewedDataBroker.Command.self, from: Data(text.utf8))])
            }
            try send(#"{"kind":"fetch","id":1,"url":"https://example.com/","method":"GET","headers":{}}"#)
            for _ in 0..<100 where stage.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(stage.withLock { $0 }, 1)
            if revoke { active.withLock { $0 = false } }
            else { try send(#"{"kind":"cancel","id":1}"#) }
            for _ in 0..<100 where stage.withLock({ $0 }) == 1 { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(stage.withLock { $0 }, 2)
            XCTAssertEqual(broker.take()?.error, revoke ? "denied" : nil)
        }
    }
}
#endif
