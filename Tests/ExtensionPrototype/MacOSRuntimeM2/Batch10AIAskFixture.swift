import Foundation
import os
@testable import KeylaneCore

enum Batch10AIAskFixture {
    enum Failure: Error { case expectation(String) }

    @MainActor static func run(_ mode: String, driver: MacOSRestrictedNoViewDriver, scratch: URL) async throws {
        let runsSlowly = ["revoke", "cancel", "timeout", "mapped-revoke"].contains(mode)
        let expectsNoApproval = ["no-bridge", "no-grant", "unmapped", "unknown", "missing-symbol", "override-target"].contains(mode)
        let usesMapping = mode.hasPrefix("mapped")
        let bytes = try Data(contentsOf: scratch.appendingPathComponent("Batch10AIAsk.js"))
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
        let receipt = StoreRuntimeBridge.Receipt(provenance: .init(installation: installation, entry: "src/fixture.tsx",
            projectDigest: "", runtimeDigest: ""), artifactDigest: MacOSExtensionBuild.hash(bytes))
        let lifetime = OSAllocatedUnfairLock(initialState: true)
        var context = StoreGuestLaunchContext(arguments: ["mode": mode])
        context.mode = .view
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: installation, receipt: receipt,
            commandID: "extension:raycast:fixture/ai/ask", capabilities: mode == "no-grant" ? [MacOSReviewedViewSession.capability]
                : [MacOSReviewedViewSession.capability, MacOSReviewedAIAsk.capability],
            launchContext: context, macOSLease: lifetime, liveLease: { lifetime.withLock { $0 } })
        let mailbox = MacOSReviewedViewSession.Mailbox()
        let approval = AIToolApprovalBroker()
        let endpoint = URL(string: "https://first.fixture.invalid/v1/completions")!
        let recipient = MacOSReviewedAIAsk.Recipient(endpoint: endpoint, model: "synthetic-model")!
        let alias = "raycast-sdk:OpenAI_GPT-4.1_mini"
        let mapped = MacOSReviewedAIAsk.Recipient(endpoint: URL(string: "https://mapped.fixture.invalid/v1/completions")!,
                                                  model: "synthetic-explicit")!
        let expectedRecipient = usesMapping ? mapped : recipient
        var confirmations: [MacOSReviewedAIAsk.Request] = []
        var calls: [MacOSReviewedAIAsk.Request] = []
        var providerExited = false
        let ai = MacOSReviewedAIAsk(recipient: recipient, modelMappings: [alias: mapped],
                                    timeout: mode == "timeout" ? .milliseconds(150) : .seconds(5), approve: { request in
            confirmations.append(request)
            return await approval.request(.init(title: "Synthetic AI request",
                arguments: request.prompt + "\n" + request.recipient.endpoint.absoluteString + "\n" + request.recipient.model,
                impact: .init([.modelDisclosure])))
        }, provide: { request in
            calls.append(request)
            defer { providerExited = true }
            if runsSlowly { try await Task.sleep(for: .seconds(20)) }
            return "synthetic answer 中文"
        })
        var snapshots: [String] = []
        var clicked = false
        let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox, aiAsk: mode == "no-bridge" ? nil : ai) { detail, revision in
            snapshots.append(detail.markdown)
            switch detail.markdown {
            case "mount-denied":
                if !clicked, let id = detail.actions.first?.id {
                    clicked = true
                    mailbox.submit(.action(.action(id)), revision: revision)
                }
            case "mount-leaked", "ask-denied", "model-unavailable", "synthetic answer 中文":
                mailbox.submit(.finish, revision: revision)
            default: break
            }
        }
        let task = Task { try await driver.runView(bytes: bytes, ticket: ticket, presentation: presentation) }
        defer { task.cancel(); approval.cancel() }
        if !expectsNoApproval {
            for _ in 0..<300 {
                if approval.pending != nil { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard let pending = approval.pending,
                  pending.arguments == "synthetic prompt 中文\n\(expectedRecipient.endpoint.absoluteString)\n\(expectedRecipient.model)",
                  snapshots.contains("mount-denied"), confirmations.first?.installation == installation,
                  confirmations.first?.modelSelector == (usesMapping ? alias : nil),
                  confirmations.first?.commandID == ticket.commandID, calls.isEmpty else { throw Failure.expectation("native approval must bind exact request") }
            if mode == "change-endpoint" || mode == "change-model" {
                let next = MacOSReviewedAIAsk.Recipient(endpoint: mode == "change-endpoint" ?
                    URL(string: "https://second.fixture.invalid/v1/completions")! : endpoint,
                    model: mode == "change-model" ? "different-model" : recipient.model)
                ai.updateRecipient(next)
            }
            if mode == "mapped-route-change" {
                ai.updateRoutes(defaultRecipient: recipient, modelMappings: [alias: recipient])
            }
            approval.resolve(pending.id, allow: mode != "deny")
        }
        if runsSlowly {
            for _ in 0..<200 {
                if !calls.isEmpty { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard !calls.isEmpty else { throw Failure.expectation("provider did not start") }
            if mode == "revoke" || mode == "mapped-revoke" {
                ai.revoke()
                ai.updateRoutes(defaultRecipient: recipient, modelMappings: [alias: mapped])
            }
            if mode == "cancel" { task.cancel() }
        }
        let result = await task.result
        if mode == "cancel" {
            guard case .failure = result else { throw Failure.expectation("cancel must stop signed view") }
            for _ in 0..<200 {
                if providerExited { break }
                try await Task.sleep(for: .milliseconds(5))
            }
        } else {
            try result.get()
        }
        guard !snapshots.contains("mount-leaked") else { throw Failure.expectation("mount ran provider") }
        switch mode {
        case "allow", "mapped":
            guard confirmations == calls, calls.count == 1, calls.first?.recipient == expectedRecipient,
                  snapshots.last == "synthetic answer 中文" else {
                throw Failure.expectation("signed view did not receive final result")
            }
        case "no-bridge", "no-grant", "deny", "change-endpoint", "change-model", "mapped-route-change", "override-target":
            guard calls.isEmpty, snapshots.last == "ask-denied", confirmations.count == (expectsNoApproval ? 0 : 1)
            else { throw Failure.expectation("unauthorized request reached provider") }
        case "unmapped", "unknown", "missing-symbol":
            guard calls.isEmpty, confirmations.isEmpty, snapshots.last == "model-unavailable"
            else { throw Failure.expectation("unresolved selector fell back") }
        case "cancel", "revoke", "timeout", "mapped-revoke":
            guard calls.count == 1, providerExited, !snapshots.contains("synthetic answer 中文") else {
                throw Failure.expectation("stopped provider still published")
            }
        default: throw Failure.expectation("unknown fixture mode")
        }
    }
}
