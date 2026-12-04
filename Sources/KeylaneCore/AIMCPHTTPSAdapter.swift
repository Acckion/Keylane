import Foundation

/// Dormant until a host explicitly constructs a reader from an approved endpoint.
/// Stateless Streamable HTTP (2025-11-25), one bounded POST response at a time.
package struct AIMCPHTTPSAdapter: Sendable {
    enum Failure: Error, Equatable { case invalidEndpoint, invalidResponse, unsupportedSession, responseTooLarge }
    private let endpoint: URL
    private let protocolClasses: [AnyClass]?

    package init(endpoint: URL) throws {
        try self.init(endpoint: endpoint, protocolClasses: nil)
    }

    // Only isolated fixtures inject URLProtocol. Never accept a caller's session,
    // configuration, credential storage, headers, redirect rules or cookies.
    init(endpoint: URL, protocolClasses: [AnyClass]?) throws {
        guard let validated = try? AIPublicWebPage(["url": .string(endpoint.absoluteString)]) else {
            throw Failure.invalidEndpoint
        }
        self.endpoint = validated.url
        self.protocolClasses = protocolClasses
    }

    package func reader(expectedServer: String, uri: String, timeout: Duration = .seconds(5)) -> AIMCPResourceReader {
        AIMCPResourceReader(expectedServer: expectedServer, uri: uri, timeout: timeout, endpoint: endpoint) { request in
            try await exchange(request)
        }
    }

    private func exchange(_ message: Data) async throws -> Data? {
        try Task.checkCancellation()
        guard let envelope = try? JSONDecoder().decode([String: AIToolValue].self, from: message),
              case .string(let method) = envelope["method"],
              ["initialize", "notifications/initialized", "resources/read"].contains(method) else {
            throw Failure.invalidResponse
        }
        let notification = method == "notifications/initialized"
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.httpBody = message
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if method != "initialize" {
            request.setValue(AIMCPResourceReader.version, forHTTPHeaderField: "MCP-Protocol-Version")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 5
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        let session = URLSession(configuration: configuration, delegate: AIMCPHTTPPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, rawResponse) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            try Task.checkCancellation()
            guard let response = rawResponse as? HTTPURLResponse, response.url == endpoint,
                  response.statusCode == (notification ? 202 : 200) else { throw Failure.invalidResponse }
            guard response.value(forHTTPHeaderField: "MCP-Session-Id") == nil else { throw Failure.unsupportedSession }
            let limit = AIMCPResourceReader.maximumReplyBytes
            guard response.expectedContentLength <= (notification ? 0 : Int64(limit)) else {
                throw Failure.responseTooLarge
            }
            let mime = response.mimeType?.lowercased()
            guard notification || mime == "application/json" || mime == "text/event-stream" else {
                throw Failure.invalidResponse
            }
            var data = Data()
            var decoder = AISSEEventDecoder()
            var received = 0
            for try await byte in bytes {
                try Task.checkCancellation()
                guard !notification else { throw Failure.invalidResponse }
                guard received < limit else { throw Failure.responseTooLarge }
                received += 1
                if mime == "text/event-stream" {
                    // Empty priming events and comments are ignored by the framer.
                    // Never dispatch a server request, notification, or nested tool call.
                    if let payload = try decoder.consume(byte) {
                        guard let reply = try? JSONDecoder().decode([String: AIToolValue].self, from: payload),
                              reply["jsonrpc"] == .string("2.0"), reply["id"] == envelope["id"],
                              reply["method"] == nil, reply["result"] != nil || reply["error"] != nil else {
                            throw Failure.invalidResponse
                        }
                        return payload
                    }
                } else { data.append(byte) }
            }
            if notification { return nil }
            guard mime == "application/json", !data.isEmpty else { throw Failure.invalidResponse }
            return data
        } catch let error as URLError where error.code == .timedOut {
            throw AIMCPResourceReader.Failure.timeout
        }
    }
}

private final class AIMCPHTTPPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        rejectCredentials(challenge, completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        rejectCredentials(challenge, completionHandler)
    }

    private func rejectCredentials(_ challenge: URLAuthenticationChallenge,
                                   _ reply: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        reply(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
              ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}
