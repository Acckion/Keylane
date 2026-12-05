import Foundation
import XCTest
@testable import KeylaneCore

private actor MCPNetworkFixture {
    var lookups = 0
    var requests: [[String]] = []
    var stopped = false
    let mode: String
    init(_ mode: String) { self.mode = mode }

    func dns(_ page: AIPublicWebPage) -> String {
        XCTAssertEqual(page.host, "reference.example.com")
        lookups += 1
        switch mode {
        case "private": return "ip_address: 192.168.0.1"
        case "mixed": return "ip_address: 93.184.216.34\nip_address: 169.254.169.254"
        case "ipv6-only": return "ipv6_address: 2001:db8::1"
        default:
            return lookups == 1 ? "ip_address: 93.184.216.34" : "ip_address: 127.0.0.1"
        }
    }

    func post(_ args: [String], _ bytes: Data) async throws -> Data {
        requests.append(args)
        let packet = try JSONDecoder().decode([String: AIToolValue].self, from: bytes)
        let method = packet["method"]
        var headers = "Content-Type: application/json\r\n"
        var status = "200 OK"
        var body = Data()
        if method == .string("notifications/initialized") {
            status = mode == "bad-notification" ? "200 OK" : "202 Accepted"
            if mode == "notification-body" { body = Data("unexpected".utf8) }
        } else if mode == "redirect" || mode == "auth-required" || mode == "unavailable" {
            status = mode == "redirect" ? "307 Temporary Redirect" : mode == "unavailable" ? "404 Not Found" : "401 Unauthorized"
            headers += "Location: https://redirect.example.com/next\r\n"
        } else if mode == "oversize" {
            body = Data(repeating: 32, count: AIMCPResourceReader.maximumReplyBytes + 1)
        } else {
            let result: [String: AIToolValue]
            if method == .string("initialize") {
                result = ["protocolVersion": .string(AIMCPResourceReader.version), "capabilities": .object(["resources": .object([:])]),
                          "serverInfo": .object(["name": .string("fixture"), "version": .string("1")])]
                if mode == "stateful" { headers += "MCP-Session-Id: do-not-use\r\n" }
            } else {
                XCTAssertEqual(method, .string("resources/read"))
                XCTAssertEqual(packet["params"], .object(["uri": .string("fixture://catalog/reference")]))
                if mode == "hold" {
                    do { try await Task.sleep(for: .seconds(60)) }
                    catch { stopped = true; throw error }
                }
                result = ["contents": .array([.object(["uri": .string("fixture://catalog/reference"),
                    "mimeType": .string("text/plain"), "text": .string("synthetic text")])])]
            }
            let json = try JSONEncoder().encode(["jsonrpc": AIToolValue.string("2.0"), "id": packet["id"]!, "result": .object(result)])
            if mode.hasPrefix("events") {
                headers = "Content-Type: text/event-stream\r\n"
                let prefix = mode == "events-callback"
                    ? "data: {\"jsonrpc\":\"2.0\",\"id\":400,\"method\":\"sampling/createMessage\"}\n\n"
                    : "id: priming\r\ndata:\r\n\r\n: pulse\n\n"
                body = Data((prefix + "data: ").utf8) + json + Data("\r\n\r\n".utf8)
            } else { body = json }
        }
        return Data("HTTP/1.1 \(status)\r\n\(headers)\r\n".utf8) + body
    }
}

final class AIMCPHTTPSAdapterTests: XCTestCase {
    private actor Grant {
        var allowed = true
        func revoke() { allowed = false }
    }

    private func reader(_ fixture: MCPNetworkFixture, timeout: Duration = .seconds(5)) throws -> AIMCPResourceReader {
        try AIMCPHTTPSAdapter(endpoint: URL(string: "https://reference.example.com/mcp")!,
                             resolve: { await fixture.dns($0) },
                             run: { args, body, stop in
            let response = try await fixture.post(args, body)
            var fragment = Data()
            for chunk in stride(from: 0, to: response.count, by: 17) {
                fragment.append(response[chunk..<min(chunk + 17, response.count)])
                if try stop(fragment) { return fragment }
            }
            return response
        }).reader(expectedServer: "fixture", uri: "fixture://catalog/reference", timeout: timeout)
    }

    func testFixedEndpointRejectsCredentialsAndAmbiguousURLs() {
        for value in ["http://example.com/mcp", "https://user:pass@example.com", "https://example.com?token=x",
                      "https://example.com/#token", "https://127.0.0.1/mcp", "https://host.local/mcp"] {
            XCTAssertThrowsError(try AIMCPHTTPSAdapter(endpoint: URL(string: value)!))
        }
    }

    func testDeniedReadDoesNotResolveAndApprovedReadPinsAllPosts() async throws {
        for mode in ["json", "events"] {
            let fixture = MCPNetworkFixture(mode), reader = try reader(fixture)
            do { _ = try await reader.read { false }; XCTFail("Unexpected approval") } catch is CancellationError {}
            let deniedLookups = await fixture.lookups
            XCTAssertEqual(deniedLookups, 0)
            let text = try await reader.read { true }
            XCTAssertEqual(text, "synthetic text")
            let lookups = await fixture.lookups, requests = await fixture.requests
            XCTAssertEqual(lookups, 1)
            XCTAssertEqual(requests.count, 3)
            for (index, args) in requests.enumerated() {
                XCTAssertEqual(args.first, "-q")
                XCTAssertTrue(args.contains("reference.example.com:443:93.184.216.34"))
                XCTAssertTrue(args.contains("https://reference.example.com/mcp"))
                XCTAssertTrue(args.contains("--noproxy") && args.contains("--ipv4") && args.contains("--path-as-is"))
                XCTAssertFalse(args.contains("--location") || args.contains("--insecure") || args.contains("--netrc"))
                XCTAssertEqual(args.contains("MCP-Protocol-Version: " + AIMCPResourceReader.version), index != 0)
            }
            // A new approval re-resolves. The fixture has rebound to loopback.
            do { _ = try await reader.read { true }; XCTFail("Rebound host was connected") } catch {}
            let afterRebind = await fixture.requests
            XCTAssertEqual(afterRebind.count, 3)
        }
    }

    func testPrivateMixedAndIPv6OnlyDNSNeverStartHTTP() async throws {
        for mode in ["private", "mixed", "ipv6-only"] {
            let fixture = MCPNetworkFixture(mode)
            do { _ = try await reader(fixture).read { true }; XCTFail("Unexpected HTTP for " + mode) } catch {}
            let requests = await fixture.requests
            XCTAssertTrue(requests.isEmpty, mode)
        }
    }

    func testUnsupportedOrOversizedResponsesStopWithoutFallback() async throws {
        for (mode, expected) in [("redirect", 1), ("auth-required", 1), ("unavailable", 1), ("stateful", 1),
                                 ("oversize", 1), ("events-callback", 1), ("notification-body", 2), ("bad-notification", 2)] {
            let fixture = MCPNetworkFixture(mode)
            do { _ = try await reader(fixture).read { true }; XCTFail("Unexpected success for " + mode) } catch {}
            let requests = await fixture.requests
            XCTAssertEqual(requests.count, expected, mode)
        }
    }

    func testTimeoutRevokeAndCancellationStopHeldResponse() async throws {
        for action in ["timeout", "revoke", "cancel"] {
            let fixture = MCPNetworkFixture("hold"), grant = Grant()
            let reader = try reader(fixture, timeout: action == "timeout" ? .seconds(1) : .seconds(5))
            let task = Task { try await reader.read { await grant.allowed } }
            let clock = ContinuousClock(), deadline = clock.now + .seconds(3)
            while await fixture.requests.count < 3, clock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            if action == "revoke" { await grant.revoke() }
            if action == "cancel" { task.cancel() }
            do { _ = try await task.value; XCTFail("Held response was published") }
            catch AIMCPResourceReader.Failure.timeout { XCTAssertEqual(action, "timeout") }
            catch is CancellationError { XCTAssertNotEqual(action, "timeout") }
            let stopDeadline = clock.now + .seconds(1)
            while await !fixture.stopped, clock.now < stopDeadline { try await Task.sleep(for: .milliseconds(10)) }
            let stopped = await fixture.stopped
            XCTAssertTrue(stopped, action)
        }
    }
}
