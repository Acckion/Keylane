import Foundation

/// Stateless, fixed-origin Streamable HTTP. Resolve once after approval and pin
/// the same validated address for all three POSTs while TLS verifies the hostname.
package struct AIMCPHTTPSAdapter: Sendable {
    enum Failure: Error { case invalidEndpoint, invalidResponse, unsupportedSession, responseTooLarge }
    typealias Run = @Sendable ([String], Data, (Data) throws -> Bool) async throws -> Data
    private let page: AIPublicWebPage
    private let resolve: @Sendable (AIPublicWebPage) async throws -> String
    private let run: Run

    package init(endpoint: URL) throws {
        try self.init(endpoint: endpoint, resolve: { try await $0.dnsAnswer() }, run: { args, body, stop in
            let result = try await AIBoundedProcess.run("/usr/bin/curl", args, timeout: .seconds(5),
                                                       outputLimit: Self.limit + Self.headerLimit, failOnOverflow: true,
                                                       input: body, stopAfter: stop)
            if result.exitedNormally, result.status == 28 { throw AIMCPResourceReader.Failure.timeout }
            guard result.exitedNormally, result.status == 0 else { throw Failure.invalidResponse }
            return result.bytes
        })
    }

    init(endpoint: URL, resolve: @escaping @Sendable (AIPublicWebPage) async throws -> String,
         run: @escaping Run) throws {
        guard let page = try? AIPublicWebPage(["url": .string(endpoint.absoluteString)]) else { throw Failure.invalidEndpoint }
        self.page = page
        self.resolve = resolve
        self.run = run
    }

    package func reader(expectedServer: String, uri: String, timeout: Duration = .seconds(5)) -> AIMCPResourceReader {
        AIMCPResourceReader(expectedServer: expectedServer, uri: uri, timeout: timeout,
                            endpoint: page.url, makeExchange: {
            let answer = try await resolve(page)
            try Task.checkCancellation()
            let address = try AIPublicWebPage.address(from: answer)
            return { message in try await exchange(message, address: address) }
        })
    }

    private static let limit = AIMCPResourceReader.maximumReplyBytes
    private static let headerLimit = 8192

    private func exchange(_ message: Data, address: String) async throws -> Data? {
        try Task.checkCancellation()
        try AIPublicWebPage.rejectLocalInterface(address)
        guard message.count <= 8192,
              let envelope = try? JSONDecoder().decode([String: AIToolValue].self, from: message),
              case .string(let method) = envelope["method"],
              ["initialize", "notifications/initialized", "resources/read"].contains(method) else { throw Failure.invalidResponse }
        var arguments = ["-q", "--silent", "--no-buffer", "--include", "--http1.1", "--ipv4", "--globoff",
                         "--proto", "=https", "--tlsv1.2", "--path-as-is", "--disallow-username-in-url",
                         "--proxy", "", "--noproxy", "*", "--max-redirs", "0",
                         "--resolve", "\(page.host):443:\(address)", "--connect-timeout", "3", "--max-time", "5",
                         "--max-filesize", String(Self.limit), "--header", "Expect:", "--header", "Content-Type: application/json",
                         "--header", "Accept: application/json, text/event-stream", "--data-binary", "@-"]
        if method != "initialize" { arguments += ["--header", "MCP-Protocol-Version: " + AIMCPResourceReader.version] }
        arguments += ["--url", page.url.absoluteString]
        var response = Response(notification: method == "notifications/initialized", id: envelope["id"])
        do {
            let bytes = try await run(arguments, message) { try response.consume($0); return response.event != nil }
            try Task.checkCancellation()
            try response.consume(bytes)
            return try response.finish(bytes)
        } catch is AIBoundedProcess.Timeout { throw AIMCPResourceReader.Failure.timeout }
    }

    private struct Response {
        let notification: Bool
        let id: AIToolValue?
        var start: Int?
        var scanned = 0
        var sse = false
        var decoder = AISSEEventDecoder()
        var event: Data?

        mutating func consume(_ bytes: Data) throws {
            guard event == nil else { return }
            if start == nil {
                guard let boundary = bytes.range(of: Data("\r\n\r\n".utf8)) else {
                    guard bytes.count < headerLimit else { throw Failure.responseTooLarge }
                    return
                }
                guard boundary.upperBound <= headerLimit,
                      let header = String(data: bytes[..<boundary.lowerBound], encoding: .isoLatin1) else { throw Failure.invalidResponse }
                let lines = header.components(separatedBy: "\r\n")
                let status = lines.first?.split(separator: " ") ?? []
                guard status.count >= 2, status[0] == "HTTP/1.1" || status[0] == "HTTP/1.0",
                      status[1] == (notification ? "202" : "200") else { throw Failure.invalidResponse }
                var fields: [String: String] = [:]
                for line in lines.dropFirst() {
                    guard let at = line.firstIndex(of: ":"), line.first?.isWhitespace == false else { throw Failure.invalidResponse }
                    let name = line[..<at].lowercased()
                    if name == "mcp-session-id" { throw Failure.unsupportedSession }
                    guard ["content-type", "content-length", "content-encoding"].contains(name) else { continue }
                    guard fields[name] == nil else { throw Failure.invalidResponse }
                    fields[name] = line[line.index(after: at)...].trimmingCharacters(in: .whitespaces).lowercased()
                }
                if let length = fields["content-length"] {
                    guard let count = Int(length), (0...(notification ? 0 : limit)).contains(count) else { throw Failure.responseTooLarge }
                }
                guard fields["content-encoding"] == nil || fields["content-encoding"] == "identity" else { throw Failure.invalidResponse }
                let mime = fields["content-type"]?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces)
                guard notification || mime == "application/json" || mime == "text/event-stream" else { throw Failure.invalidResponse }
                sse = mime == "text/event-stream"
                start = boundary.upperBound
                scanned = boundary.upperBound
            }
            guard let start, bytes.count - start <= (notification ? 0 : limit) else { throw Failure.responseTooLarge }
            if sse {
                for byte in bytes[scanned...] {
                    scanned += 1
                    if let data = try decoder.consume(byte) {
                        guard let reply = try? JSONDecoder().decode([String: AIToolValue].self, from: data),
                              reply["jsonrpc"] == .string("2.0"), reply["id"] == id, reply["method"] == nil,
                              reply["result"] != nil || reply["error"] != nil else { throw Failure.invalidResponse }
                        event = data
                        return
                    }
                }
            }
        }

        func finish(_ bytes: Data) throws -> Data? {
            guard let start else { throw Failure.invalidResponse }
            if notification { return nil }
            if let event { return event }
            guard !sse, bytes.count > start else { throw Failure.invalidResponse }
            return Data(bytes[start...])
        }
    }
}
