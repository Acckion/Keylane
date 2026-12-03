import XCTest
@testable import KeylaneCore

final class AIMCPResourceReaderTests: XCTestCase {
    private typealias Object = [String: AIToolValue]
    private let uri = "fixture://catalog/document"
    private func response(_ id: Int, _ result: Object) throws -> Data {
        try JSONEncoder().encode(Object(dictionaryLiteral: ("jsonrpc", .string("2.0")),
                                        ("id", .number(Double(id))), ("result", .object(result))))
    }

    func testRejectsInvalidHandshakeWithoutReading() async throws {
        for invalid in ["version", "identity", "capability", "response-id", "oversized"] {
            let reader = AIMCPResourceReader(expectedServer: "fixture", uri: uri) { data in
                let request = try JSONDecoder().decode(Object.self, from: data)
                XCTAssertEqual(request["method"], .string("initialize"))
                if invalid == "oversized" { return Data(repeating: 0, count: AIMCPResourceReader.maximumReplyBytes + 1) }
                return try self.response(invalid == "response-id" ? 2 : 1, [
                    "protocolVersion": .string(invalid == "version" ? "2024-11-05" : AIMCPResourceReader.version),
                    "serverInfo": .object(["name": .string(invalid == "identity" ? "unexpected" : "fixture"), "version": .string("1")]),
                    "capabilities": .object(invalid == "capability" ? [:] : ["resources": .object([:])])
                ])
            }
            do {
                _ = try await reader.read { true }
                XCTFail("Accepted \(invalid)")
            } catch AIMCPResourceReader.Failure.invalidResponse {}
        }
    }

    func testRevokedBeforeStartNeverExchangesMessages() async throws {
        let reader = AIMCPResourceReader(expectedServer: "fixture", uri: uri) { _ in
            XCTFail("Revoked reader attempted transport")
            return nil
        }
        do {
            _ = try await reader.read { false }
            XCTFail("Expected revocation")
        } catch is CancellationError {}
    }

    func testDeadlineDoesNotAwaitAnAdapterThatIgnoresCancellation() async throws {
        let clock = ContinuousClock()
        let started = clock.now
        let reader = AIMCPResourceReader(expectedServer: "fixture", uri: uri, timeout: .milliseconds(40)) { request in
            let body = try JSONDecoder().decode(Object.self, from: request)
            XCTAssertEqual(body["method"], .string("initialize"), "Late transport must not send the next request")
            return await withCheckedContinuation { reply in
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) { reply.resume(returning: nil) }
            }
        }
        do {
            _ = try await reader.read { true }
            XCTFail("Expected timeout")
        } catch AIMCPResourceReader.Failure.timeout {
            XCTAssertLessThan(started.duration(to: clock.now), .milliseconds(800))
        }
    }
}
