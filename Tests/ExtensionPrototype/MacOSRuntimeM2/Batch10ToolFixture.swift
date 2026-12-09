import Darwin
import Foundation
import KeylaneCore
import os

enum Batch10ToolFixture {
    enum Failure: Error { case expected(String) }
    @MainActor static func run(_ mode: String, driver: MacOSRestrictedNoViewDriver) async throws {
        let timeoutCase = mode == "timeout" || mode == "async-timeout"
        let looping = ["revoke", "cancel", "timeout", "async-timeout"].contains(mode)
        let script: String = switch mode {
        case "async-allowed": """
            (async input => {
                await 0;
                const value = await Promise.resolve(input.value);
                Promise.prototype.then = () => { throw new Error("guest override"); };
                return "synthetic:" + value;
            })
            """
        case "async-rejected": "(async () => { await 0; throw new Error('synthetic-only'); })"
        case "async-pending": "(() => new Promise(() => {}))"
        case "async-non-string": "(async () => ({ text: 'not a primitive string' }))"
        case "async-too-large": "(async () => 'x'.repeat(8193))"
        case "thenable": "(() => ({ then(resolve) { resolve('must not run'); } }))"
        case "async-timeout": "(async () => { await 0; while (true) {} })"
        case "revoke", "cancel", "timeout": "(() => { while (true) {} })"
        default: """
            (input => {
                if (typeof require !== "undefined" || typeof fetch !== "undefined"
                    || typeof process !== "undefined" || typeof __keylane !== "undefined")
                    throw new Error("unexpected ambient capability");
                return "synthetic:" + input.value;
            })
            """
        }
        let source = Data(script.utf8)
        let child = OSAllocatedUnfairLock(initialState: Optional<pid_t>.none)
        let finished = OSAllocatedUnfairLock(initialState: false)
        let executionError = OSAllocatedUnfairLock(initialState: Optional<String>.none)
        let timedOut = OSAllocatedUnfairLock(initialState: false)
        let registry = MacOSReviewedExtensionAITools(timeout: timeoutCase ? .milliseconds(900) : .seconds(5))
        let manifest = Data(#"{"tools":[{"name":"fixture","title":"Fixture tool","description":"First-party synthetic computation"}]}"#.utf8)
        guard let declaration = try MacOSReviewedExtensionAITools.Declaration.parse(manifest).first else { throw Failure.expected("manifest") }
        let entry = MacOSReviewedExtensionAITools.Entry(installation: UUID(), generation: 1,
            name: declaration.name, artifactDigest: mode == "wrong-digest" ? String(repeating: "0", count: 64) : MacOSExtensionBuild.hash(source))
        try await registry.register(entry, declaration: declaration, parameters: [
            .init("value", description: "Synthetic input", kind: .string(maximumLength: 32))
        ]) { arguments in
            defer { finished.withLock { $0 = true } }
            do {
                return try await driver.runTool(bytes: source, entry: entry, arguments: arguments) { pid in
                    child.withLock { $0 = pid }
                }
            } catch {
                executionError.withLock { $0 = String(describing: error) }
                throw error
            }
        }
        await registry.setGranted(true, for: entry)
        guard let offer = await registry.offers(for: entry.installation).first else { throw Failure.expected("offer") }
        var registration = AIReviewedExtensionTool.registration(offer: offer, registry: registry)
        if timeoutCase {
            // Verify the timeout is reported by the registry, not an unrelated
            // helper failure that also happens to produce a generic UI error.
            let prepare = registration.prepare
            registration.prepare = { call, recipient in
                guard let prepared = try await prepare?(call, recipient) else { throw Failure.expected("prepared timeout") }
                return .init(displayArguments: prepared.displayArguments, approvalArguments: prepared.approvalArguments,
                    resultIsCurrent: prepared.resultIsCurrent, impact: prepared.impact, perform: {
                        do { return try await prepared.perform() }
                        catch MacOSReviewedExtensionAITools.Failure.timedOut {
                            timedOut.withLock { $0 = true }
                            throw MacOSReviewedExtensionAITools.Failure.timedOut
                        }
                    })
            }
        }
        let broker = AIToolApprovalBroker()
        let recipient = AIToolRecipient(destination: "fixture.invalid", model: "synthetic-model")
        let run = try AIToolRun(registrations: [registration], recipient: mode == "no-recipient" ? nil : recipient,
            isCurrent: { true }, approveRequest: { [broker] context in await broker.request(context) })
        let call = try AIToolCall(id: "synthetic-call", name: offer.definition.name, arguments: ["value": .string("fixture input")])
        let operation = Task { try await run.execute(call, scope: "synthetic") { event in
            if mode == "revoke-publication",
               case .tool(_, _, _, .completed) = event {
                await registry.setGranted(false, for: entry)
            }
        } }
        defer { operation.cancel(); broker.cancel() }
        if mode != "no-recipient" {
            for _ in 0..<200 {
                if broker.pending != nil { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard let pending = broker.pending, pending.title == "Fixture tool",
                  pending.arguments.contains("fixture input"), pending.arguments.contains("fixture.invalid"),
                  pending.arguments.contains("synthetic-model"), child.withLock({ $0 }) == nil
            else { throw Failure.expected("native recipient and exact input") }
            if mode == "stale" {
                await registry.setGranted(false, for: entry)
                await registry.setGranted(true, for: entry)
            }
            broker.resolve(UUID(), allow: true)
            guard broker.pending?.id == pending.id else { throw Failure.expected("stale button") }
            broker.resolve(pending.id, allow: mode != "denied")
        }
        if looping {
            for _ in 0..<200 {
                if child.withLock({ $0 }) != nil { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard child.withLock({ $0 }) != nil else { throw Failure.expected("signed helper never started") }
            if mode == "cancel" { operation.cancel() }
            if mode == "revoke" { await registry.setGranted(false, for: entry) }
        }
        let outcome = await operation.result
        if let pid = child.withLock({ $0 }) {
            // This exact child must already have been reaped by the supervisor.
            guard waitpid(pid, nil, WNOHANG) == -1 && errno == ECHILD else { throw Failure.expected("signed helper not reaped") }
        }
        switch mode {
        case "allowed", "async-allowed":
            guard try outcome.get().text == "synthetic:fixture input", finished.withLock({ $0 })
            else { throw Failure.expected("signed output: \(executionError.withLock { $0 } ?? "no execution error")") }
            try await run.validateCurrent()
            await registry.uninstall(entry.installation)
            do { try await run.validateCurrent(); throw Failure.expected("old result could be published") }
            catch is CancellationError {}
        case "cancel", "revoke", "revoke-publication":
            guard case .failure(let error) = outcome, error is CancellationError, finished.withLock({ $0 })
            else { throw Failure.expected("cancellation before result and after reap") }
        case "timeout", "async-timeout":
            guard try outcome.get().isError, timedOut.withLock({ $0 }), finished.withLock({ $0 })
            else { throw Failure.expected("timeout before result and after reap") }
        case "async-rejected", "async-pending", "async-non-string", "async-too-large", "thenable":
            let result = try outcome.get()
            guard result.isError, !result.text.contains("synthetic-only"), child.withLock({ $0 }) != nil,
                  finished.withLock({ $0 }) else { throw Failure.expected("invalid async result accepted") }
        case "denied", "stale", "wrong-digest", "no-recipient":
            guard try outcome.get().isError, child.withLock({ $0 }) == nil else { throw Failure.expected("fail closed before spawn") }
        default: throw Failure.expected("unknown case")
        }
    }
}
