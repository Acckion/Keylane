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
        TrialFetch(allowed: { true }, makeTransport: { host in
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

    func testIndependentGrantAndReenable() throws {
        let key = "test.fetch." + UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let permission = TrialPermission(key: key)
        XCTAssertNil(permission.lease(whileCurrent: { true }))
        permission.enabled = true
        let original = try XCTUnwrap(permission.lease(whileCurrent: { true }))
        XCTAssertTrue(original())
        XCTAssertTrue(TrialPermission(key: key).enabled)
        permission.enabled = false
        permission.enabled = true
        XCTAssertFalse(original())
        XCTAssertFalse(try XCTUnwrap(permission.lease(whileCurrent: { false }))())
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
            broker.trialFetch = TrialFetch(allowed: { active.withLock { $0 } }, makeTransport: { host in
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
