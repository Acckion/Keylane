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
        for requirement in [identity.hostRequirement, identity.extensionRequirement] {
            var parsed: SecRequirement?
            XCTAssertEqual(SecRequirementCreateWithString(requirement as CFString, [], &parsed), errSecSuccess)
            XCTAssertNotNil(parsed)
        }
    }
}
