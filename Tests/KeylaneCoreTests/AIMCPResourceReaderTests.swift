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

    func testDeadlineIncludesAnUnresponsiveInitialPermissionCheck() async throws {
        let reader = AIMCPResourceReader(expectedServer: "fixture", uri: uri, timeout: .milliseconds(70)) { _ in
            XCTFail("Late permission must not start a transport request")
            return nil
        }
        let clock = ContinuousClock()
        let start = clock.now
        do {
            _ = try await reader.read { await Self.lateApproval() }
            XCTFail("Expected timeout")
        } catch AIMCPResourceReader.Failure.timeout {
            XCTAssertLessThan(start.duration(to: clock.now), .milliseconds(800))
        }
    }

    func testDeadlineDiscardingBodyWhenPermissionRecheckDoesNotReturn() async throws {
        actor TransportState {
            var deliveredBody = false
            func deliver() { deliveredBody = true }
        }
        let state = TransportState()
        let uri = self.uri
        let reader = AIMCPResourceReader(expectedServer: "fixture", uri: uri, timeout: .milliseconds(150)) { data in
            let request = try JSONDecoder().decode(Object.self, from: data)
            switch request["method"] {
            case .string("initialize"):
                return try self.response(1, [
                    "protocolVersion": .string(AIMCPResourceReader.version),
                    "serverInfo": .object(["name": .string("fixture"), "version": .string("1")]),
                    "capabilities": .object(["resources": .object([:])])
                ])
            case .string("notifications/initialized"):
                return nil
            case .string("resources/read"):
                let data = try self.response(2, ["contents": .array([.object([
                    "uri": .string(uri), "mimeType": .string("text/plain"), "text": .string("fixture")
                ])])])
                await state.deliver()
                return data
            default:
                XCTFail("Unexpected request")
                return nil
            }
        }
        let clock = ContinuousClock()
        let start = clock.now
        do {
            _ = try await reader.read {
                if await state.deliveredBody { return await Self.lateApproval() }
                return true
            }
            XCTFail("Body returned without a timely permission recheck")
        } catch AIMCPResourceReader.Failure.timeout {
            let deliveredBody = await state.deliveredBody
            XCTAssertTrue(deliveredBody)
            XCTAssertLessThan(start.duration(to: clock.now), .milliseconds(800))
        }
    }

    private static func lateApproval() async -> Bool {
        await withCheckedContinuation { reply in
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { reply.resume(returning: true) }
        }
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
