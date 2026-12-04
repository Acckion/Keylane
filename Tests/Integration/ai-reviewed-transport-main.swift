import os

// Uses an in-memory URLProtocol for every request, including unexpected URLs.
final class ReviewedAITransportFixture: URLProtocol {
    static let observed = OSAllocatedUnfairLock(initialState: [URLRequest]())
    static let beforeResponse = OSAllocatedUnfairLock(initialState: Optional<@Sendable () -> Void>.none)
    static let status = OSAllocatedUnfairLock(initialState: 200)
    static let normalBody = Data(#"{"choices":[{"message":{"role":"assistant","content":"synthetic answer"}}]}"#.utf8)
    static let body = OSAllocatedUnfairLock(initialState: normalBody)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let status = Self.status.withLock { $0 }
        let request = self.request
        Self.observed.withLock { $0.append(request) }
        Self.beforeResponse.withLock { $0 }?()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
            httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json", "Location": "/alternate"])!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body.withLock { $0 })
        client?.urlProtocolDidFinishLoading(self)
    }
}

var reviewedAITransportFinished = false
Task { @MainActor in
    do {
        let selected = AIConnection(endpoint: "https://reviewed.fixture.invalid/v1", model: "synthetic")
        let endpoint = selected.completionURL!
        let recipient = MacOSReviewedAIAsk.Recipient(endpoint: endpoint, model: selected.model)!
        let approved = MacOSReviewedAIAsk.Request(commandID: "fixture",
            installation: .init(id: UUID().uuidString, generation: 1), prompt: "synthetic input", modelSelector: nil, recipient: recipient)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ReviewedAITransportFixture.self]
        cfg.httpAdditionalHeaders = ["X-Ambient-Fixture": "must not send"]
        let runtime = AIRuntime(configuration: cfg)
        let live = OSAllocatedUnfairLock(initialState: true)
        let keyReads = OSAllocatedUnfairLock(initialState: 0)
        let read: @Sendable (AIConnection) -> String? = { _ in keyReads.withLock { $0 += 1 }; return nil }
        let authority: @Sendable () async -> Bool = { live.withLock { $0 } }
        let approvedText = try await runtime.generateReviewedExtensionText(approved: approved, selected: selected,
            isCurrent: authority, readKey: read)
        precondition(approvedText == "synthetic answer")
        let sent = ReviewedAITransportFixture.observed.withLock { $0 }
        precondition(sent.count == 1 && sent[0].url == endpoint && sent[0].httpMethod == "POST")
        precondition(sent[0].value(forHTTPHeaderField: "X-Ambient-Fixture") == nil)
        var sentBody = sent[0].httpBody ?? Data()
        if sentBody.isEmpty, let stream = sent[0].httpBodyStream {
            stream.open(); defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 1024)
            while true { let count = stream.read(&bytes, maxLength: bytes.count); if count <= 0 { break }; sentBody.append(contentsOf: bytes.prefix(count)) }
        }
        let body = try JSONSerialization.jsonObject(with: sentBody) as! [String: Any]
        precondition(Set(body.keys) == ["model", "stream", "messages"] && body["model"] as? String == selected.model &&
            body["stream"] as? Bool == false && body["messages"] as? [[String: String]] == [["role": "user", "content": approved.prompt]])

        var otherPath = selected; otherPath.endpoint = "https://reviewed.fixture.invalid/alternate"
        var otherModel = selected; otherModel.model = "other"
        var extra = selected; extra.additionalParametersJSON = #"{"temperature":1}"#
        for mismatch in [otherPath, otherModel, extra] {
            do {
                _ = try await runtime.generateReviewedExtensionText(approved: approved, selected: mismatch,
                    isCurrent: authority, readKey: read)
                preconditionFailure("Unapproved policy change")
            } catch MacOSReviewedAIAsk.Failure.unavailable {}
        }
        live.withLock { $0 = false }
        do {
            _ = try await runtime.generateReviewedExtensionText(approved: approved, selected: selected, isCurrent: authority, readKey: read)
            preconditionFailure("Unapproved send")
        } catch is CancellationError {}
        precondition(ReviewedAITransportFixture.observed.withLock { $0.count } == 1 && keyReads.withLock { $0 } == 1)
        live.withLock { $0 = true }
        do {
            _ = try await runtime.generateReviewedExtensionText(approved: approved, selected: selected, isCurrent: authority) { _ in
                live.withLock { $0 = false }
                return nil
            }
            preconditionFailure("Revoked during key lookup but still dispatched")
        } catch is CancellationError {}
        precondition(ReviewedAITransportFixture.observed.withLock { $0.count } == 1)
        live.withLock { $0 = true }

        let redirect = AIRedirectPolicy(allowsSameOriginRedirect: false)
        let isolated = URLSession(configuration: cfg)
        defer { isolated.invalidateAndCancel() }
        let task = isolated.dataTask(with: sent[0])
        let response = HTTPURLResponse(url: endpoint, statusCode: 307, httpVersion: nil, headerFields: nil)!
        let redirected = OSAllocatedUnfairLock(initialState: Optional<Bool>.none)
        redirect.urlSession(isolated, task: task, willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: endpoint.deletingLastPathComponent().appendingPathComponent("alternate"))) {
            let rejected = $0 == nil
            redirected.withLock { $0 = rejected }
        }
        precondition(redirected.withLock { $0 } == true)
        ReviewedAITransportFixture.status.withLock { $0 = 307 }
        do {
            _ = try await runtime.generateReviewedExtensionText(approved: approved, selected: selected, isCurrent: authority, readKey: read)
            preconditionFailure("Redirect response passed as success")
        } catch AIResponseError.http(307) {}
        ReviewedAITransportFixture.status.withLock { $0 = 200 }
        ReviewedAITransportFixture.body.withLock {
            $0 = Data(#"{"choices":[{"message":{"role":"assistant","content":"synthetic answer","tool_calls":[{"id":"fixture","type":"function","function":{"name":"fixture","arguments":"{}"}}]}}]}"#.utf8)
        }
        do {
            _ = try await runtime.generateReviewedExtensionText(approved: approved, selected: selected, isCurrent: authority, readKey: read)
            preconditionFailure("Mixed text and tool request accepted")
        } catch AIResponseError.toolsUnavailable {}
        ReviewedAITransportFixture.body.withLock { $0 = Data(repeating: 32, count: 65_537) }
        do {
            _ = try await runtime.generateReviewedExtensionText(approved: approved, selected: selected, isCurrent: authority, readKey: read)
            preconditionFailure("Response exceeded the transport limit")
        } catch AIResponseError.tooLarge {}
        ReviewedAITransportFixture.body.withLock { $0 = ReviewedAITransportFixture.normalBody }
        ReviewedAITransportFixture.beforeResponse.withLock { $0 = { live.withLock { $0 = false } } }
        do {
            _ = try await runtime.generateReviewedExtensionText(approved: approved, selected: selected, isCurrent: authority, readKey: read)
            preconditionFailure("Revoked reply was delivered")
        } catch is CancellationError {}
        print("PASS reviewed extension HTTP fixture: exact target/payload, no ambient credentials or options, no redirect, tools and oversized replies rejected, stale send and delivery rejected")
    } catch { fatalError("Reviewed AI transport fixture failed: \(error)") }
    reviewedAITransportFinished = true
}
wait("Reviewed AI transport fixture") { reviewedAITransportFinished }
