import Foundation

/// One connection, bound by the host to a trusted configuration. An adapter must
/// limit inbound bytes before buffering and must not dispatch server requests.
package struct AIMCPResourceReader: Sendable {
    package typealias Exchange = @Sendable (Data) async throws -> Data?
    package static let version = "2025-11-25"
    package static let maximumReplyBytes = 32_768
    package enum Failure: Error, Equatable { case timeout, invalidResponse }

    package let expectedServer: String
    package let uri: String
    package let endpoint: URL?
    private let makeExchange: @Sendable () async throws -> Exchange
    private let timeout: Duration

    package init(expectedServer: String, uri: String, timeout: Duration = .seconds(5), endpoint: URL? = nil,
                 exchange: @escaping Exchange) {
        self.init(expectedServer: expectedServer, uri: uri, timeout: timeout, endpoint: endpoint, makeExchange: { exchange })
    }

    init(expectedServer: String, uri: String, timeout: Duration, endpoint: URL?,
         makeExchange: @escaping @Sendable () async throws -> Exchange) {
        self.expectedServer = expectedServer
        self.uri = uri
        self.endpoint = endpoint
        self.timeout = timeout
        self.makeExchange = makeExchange
    }

    package func read(isAllowed: @escaping @Sendable () async -> Bool) async throws -> String {
        try Task.checkCancellation()
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        let (stream, output) = AsyncThrowingStream<String, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let check: @Sendable () async throws -> Void = {
            try Task.checkCancellation()
            guard clock.now < deadline else { throw Failure.timeout }
            guard await isAllowed() else { throw CancellationError() }
            try Task.checkCancellation()
            guard clock.now < deadline else { throw Failure.timeout }
        }
        let worker = Task {
            do {
                let text = try await perform(check: check)
                // Keep the final permission check inside the deadline race too.
                try await check()
                output.yield(text)
                output.finish()
            } catch { output.finish(throwing: error) }
        }
        let permissionWatch = Task {
            do {
                while true {
                    try await check()
                    try await clock.sleep(until: min(deadline, clock.now + .milliseconds(20)))
                }
            } catch { output.finish(throwing: error) }
        }
        // A suspended permission check cannot hold the caller past the deadline.
        let deadlineWatch = Task {
            do {
                try await clock.sleep(until: deadline)
                output.finish(throwing: Failure.timeout)
            } catch is CancellationError {
                // The operation already ended.
            } catch { output.finish(throwing: error) }
        }
        defer { worker.cancel(); permissionWatch.cancel(); deadlineWatch.cancel() }
        var iterator = stream.makeAsyncIterator()
        let text = try await iterator.next()
        try Task.checkCancellation()
        guard clock.now < deadline else { throw Failure.timeout }
        guard let text else { throw CancellationError() }
        return text
    }

    private func perform(check: @Sendable () async throws -> Void) async throws -> String {
        try await check()
        let exchange = try await makeExchange()
        typealias Object = [String: AIToolValue]
        func send(_ method: String, id: Int? = nil, params: Object = [:]) async throws -> Object {
            var envelope: Object = ["jsonrpc": .string("2.0"), "method": .string(method)]
            if let id { envelope["id"] = .number(Double(id)) }
            if !params.isEmpty { envelope["params"] = .object(params) }
            let request = try JSONEncoder().encode(envelope)
            try await check()
            let response = try await exchange(request)
            try await check()
            guard let id else {
                guard response == nil else { throw Failure.invalidResponse }
                return [:]
            }
            guard let response, response.count <= Self.maximumReplyBytes,
                  let message = try? JSONDecoder().decode(Object.self, from: response),
                  Set(message.keys) == ["jsonrpc", "id", "result"],
                  message["jsonrpc"] == .string("2.0"), message["id"] == .number(Double(id)),
                  case .object(let result) = message["result"] else { throw Failure.invalidResponse }
            return result
        }

        let initialized = try await send("initialize", id: 1, params: [
            "protocolVersion": .string(Self.version), "capabilities": .object([:]),
            "clientInfo": .object(["name": .string("Keylane"), "version": .string("1")])
        ])
        guard initialized["protocolVersion"] == .string(Self.version),
              case .object(let server) = initialized["serverInfo"],
              server["name"] == .string(expectedServer),
              case .string(let version) = server["version"], !version.isEmpty,
              case .object(let capabilities) = initialized["capabilities"],
              case .object = capabilities["resources"] else { throw Failure.invalidResponse }
        _ = try await send("notifications/initialized")
        let result = try await send("resources/read", id: 2, params: ["uri": .string(uri)])
        guard case .array(let contents) = result["contents"], contents.count == 1,
              case .object(let item) = contents[0], item["uri"] == .string(uri),
              item["mimeType"] == .string("text/plain"), item["blob"] == nil,
              case .string(let text) = item["text"], !text.isEmpty, text.utf8.count <= 4_096 else {
            throw Failure.invalidResponse
        }
        return text
    }
}
