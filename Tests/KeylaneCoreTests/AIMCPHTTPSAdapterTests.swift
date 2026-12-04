import Foundation
import XCTest
@testable import KeylaneCore

private final class MCPHTTPSFixture: URLProtocol, @unchecked Sendable {
    typealias Object = [String: AIToolValue]
    private static let lock = NSLock()
    private static var sent: [String: [URLRequest]] = [:]
    private static var stopped: Set<String> = []
    private var holdingResource = false
    static func requests(_ path: String) -> [URLRequest] { lock.withLock { sent[path, default: []] } }
    static func didStop(_ path: String) -> Bool { lock.withLock { stopped.contains(path) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {
        guard let path = request.url?.path else { return }
        Self.lock.withLock {
            if holdingResource { _ = Self.stopped.insert(path) }
        }
    }

    override func startLoading() {
        let url = request.url!
        let path = url.path
        Self.lock.withLock { Self.sent[path, default: []].append(request) }
        var requestData = request.httpBody ?? Data()
        if requestData.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 8192)
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 { requestData.append(contentsOf: buffer.prefix(count)) }
        }
        let packet = try! JSONDecoder().decode(Object.self, from: requestData)
        let method = packet["method"]!
        let status: Int
        var headers: [String: String] = ["Content-Type": "application/json", "Set-Cookie": "mcp-fixture=not-to-be-reused; Secure"]
        let bytes: Data
        if method == .string("notifications/initialized") {
            status = path.contains("bad-notification") ? 200 : 202
            bytes = path.contains("notification-body") ? Data("unexpected".utf8) : Data()
        } else if path.contains("redirect") {
            status = 307
            headers["Location"] = "https://redirect.example.com/next"
            bytes = Data()
        } else if path.contains("auth-required") {
            status = 401
            headers["WWW-Authenticate"] = "Basic realm=\"fixture\""
            bytes = Data()
        } else if path.contains("unavailable") {
            status = 404
            bytes = Data()
        } else if path.contains("oversize") {
            status = 200
            bytes = Data(repeating: 32, count: AIMCPResourceReader.maximumReplyBytes + 1)
        } else {
            status = 200
            let result: Object
            if method == .string("initialize") {
                result = ["protocolVersion": .string(AIMCPResourceReader.version),
                          "capabilities": .object(["resources": .object([:])]),
                          "serverInfo": .object(["name": .string("fixture"), "version": .string("1")])]
                if path.contains("stateful") { headers["MCP-Session-Id"] = "do-not-echo" }
            } else {
                XCTAssertEqual(method, .string("resources/read"))
                XCTAssertEqual(packet["params"], .object(["uri": .string("fixture://catalog/reference")]))
                result = ["contents": .array([.object(["uri": .string("fixture://catalog/reference"), "mimeType": .string("text/plain"), "text": .string("synthetic text")])])]
            }
            let response: Object = ["jsonrpc": .string("2.0"), "id": packet["id"]!, "result": .object(result)]
            let body = try! JSONEncoder().encode(response)
            if path.contains("events") {
                headers["Content-Type"] = "text/event-stream"
                let prefix = path.contains("callback")
                    ? "data: {\"jsonrpc\":\"2.0\",\"id\":400,\"method\":\"sampling/createMessage\"}\n\n"
                    : "id: priming\r\ndata:\r\n\r\n: pulse\n\n"
                bytes = Data((prefix + "data: ").utf8) + body + Data("\r\n\r\n".utf8)
            } else { bytes = body }
        }
        let hold = path.contains("hold") && method == .string("resources/read")
        Self.lock.withLock { holdingResource = hold }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        if hold { return }
        if !bytes.isEmpty { client?.urlProtocol(self, didLoad: bytes) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class AIMCPHTTPSAdapterTests: XCTestCase {
    private actor Grant {
        var allowed = true
        func revoke() { allowed = false }
    }

    private func fixture(_ mode: String, timeout: Duration = .seconds(5)) throws -> (String, AIMCPResourceReader) {
        let path = "/mcp/" + mode + "/" + UUID().uuidString
        let adapter = try AIMCPHTTPSAdapter(endpoint: URL(string: "https://reference.example.com" + path)!,
                                             protocolClasses: [MCPHTTPSFixture.self])
        return (path, adapter.reader(expectedServer: "fixture", uri: "fixture://catalog/reference", timeout: timeout))
    }

    func testFixedEndpointRejectsCredentialsAndAmbiguousURLs() {
        for value in ["http://example.com/mcp", "https://user:pass@example.com", "https://example.com?token=x",
                      "https://example.com/#token", "https://127.0.0.1/mcp", "https://host.local/mcp"] {
            XCTAssertThrowsError(try AIMCPHTTPSAdapter(endpoint: URL(string: value)!))
        }
    }

    func testApprovedReadUsesFixedAnonymousPostsAndVersionedHeaders() async throws {
        for mode in ["json", "events"] {
            let (path, reader) = try fixture(mode)
            XCTAssertTrue(MCPHTTPSFixture.requests(path).isEmpty)
            do { _ = try await reader.read { false }; XCTFail("Denied reader sent a request") }
            catch is CancellationError {}
            XCTAssertTrue(MCPHTTPSFixture.requests(path).isEmpty)
            let text = try await reader.read { true }
            XCTAssertEqual(text, "synthetic text")
            let requests = MCPHTTPSFixture.requests(path)
            XCTAssertEqual(requests.count, 3)
            for (index, request) in requests.enumerated() {
                XCTAssertEqual(request.url, reader.endpoint)
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json, text/event-stream")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                XCTAssertEqual(request.value(forHTTPHeaderField: "MCP-Protocol-Version"), index == 0 ? nil : AIMCPResourceReader.version)
                for header in ["Authorization", "Cookie", "Proxy-Authorization", "MCP-Session-Id"] {
                    XCTAssertNil(request.value(forHTTPHeaderField: header))
                }
            }
        }
    }

    func testUnsupportedOrOversizedResponsesStopWithoutFallback() async throws {
        for (mode, requests) in [("redirect", 1), ("auth-required", 1), ("unavailable", 1), ("stateful", 1),
                                 ("oversize", 1), ("events-callback", 1), ("notification-body", 2), ("bad-notification", 2)] {
            let (path, reader) = try fixture(mode)
            do { _ = try await reader.read { true }; XCTFail("Unexpected success for " + mode) } catch {}
            XCTAssertEqual(MCPHTTPSFixture.requests(path).count, requests, mode)
        }
    }

    func testTimeoutRevokeAndTaskCancellationStopHeldHTTPBody() async throws {
        for action in ["timeout", "revoke", "cancel"] {
            let (path, reader) = try fixture("hold", timeout: action == "timeout" ? .seconds(1) : .seconds(5))
            let grant = Grant()
            let task = Task { try await reader.read { await grant.allowed } }
            let clock = ContinuousClock(), deadline = clock.now + .seconds(3)
            while MCPHTTPSFixture.requests(path).count < 3, clock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(MCPHTTPSFixture.requests(path).count, 3)
            if action == "revoke" { await grant.revoke() }
            if action == "cancel" { task.cancel() }
            do { _ = try await task.value; XCTFail("Held response was published") }
            catch AIMCPResourceReader.Failure.timeout { XCTAssertEqual(action, "timeout") }
            catch is CancellationError { XCTAssertNotEqual(action, "timeout") }
            let stopDeadline = clock.now + .seconds(1)
            while !MCPHTTPSFixture.didStop(path), clock.now < stopDeadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(MCPHTTPSFixture.didStop(path), action)
        }
    }
}
