import Foundation
import os
@testable import KeylaneCore

enum Batch10UseAIFixture {
    enum Failure: Error { case expectation(String) }

    @MainActor static func run(_ mode: String, driver: MacOSRestrictedNoViewDriver, scratch: URL) async throws {
        let bytes = try Data(contentsOf: scratch.appendingPathComponent("Batch10UseAI.js"))
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
        let receipt = StoreRuntimeBridge.Receipt(provenance: .init(installation: installation, entry: "src/use-ai.tsx",
            projectDigest: "", runtimeDigest: ""), artifactDigest: MacOSExtensionBuild.hash(bytes))
        let lifetime = OSAllocatedUnfairLock(initialState: true)
        var context = StoreGuestLaunchContext()
        context.mode = .view
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: installation, receipt: receipt,
            commandID: "extension:raycast:fixture/ai/hook", capabilities: mode == "no-grant" ? [MacOSReviewedViewSession.capability]
                : [MacOSReviewedViewSession.capability, MacOSReviewedAIAsk.capability],
            launchContext: context, macOSLease: lifetime, liveLease: { lifetime.withLock { $0 } })
        let mailbox = MacOSReviewedViewSession.Mailbox()
        let approval = AIToolApprovalBroker()
        let recipient = MacOSReviewedAIAsk.Recipient(endpoint: URL(string: "https://fixture.invalid/v1/completions")!, model: "fixture-model")!
        var approvals = [String](), calls = [String](), snapshots = [String]()
        var exited = false
        let ai = MacOSReviewedAIAsk(recipient: recipient, approve: { request in
            approvals.append(request.prompt)
            return await approval.request(title: "Synthetic useAI", arguments: request.prompt)
        }, provide: { request in
            calls.append(request.prompt)
            defer { exited = true }
            if ["change", "push", "unmount", "disable", "revoke", "close"].contains(mode) {
                // Deliberately try to return even after cancellation.
                try? await Task.sleep(for: .seconds(20))
                return "STALE"
            }
            return "answer-" + request.prompt
        })
        var latest: (MacOSReviewedViewSession.Detail, Int)?
        let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox, aiAsk: mode == "no-bridge" ? nil : ai) {
            latest = ($0, $1); snapshots.append($0.markdown)
        }
        let task = Task { try await driver.runView(bytes: bytes, ticket: ticket, presentation: presentation) }
        defer { task.cancel(); approval.cancel() }
        func wait(_ label: String, _ condition: () -> Bool) async throws {
            for _ in 0..<320 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            if let latest { throw Failure.expectation(label + " (last: " + latest.0.markdown + ")") }
            throw Failure.expectation(label + " (no view)")
        }
        func click(_ title: String) throws {
            guard let latest, let id = latest.0.actions.first(where: { $0.title == title })?.id else {
                throw Failure.expectation("missing action " + title)
            }
            mailbox.submit(.action(.action(id)), revision: latest.1)
        }
        func has(_ value: String) -> Bool { latest?.0.markdown == value }
        try await wait("initial disabled") { has("render=0|false|first|idle") }
        try click("Run")
        try await wait("disabled action settled") { snapshots.count >= 2 }
        try click("Enable")
        try await wait("enabled without dispatch") {
            has(mode == "no-bridge" ? "render=0|true|first|Reviewed AI bridge unavailable" : "render=0|true|first|idle")
        }
        guard approvals.isEmpty, calls.isEmpty else { throw Failure.expectation("automatic request") }
        try click("Render")
        try await wait("rerender") { latest?.0.markdown.hasPrefix("render=1|") == true }
        try click("Run")
        if mode == "no-bridge" {
            try await wait("unavailable stays explicit") { snapshots.count >= 5 }
            guard approvals.isEmpty, calls.isEmpty, has("render=1|true|first|Reviewed AI bridge unavailable") else {
                throw Failure.expectation("missing bridge produced a request")
            }
        } else {
            try await wait("first approval and loading") { approval.pending != nil && has("render=1|true|first|loading") }
            guard calls.isEmpty, approvals == ["first"], let pending = approval.pending else {
                throw Failure.expectation("duplicate or unapproved call")
            }
            if mode == "change-before-approval" {
                try click("Change")
                try await wait("parameter change retires approval") { has("render=1|true|second|idle") && approval.pending == nil }
                approval.resolve(pending.id, allow: true)
                guard calls.isEmpty else { throw Failure.expectation("previous prompt ran") }
            } else {
                approval.resolve(pending.id, allow: mode != "deny")
                if mode == "allow" || mode == "deny" {
                    try await wait("final state") {
                        has(mode == "allow" ? "render=1|true|first|answer-first" :
                            "render=1|true|first|Reviewed data request failed: unavailable")
                    }
                    if mode == "allow" {
                        try click("Render")
                        try await wait("preserved across rerender") { has("render=2|true|first|answer-first") }
                        guard calls == ["first"], approvals == ["first"] else { throw Failure.expectation("rerender resubmitted") }
                        try click("Run")
                        try await wait("fresh approval") { approval.pending != nil && approvals == ["first", "first"] }
                        approval.resolve(approval.pending!.id, allow: true)
                        try await wait("second final response") { has("render=2|true|first|answer-first") && calls == ["first", "first"] }
                        try click("Change and run")
                        try await wait("same-action input change invalidates queued dispatch") { has("render=2|true|second|idle") }
                        try click("Render")
                        try await wait("new prompt survives another renderer turn") { has("render=3|true|second|idle") }
                        guard approvals == ["first", "first"], calls == ["first", "first"], approval.pending == nil else {
                            throw Failure.expectation("same-action update sent stale prompt")
                        }
                    } else if !calls.isEmpty { throw Failure.expectation("denial reached provider") }
                } else {
                    try await wait("provider started") { calls == ["first"] }
                    switch mode {
                    case "change": try click("Change")
                    case "push": try click("Push")
                    case "unmount": try click("Unmount")
                    case "disable": try click("Disable")
                    case "revoke": ai.revoke(); ai.updateRecipient(recipient)
                    case "close": task.cancel()
                    default: throw Failure.expectation("unrecognized mode")
                    }
                    try await wait("provider cancelled") { exited }
                    switch mode {
                    case "change": try await wait("new input clean") { has("render=1|true|second|idle") }
                    case "push":
                        try await wait("pushed") { has("other-page") }
                        mailbox.submit(.action(.back), revision: latest!.1)
                        try await wait("return to clean page") { has("render=1|true|first|idle") }
                    case "unmount":
                        try await wait("unmounted") { has("unmounted") }
                        try click("Show")
                        try await wait("new mount clean") { has("render=1|false|first|idle") }
                    case "disable": try await wait("disabled again") { has("render=1|false|first|idle") }
                    case "revoke": try await wait("revocation cleared loading") { has("render=1|true|first|Reviewed data request failed: unavailable") }
                    default: break
                    }
                    guard approvals == ["first"], calls == ["first"], !snapshots.contains(where: { $0.contains("STALE") })
                    else { throw Failure.expectation("old response or automatic resend") }
                }
            }
        }
        if mode == "close" {
            guard case .failure = await task.result else { throw Failure.expectation("cancelled view remained open") }
        } else {
            guard let latest else { throw Failure.expectation("missing final snapshot") }
            mailbox.submit(.finish, revision: latest.1)
            try await task.value
        }
    }
}
