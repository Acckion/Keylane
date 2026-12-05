import Foundation
import SafariServices
import Security
import XCTest
@testable import KeylaneCore

final class MacOSReviewedSafariRelayTests: XCTestCase {
    private let profile = UUID()
    private let other = UUID()
    private let visit = UUID()
    private let id = UUID()
    private let origin = "https://safari.fixture.invalid"

    private func send(_ to: MacOSReviewedSafariRelay, kind: String, fields: [String: Any] = [:],
                      from profile: UUID? = nil) async throws -> [String: Any]? {
        var frame = fields
        frame["kind"] = kind
        frame["id"] = id.uuidString
        let bytes = try JSONSerialization.data(withJSONObject: frame)
        guard let reply = await to.receive(profile: profile ?? self.profile, data: bytes) else { return nil }
        return try JSONSerialization.jsonObject(with: reply) as? [String: Any]
    }

    private func nextWork(_ relay: MacOSReviewedSafariRelay) async throws -> [String: Any] {
        for _ in 0..<100 {
            if let work = try await send(relay, kind: "poll"), work["kind"] as? String == "sample" { return work }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw CocoaError(.fileReadUnknown)
    }

    func testNativePeerBindsProfileVisitAndOnlyRequestedPlainText() async throws {
        let relay = MacOSReviewedSafariRelay()
        let unsolicited = try await send(relay, kind: "approved", fields: ["origin": origin])
        XCTAssertNil(unsolicited)
        await relay.arm(visit: visit)
        let injected = try await send(relay, kind: "approved", fields: ["origin": origin, "profile": other.uuidString])
        XCTAssertNil(injected)
        let ready = try await send(relay, kind: "approved", fields: ["origin": origin])
        XCTAssertEqual(ready?["kind"] as? String, "ready")
        let bound = await relay.session(visit: visit)
        let session = try XCTUnwrap(bound)
        let duplicate = await relay.session(visit: visit)
        XCTAssertNil(duplicate)
        let request = try JSONDecoder().decode(MacOSReviewedBrowserSession.Read.self, from: Data(#"{"format":"text"}"#.utf8))
        let reading = Task { await session.text(request) { true } }
        for (offset, body) in [false, true, false].enumerated() {
            let work = try await nextWork(relay)
            let sequence = offset + 1
            XCTAssertEqual(work["sequence"] as? Int, sequence)
            XCTAssertEqual(work["includeText"] as? Bool, body)
            var response = ["id": id.uuidString, "origin": origin]
            if body { response["text"] = "Synthetic page" }
            let draft: [String: Any] = ["sequence": sequence, "sample": response]
            let foreign = try await send(relay, kind: "sampleResult", fields: draft, from: other)
            XCTAssertNil(foreign)
            let stale = try await send(relay, kind: "sampleResult", fields: ["sequence": sequence - 1, "sample": response])
            XCTAssertNil(stale)
            let accepted = try await send(relay, kind: "sampleResult", fields: draft)
            XCTAssertEqual(accepted?["kind"] as? String, "accepted")
        }
        let final = await reading.value
        XCTAssertEqual(try JSONDecoder().decode(String.self, from: XCTUnwrap(final)), "Synthetic page")
        await relay.revoke(visit: visit)
        let after = try await send(relay, kind: "poll")
        XCTAssertNil(after)
        await relay.arm(visit: UUID())
        let replay = try await send(relay, kind: "approved", fields: ["origin": origin])
        XCTAssertNil(replay)
    }

    func testMissingAcknowledgmentExpires() async throws {
        let relay = MacOSReviewedSafariRelay(requestTimeout: .milliseconds(400))
        await relay.arm(visit: visit)
        _ = try await send(relay, kind: "approved", fields: ["origin": origin])
        let bound = await relay.session(visit: visit)
        let session = try XCTUnwrap(bound)
        let reading = Task { await session.tabs { true } }
        let work = try await nextWork(relay)
        XCTAssertEqual(work["kind"] as? String, "sample")
        let stale = await reading.value
        XCTAssertNil(stale)
        let late = try await send(relay, kind: "sampleResult", fields: ["sequence": 1, "sample": ["id": id.uuidString, "origin": origin]])
        XCTAssertNil(late)
    }

    func testClosingVisitCancelsThePendingRead() async throws {
        let relay = MacOSReviewedSafariRelay()
        await relay.arm(visit: visit)
        _ = try await send(relay, kind: "approved", fields: ["origin": origin])
        let bound = await relay.session(visit: visit)
        let session = try XCTUnwrap(bound)
        let reading = Task { await session.tabs { true } }
        _ = try await nextWork(relay)
        await relay.revoke(visit: other)
        let stillOpen = try await send(relay, kind: "poll")
        XCTAssertEqual(stillOpen?["kind"] as? String, "idle")
        await relay.revoke(visit: visit)
        let result = await reading.value
        XCTAssertNil(result)
        let rejected = try await send(relay, kind: "sampleResult",
                                      fields: ["sequence": 1, "sample": ["id": id.uuidString, "origin": origin]])
        XCTAssertNil(rejected)
    }

    func testNativeFrameTrustsOnlyTheSafariSuppliedProfile() throws {
        let item = NSExtensionItem()
        let payload = ["kind": "poll", "id": id.uuidString, "profile": other.uuidString]
        item.userInfo = [SFExtensionMessageKey: payload]
        XCTAssertNil(KeylaneSafariNativeHandler.frame(items: [item]))
        item.userInfo = [SFExtensionMessageKey: payload, SFExtensionProfileKey: profile]
        let decoded = try XCTUnwrap(KeylaneSafariNativeHandler.frame(items: [item]))
        XCTAssertEqual(decoded.0, profile)
        XCTAssertNil(KeylaneSafariNativeHandler.frame(items: [item, item]))
        XCTAssertNil(MacOSReviewedSafariNativeEndpoint.Identity(team: "wrong\"TEAM"))
        let identity = try XCTUnwrap(MacOSReviewedSafariNativeEndpoint.Identity(team: "ABCDEF1234"))
        XCTAssertEqual(identity.service, "ABCDEF1234.org.keylane.safari.relay")
        XCTAssertTrue(identity.hostRequirement.contains("identifier \"org.keylane.launcher\""))
        XCTAssertTrue(identity.extensionRequirement.contains("identifier \"org.keylane.launcher.safari\""))
        XCTAssertEqual(identity.controlService, "ABCDEF1234.org.keylane.safari.control")
        for requirement in [identity.hostRequirement, identity.extensionRequirement, identity.relayRequirement] {
            var parsed: SecRequirement?
            XCTAssertEqual(SecRequirementCreateWithString(requirement as CFString, [], &parsed), errSecSuccess)
            XCTAssertNotNil(parsed)
        }
    }

    func testHostProtocolClaimsOnceAndRevokesOutOfOrderLaunches() async throws {
        let relay = MacOSReviewedSafariRelay()
        func host(_ kind: String, _ fields: [String: Any] = [:]) async throws -> Data? {
            var frame = fields
            frame["kind"] = kind
            frame["visit"] = visit.uuidString
            return await relay.receiveHost(try JSONSerialization.data(withJSONObject: frame))
        }
        let wrongSide = try await send(relay, kind: "arm", fields: ["visit": visit.uuidString])
        XCTAssertNil(wrongSide)
        let arm = try await host("arm")
        XCTAssertNotNil(arm)
        _ = try await send(relay, kind: "approved", fields: ["origin": origin])
        let work = ["id": id.uuidString, "includeText": false] as [String: Any]
        let notClaimed = try await host("sample", work)
        XCTAssertNil(notClaimed)
        let claim = try await host("claim")
        XCTAssertEqual(try JSONDecoder().decode(MacOSReviewedSafariConnection.Approval.self, from: XCTUnwrap(claim)).id, id)
        let duplicate = try await host("claim")
        XCTAssertNil(duplicate)
        let reading = Task { try await host("sample", work) }
        let request = try await nextWork(relay)
        XCTAssertEqual(request["includeText"] as? Bool, false)
        _ = try await host("revoke")
        let late = try await reading.value
        XCTAssertNil(late)
        let reopened = try await host("arm")
        XCTAssertNil(reopened)
        let unpaired = try await send(relay, kind: "poll")
        XCTAssertNil(unpaired)
    }

    func testSafariLauncherGateRequiresPinnedViewAndExplicitCapability() throws {
        let catalog = RaycastPublicCatalog.Index(revision: String(repeating: "a", count: 40), slugs: ["fixture"])
        let source = try RaycastStoreSource(slug: "fixture", catalog: catalog)
        let cap = MacOSReviewedBrowserSession.contentCapability
        var review = MacOSReviewedRaycastCommand.Entry(mode: .view, slug: source.slug, revision: source.revision,
            apiVersion: "1.0.0", commandID: "fixture", argument: nil, capabilities: ["view.render", cap])
        XCTAssertTrue(review.permitsSafari(source: source, capability: cap))
        XCTAssertFalse(review.permitsSafari(source: source, capability: MacOSReviewedBrowserSession.tabsCapability))
        XCTAssertFalse(review.permitsSafari(source: source, capability: "view.render"))
        let moved = try RaycastStoreSource(slug: "fixture", catalog: .init(revision: String(repeating: "b", count: 40), slugs: ["fixture"]))
        XCTAssertFalse(review.permitsSafari(source: moved, capability: cap))
        review.mode = .menuBar
        XCTAssertFalse(review.permitsSafari(source: source, capability: cap))
    }

    func testLauncherControlThroughBothEndpointsDoesNotDeliverAfterRetirement() async throws {
        let relay = MacOSReviewedSafariRelay()
        let control = MacOSReviewedSafariControl { await relay.receiveHost($0) }
        let armed = await control.arm()
        XCTAssertTrue(armed)
        let beforeApproval = await control.claim()
        XCTAssertNil(beforeApproval)
        _ = try await send(relay, kind: "approved", fields: ["origin": origin])
        let claimed = await control.claim()
        let session = try XCTUnwrap(claimed)
        let query = Task { await session.tabs { true } }
        _ = try await nextWork(relay)
        _ = try await send(relay, kind: "sampleResult",
                           fields: ["sequence": 1, "sample": ["id": id.uuidString, "origin": origin]])
        let tabs = await query.value
        XCTAssertNotNil(tabs)
        let pending = Task { await session.tabs { true } }
        _ = try await nextWork(relay)
        control.retire()
        _ = try await send(relay, kind: "sampleResult",
                           fields: ["sequence": 2, "sample": ["id": id.uuidString, "origin": origin]])
        let leaked = await pending.value
        XCTAssertNil(leaked)
        let reopened = await control.arm()
        XCTAssertFalse(reopened)
    }

    func testFirstPartyPreviewReadsOnlyOnePlainTextSnapshotAndRetires() async throws {
        let relay = MacOSReviewedSafariRelay()
        let control = MacOSReviewedSafariControl { await relay.receiveHost($0) }
        let armed = await control.arm()
        XCTAssertTrue(armed)
        _ = try await send(relay, kind: "approved", fields: ["origin": origin])
        let claimed = await control.claim()
        let session = try XCTUnwrap(claimed)
        let request = Task { await control.readPreview(from: session) }
        let literal = "[not a link](https://fixture.invalid)\n<script>synthetic only</script>"
        for (index, include) in [false, true, false].enumerated() {
            let work = try await nextWork(relay)
            XCTAssertEqual(work["includeText"] as? Bool, include)
            if index == 0 {
                let duplicate = await control.readPreview(from: session)
                XCTAssertNil(duplicate)
                XCTAssertTrue(control.active)
            }
            var sample = ["id": id.uuidString, "origin": origin]
            if include { sample["text"] = literal }
            let accepted = try await send(relay, kind: "sampleResult", fields: ["sequence": index + 1, "sample": sample])
            XCTAssertEqual(accepted?["kind"] as? String, "accepted")
        }
        let result = await request.value
        XCTAssertEqual(result, literal)
        XCTAssertFalse(control.active)
        let second = await control.readPreview(from: session)
        XCTAssertNil(second)
    }
}
