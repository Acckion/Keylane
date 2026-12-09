import Foundation
import XCTest
import os
@testable import KeylaneCore

final class MacOSReviewedExtensionAIToolTests: XCTestCase {
    typealias Registry = MacOSReviewedExtensionAITools
    private let manifest = Data(#"{"commands":[],"tools":[{"name":"greet","title":"Greeting","description":"Produce a synthetic greeting."}]}"#.utf8)

    private func register(_ registry: Registry, installation: UUID = UUID(), generation: UInt64 = 1,
                          execute: @escaping Registry.Execute) async throws -> Registry.Entry {
        let declaration = try XCTUnwrap(Registry.Declaration.parse(manifest).first)
        let entry = Registry.Entry(installation: installation, generation: generation, name: declaration.name,
                                   artifactDigest: String(repeating: "a", count: 64))
        try await registry.register(entry, declaration: declaration, parameters: [
            .init("name", description: "Synthetic name", kind: .string(maximumLength: 8))
        ], execute: execute)
        return entry
    }

    private func offer(_ registry: Registry, _ entry: Registry.Entry) async throws -> Registry.Offer {
        let offers = await registry.offers(for: entry.installation)
        return try XCTUnwrap(offers.first)
    }

    private func call(_ offer: Registry.Offer, name: String = "Fixture") throws -> AIToolCall {
        try AIToolCall(id: UUID().uuidString, name: offer.definition.name, arguments: ["name": .string(name)])
    }

    func testManifestsDoNotDiscoverOrRunAnUnapprovedTool() async throws {
        let registry = Registry()
        let invocations = OSAllocatedUnfairLock(initialState: 0)
        let entry = try await register(registry) { args in
            invocations.withLock { $0 += 1 }
            guard case .string(let name) = args["name"] else { throw AIToolContractError.invalidArguments }
            return "Hello \(name)"
        }
        let cold = await registry.offers(for: entry.installation)
        XCTAssertTrue(cold.isEmpty)
        await registry.setGranted(true, for: entry)
        let active = try await offer(registry, entry)
        let request = try call(active)
        try AIToolCatalog([active.definition]).validate(request)
        do { _ = try await registry.invoke(active, call: request); XCTFail("Default execution must be denied") }
        catch Registry.Failure.denied {}
        XCTAssertEqual(invocations.withLock { $0 }, 0)
        let result = try await registry.invoke(active, call: request) { approval in
            approval.offer.entry == entry && approval.call == request
        }
        XCTAssertEqual(result.text, "Hello Fixture")
        XCTAssertNil(result.resourceSnapshot)
        XCTAssertEqual(invocations.withLock { $0 }, 1)
    }

    func testApprovalCannotCrossInstallationsOrSurviveToggleAndUpgrade() async throws {
        let registry = Registry()
        let executed = OSAllocatedUnfairLock(initialState: 0)
        let handler: Registry.Execute = { _ in executed.withLock { $0 += 1 }; return "synthetic" }
        let first = try await register(registry, execute: handler)
        let second = try await register(registry, execute: handler)
        await registry.setGranted(true, for: first)
        await registry.setGranted(true, for: second)
        let firstOffer = try await offer(registry, first)
        let secondOffer = try await offer(registry, second)
        XCTAssertNotEqual(firstOffer.definition.name, secondOffer.definition.name)
        do { _ = try await registry.invoke(firstOffer, call: call(secondOffer)) { _ in true }; XCTFail("Mixed installations") }
        catch AIToolContractError.unavailable {}
        do {
            _ = try await registry.invoke(firstOffer, call: call(firstOffer)) { _ in
                await registry.setGranted(false, for: first)
                await registry.setGranted(true, for: first)
                return true
            }
            XCTFail("Approval survived revocation")
        } catch AIToolContractError.unavailable {}
        let updated = try await register(registry, installation: first.installation, generation: 2, execute: handler)
        let cold = await registry.offers(for: updated.installation)
        XCTAssertTrue(cold.isEmpty)
        let stillActive = await registry.isCurrent(secondOffer)
        XCTAssertTrue(stillActive)
        await registry.uninstall(second.installation)
        let removed = await registry.isCurrent(secondOffer)
        XCTAssertFalse(removed)
        XCTAssertEqual(executed.withLock { $0 }, 0)
    }

    func testTimeoutCancellationAndLiveRevocationRetireWorker() async throws {
        for mode in ["timeout", "cancel", "revoke"] {
            let registry = Registry(timeout: mode == "timeout" ? .milliseconds(200) : .seconds(5))
            let state = OSAllocatedUnfairLock(initialState: (started: false, exited: false))
            let entry = try await register(registry) { _ in
                state.withLock { $0.started = true }
                defer { state.withLock { $0.exited = true } }
                try await Task.sleep(for: .seconds(30))
                return "must not escape"
            }
            await registry.setGranted(true, for: entry)
            let active = try await offer(registry, entry)
            let request = try call(active)
            let pending = Task { try await registry.invoke(active, call: request) { _ in true } }
            for _ in 0..<250 {
                if state.withLock({ $0.started }) { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            guard state.withLock({ $0.started }) else {
                pending.cancel()
                _ = await pending.result
                XCTFail("Worker did not start")
                continue
            }
            if mode == "cancel" { pending.cancel() }
            if mode == "revoke" { await registry.setGranted(false, for: entry) }
            do { _ = try await pending.value; XCTFail("Worker was not stopped") }
            catch Registry.Failure.timedOut { XCTAssertEqual(mode, "timeout") }
            catch is CancellationError { XCTAssertNotEqual(mode, "timeout") }
            XCTAssertTrue(state.withLock { $0.exited })
        }
    }

    func testRegistrationRejectsMismatchedRevisionDigestAndRetiredInstallation() async throws {
        let registry = Registry()
        let first = try await register(registry) { _ in "fixture" }
        await registry.setGranted(true, for: first)
        let saved = try await offer(registry, first)
        let manifest = Data(#"{"tools":[{"name":"sample","title":"Sample","description":"Synthetic fixture"}]}"#.utf8)
        let declaration = try XCTUnwrap(Registry.Declaration.parse(manifest).first)
        let mismatched = Registry.Entry(installation: first.installation, generation: first.generation,
            name: declaration.name, artifactDigest: String(repeating: "b", count: 64))
        do {
            try await registry.register(mismatched, declaration: declaration, parameters: []) { _ in "fixture" }
            XCTFail("Different artifact accepted for the same generation")
        } catch AIToolContractError.invalidDefinition {}
        let current = await registry.isCurrent(saved)
        XCTAssertTrue(current)
        await registry.uninstall(first.installation)
        do {
            _ = try await register(registry, installation: first.installation, generation: 2) { _ in "fixture" }
            XCTFail("Retired installation revived")
        } catch AIToolContractError.invalidDefinition {}
    }

    func testSchemaAndOutputBudgetRejectInputsWithoutEffects() async throws {
        let registry = Registry()
        let state = OSAllocatedUnfairLock(initialState: 0)
        let declaration = #"{"name":"greet","title":"Greeting","description":"Synthetic data"}"#
        XCTAssertThrowsError(try Registry.Declaration.parse(Data(("{\"tools\":[" + declaration + "," + declaration + "]}").utf8)))
        let entry = try await register(registry) { _ in
            state.withLock { $0 += 1 }
            return String(repeating: "X", count: 8193)
        }
        await registry.setGranted(true, for: entry)
        let active = try await offer(registry, entry)
        do {
            _ = try await registry.invoke(active, call: call(active, name: "unbounded synthetic")) { _ in true }
            XCTFail("Invalid arguments reached worker")
        } catch AIToolContractError.invalidArguments {}
        XCTAssertEqual(state.withLock { $0 }, 0)
        do {
            _ = try await registry.invoke(active, call: call(active)) { _ in true }
            XCTFail("Oversized result escaped")
        } catch AIToolContractError.invalidResult {}
        XCTAssertEqual(state.withLock { $0 }, 1)
    }
}
