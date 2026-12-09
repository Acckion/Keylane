import Combine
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
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
        let prompt = "synthetic input"
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ReviewedAITransportFixture.self]
        cfg.httpAdditionalHeaders = ["X-Ambient-Fixture": "must not send"]
        let runtime = AIRuntime(configuration: cfg)
        let live = OSAllocatedUnfairLock(initialState: true)
        let keyReads = OSAllocatedUnfairLock(initialState: 0)
        let read: @Sendable (AIConnection) -> String? = { _ in keyReads.withLock { $0 += 1 }; return nil }
        @MainActor func generate(_ connection: AIConnection, using key: @escaping @Sendable (AIConnection) throws -> String? = { _ in nil }) async throws -> String {
            let bridge = MacOSReviewedAIAsk(recipient: recipient, approve: { _ in true }, provideApproved: { approval in
                try await runtime.generateReviewedExtensionText(approval: approval, selected: connection, readKey: key)
            })
            return try await bridge.ask(prompt, commandID: "fixture", installation: installation,
                isCurrent: { live.withLock { $0 } }, isVisible: { true }).text
        }
        let approvedText = try await generate(selected, using: read)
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
            body["stream"] as? Bool == false && body["messages"] as? [[String: String]] == [["role": "user", "content": prompt]])

        var otherPath = selected; otherPath.endpoint = "https://reviewed.fixture.invalid/alternate"
        var otherModel = selected; otherModel.model = "other"
        var extra = selected; extra.additionalParametersJSON = #"{"temperature":1}"#
        for mismatch in [otherPath, otherModel, extra] {
            do {
                _ = try await generate(mismatch, using: read)
                preconditionFailure("Unapproved policy change")
            } catch MacOSReviewedAIAsk.Failure.unavailable {}
        }
        live.withLock { $0 = false }
        do {
            _ = try await generate(selected, using: read)
            preconditionFailure("Unapproved send")
        } catch MacOSReviewedAIAsk.Failure.unavailable {}
        precondition(ReviewedAITransportFixture.observed.withLock { $0.count } == 1 && keyReads.withLock { $0 } == 1)
        live.withLock { $0 = true }
        do {
            _ = try await generate(selected) { _ in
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
            _ = try await generate(selected, using: read)
            preconditionFailure("Redirect response passed as success")
        } catch AIResponseError.http(307) {}
        ReviewedAITransportFixture.status.withLock { $0 = 200 }
        ReviewedAITransportFixture.body.withLock {
            $0 = Data(#"{"choices":[{"message":{"role":"assistant","content":"synthetic answer","tool_calls":[{"id":"fixture","type":"function","function":{"name":"fixture","arguments":"{}"}}]}}]}"#.utf8)
        }
        do {
            _ = try await generate(selected, using: read)
            preconditionFailure("Mixed text and tool request accepted")
        } catch AIResponseError.toolsUnavailable {}
        ReviewedAITransportFixture.body.withLock { $0 = Data(repeating: 32, count: 65_537) }
        do {
            _ = try await generate(selected, using: read)
            preconditionFailure("Response exceeded the transport limit")
        } catch AIResponseError.tooLarge {}
        ReviewedAITransportFixture.body.withLock { $0 = ReviewedAITransportFixture.normalBody }
        ReviewedAITransportFixture.beforeResponse.withLock { $0 = { live.withLock { $0 = false } } }
        do {
            _ = try await generate(selected, using: read)
            preconditionFailure("Revoked reply was delivered")
        } catch is CancellationError {}
        print("PASS reviewed extension HTTP fixture: exact target/payload, no ambient credentials or options, no redirect, tools and oversized replies rejected, stale send and delivery rejected")
    } catch { fatalError("Reviewed AI transport fixture failed: \(error)") }
    reviewedAITransportFinished = true
}
wait("Reviewed AI transport fixture") { reviewedAITransportFinished }

var reviewedAIApplicationFinished = false
Task { @MainActor in
    do {
        ReviewedAITransportFixture.beforeResponse.withLock { $0 = nil }
        ReviewedAITransportFixture.observed.withLock { $0.removeAll() }
        let primary = AIConnection(endpoint: "https://reviewed.fixture.invalid/v1", model: "primary")
        let mapped = AIConnection(endpoint: "https://other.fixture.invalid/v1", model: "mapped")
        let alias = "raycast-sdk:OpenAI_GPT-4.1_mini"
        let config = AIConfiguration.State(enabled: true, connections: [primary, mapped], selectedID: mapped.id)
        let changes = CurrentValueSubject<AIConfiguration.State, Never>(config)
        let selection = AIReviewedExtensionRequest.Selection(defaultID: primary.id, aliases: [alias: mapped.id])
        let mappedOnly = AIReviewedExtensionRequest.Selection.authorized(connectionID: mapped.id, modelSelector: alias)
        precondition(mappedOnly.defaultID == nil && mappedOnly.aliases == [alias: mapped.id])
        let defaultOnly = AIReviewedExtensionRequest.Selection.authorized(connectionID: primary.id, modelSelector: nil)
        precondition(defaultOnly.defaultID == primary.id && defaultOnly.aliases.isEmpty)
        let broker = AIToolApprovalBroker()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ReviewedAITransportFixture.self]
        let runtime = AIRuntime(configuration: cfg)
        let keyReads = OSAllocatedUnfairLock(initialState: [UUID]())
        let read: @Sendable (AIConnection) -> String? = { connection in keyReads.withLock { $0.append(connection.id) }; return nil }
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 2)

        precondition(AIReviewedExtensionRequest(state: config, changes: changes.eraseToAnyPublisher(), selection: .init(),
            extensionTitle: "Fixture", commandTitle: "Test", broker: broker, runtime: runtime, readKey: read) == nil)
        let composition = AIReviewedExtensionRequest(state: config, changes: changes.eraseToAnyPublisher(), selection: selection,
            extensionTitle: "Fixture", commandTitle: "Test", broker: broker, runtime: runtime, readKey: read)!
        let bridge = composition.bridge
        @MainActor func ask(_ alias: String? = nil) -> Task<String, Error> {
            Task { @MainActor in
                try await bridge.ask("exact text", modelSelector: alias, commandID: "fixture", installation: installation,
                    isCurrent: { true }, isVisible: { true }).text
            }
        }
        @MainActor func pending() async throws -> AIToolApproval {
            for _ in 0..<100 {
                if let item = broker.pending { return item }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw MacOSReviewedAIAsk.Failure.timedOut
        }
        do {
            _ = try await ask("raycast-sdk:OpenAI_GPT-4o").value
            preconditionFailure("Unmapped model was accepted")
        } catch MacOSReviewedAIAsk.Failure.modelUnavailable {}
        precondition(broker.pending == nil)
        let denied = ask()
        let defaultPrompt = try await pending()
        precondition(defaultPrompt.arguments.contains(primary.completionURL!.absoluteString))
        precondition(defaultPrompt.arguments.contains("exact text"))
        broker.resolve(defaultPrompt.id, allow: false)
        do {
            _ = try await denied.value
            preconditionFailure("Denied request was dispatched")
        } catch MacOSReviewedAIAsk.Failure.denied {}
        precondition(keyReads.withLock { $0.isEmpty } && ReviewedAITransportFixture.observed.withLock { $0.isEmpty })

        let approved = ask(alias)
        let mappedPrompt = try await pending()
        precondition(mappedPrompt.arguments.contains(mapped.completionURL!.absoluteString) && mappedPrompt.arguments.contains("mapped"))
        broker.resolve(defaultPrompt.id, allow: true)
        precondition(broker.pending?.id == mappedPrompt.id && keyReads.withLock { $0.isEmpty })
        broker.resolve(mappedPrompt.id, allow: true)
        let received = try await approved.value
        precondition(received == "synthetic answer")
        precondition(keyReads.withLock { $0 } == [mapped.id] && ReviewedAITransportFixture.observed.withLock { $0.map(\.url) } == [mapped.completionURL])

        let restricted = AIReviewedExtensionRequest(state: config, changes: changes.eraseToAnyPublisher(), selection: mappedOnly,
            extensionTitle: "Fixture", commandTitle: "Explicit Model", broker: AIToolApprovalBroker(), runtime: runtime, readKey: read)!
        do {
            _ = try await restricted.bridge.ask("must not send", commandID: "fixture", installation: installation,
                isCurrent: { true }, isVisible: { true })
            preconditionFailure("Explicit model permission fell back on implicit default")
        } catch MacOSReviewedAIAsk.Failure.unavailable {}
        restricted.retire()
        precondition(keyReads.withLock { $0 } == [mapped.id] && ReviewedAITransportFixture.observed.withLock { $0.count } == 1)

        let stale = ask()
        let stalePrompt = try await pending()
        var disabled = config
        disabled.enabled = false
        changes.send(disabled)
        changes.send(config)
        broker.resolve(stalePrompt.id, allow: true)
        do {
            _ = try await stale.value
            preconditionFailure("Old approval survived configuration change")
        } catch is CancellationError {} catch MacOSReviewedAIAsk.Failure.denied {}
        do {
            _ = try await ask().value
            preconditionFailure("Retired visit became active again")
        } catch MacOSReviewedAIAsk.Failure.unavailable {}
        precondition(keyReads.withLock { $0 } == [mapped.id] && ReviewedAITransportFixture.observed.withLock { $0.count } == 1)
        composition.retire()
        let grantChanges = CurrentValueSubject<Bool, Never>(true)
        let receiptCurrent = OSAllocatedUnfairLock(initialState: true)
        let gated = AIReviewedExtensionRequest(state: config, changes: changes.eraseToAnyPublisher(), selection: selection,
            extensionTitle: "Fixture", commandTitle: "Test", broker: broker, runtime: runtime,
            authorization: grantChanges.eraseToAnyPublisher(),
            verifyAuthorization: { receiptCurrent.withLock { $0 } }, readKey: read)!
        @MainActor func askWithGrant() -> Task<MacOSReviewedAIAsk.Answer, Error> {
            Task { @MainActor in
                try await gated.bridge.ask("protected receipt", commandID: "fixture", installation: installation,
                                           isCurrent: { true }, isVisible: { true })
            }
        }

        let pendingRevocation = askWithGrant()
        let revokedApproval = try await pending()
        receiptCurrent.withLock { $0 = false }
        broker.resolve(revokedApproval.id, allow: true)
        do {
            _ = try await pendingRevocation.value
            preconditionFailure("An invalid receipt dispatched the request")
        } catch is CancellationError {}
        precondition(keyReads.withLock { $0 } == [mapped.id])
        do {
            _ = try await askWithGrant().value
            preconditionFailure("An invalid receipt reached approval")
        } catch MacOSReviewedAIAsk.Failure.denied {}
        precondition(broker.pending == nil)

        receiptCurrent.withLock { $0 = true }
        let queued = askWithGrant()
        let queuedApproval = try await pending()
        broker.resolve(queuedApproval.id, allow: true)
        let queuedAnswer = try await queued.value
        grantChanges.send(false)
        grantChanges.send(true)
        precondition(!queuedAnswer.isCurrent())
        do {
            _ = try await askWithGrant().value
            preconditionFailure("The old visit resumed after grant restoration")
        } catch MacOSReviewedAIAsk.Failure.unavailable {}
        gated.retire()
        print("PASS reviewed extension application composition: explicit models, single native approval, stale selection, approval and installation grants rejected")
    } catch { fatalError("Reviewed AI application composition fixture failed: \(error)") }
    reviewedAIApplicationFinished = true
}
wait("Reviewed AI application composition fixture") { reviewedAIApplicationFinished }
