import Foundation
import os
import XCTest
@testable import KeylaneCore

final class MacOSReviewedAIAskTests: XCTestCase {
    func testModelSymbolsMatchFrozenBatchNamesWithoutPromisingProviderIDs() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let csv = try String(contentsOf: root.appendingPathComponent("docs/MACOS-RAYCAST-API-BATCHES.csv"), encoding: .utf8)
        let prefix = "10,@raycast/api,AI.Model."
        let names = csv.split(whereSeparator: \.isNewline).filter { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count).prefix(while: { $0 != "," })) }
        XCTAssertEqual(names.count, 182)
        XCTAssertEqual(MacOSReviewedAIModels.symbols, names.sorted())
        XCTAssertTrue(MacOSReviewedAIModels.recognizes("raycast-sdk:OpenAI_GPT-4.1_mini"))
        XCTAssertFalse(MacOSReviewedAIModels.recognizes("gpt-4.1-mini"))
    }

    @MainActor func testOnlyAnExplicitHostMappingCanResolveASelector() async throws {
        let standard = try XCTUnwrap(MacOSReviewedAIAsk.Recipient(endpoint: URL(string: "https://default.fixture.invalid")!, model: "default"))
        let mapped = try XCTUnwrap(MacOSReviewedAIAsk.Recipient(endpoint: URL(string: "https://mapped.fixture.invalid")!, model: "mapped"))
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 8)
        let alias = "raycast-sdk:OpenAI_GPT-4.1_mini"
        let absent = "raycast-sdk:OpenAI_GPT-4o"
        let invalid = "provider-model"
        var approved: [MacOSReviewedAIAsk.Request] = [], sent: [MacOSReviewedAIAsk.Request] = []
        let bridge = MacOSReviewedAIAsk(recipient: standard, modelMappings: [alias: mapped, invalid: mapped],
            approve: { approved.append($0); return true }, provide: { sent.append($0); return "fake" })
        for selector in [absent, invalid] {
            do {
                _ = try await bridge.ask("synthetic", modelSelector: selector, commandID: "fixture", installation: installation,
                                         isCurrent: { true }, isVisible: { true })
                XCTFail("Explicit selector fell back")
            } catch MacOSReviewedAIAsk.Failure.modelUnavailable {}
        }
        XCTAssertTrue(approved.isEmpty)
        XCTAssertTrue(sent.isEmpty)
        let answer = try await bridge.ask("synthetic", modelSelector: alias, commandID: "fixture", installation: installation,
                                          isCurrent: { true }, isVisible: { true })
        XCTAssertEqual(approved, sent)
        XCTAssertEqual(sent.map(\.recipient), [mapped])
        bridge.updateRoutes(defaultRecipient: standard, modelMappings: [alias: standard])
        XCTAssertFalse(answer.isCurrent())
    }

    @MainActor func testQueuedReplyIsRetiredBeforeDeliveryEvenAfterSameRecipientIsReenabled() async throws {
        let recipient = try XCTUnwrap(MacOSReviewedAIAsk.Recipient(endpoint: URL(string: "https://fixture.invalid/answer")!, model: "fixture"))
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 7)
        let bridge = MacOSReviewedAIAsk(recipient: recipient, approve: { _ in true }, provide: { $0.prompt })
        let ticket = OSAllocatedUnfairLock(initialState: true)
        let answer = try await bridge.ask("synthetic input", commandID: "fixture", installation: installation,
                                          isCurrent: { ticket.withLock { $0 } }, isVisible: { true })
        let queued = MacOSReviewedDataBroker.Reply(id: 1, status: 200, body: Data(answer.text.utf8), publication: answer.isCurrent)
        XCTAssertEqual(queued.checkedForDelivery().body, Data("synthetic input".utf8))
        bridge.revoke()
        bridge.updateRecipient(recipient)
        XCTAssertNil(queued.checkedForDelivery().body)
        XCTAssertEqual(queued.checkedForDelivery().error, "unavailable")
        let next = try await bridge.ask("new", commandID: "fixture", installation: installation,
                                        isCurrent: { ticket.withLock { $0 } }, isVisible: { true })
        ticket.withLock { $0 = false }
        XCTAssertFalse(next.isCurrent())
    }

    @MainActor func testApprovalMayBeClaimedOnlyOnceAndExpiresWhenProviderFinishes() async throws {
        let recipient = try XCTUnwrap(MacOSReviewedAIAsk.Recipient(endpoint: URL(string: "https://fixture.invalid/answer")!, model: "fixture"))
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
        var captured: MacOSReviewedAIAsk.ApprovedRequest?
        let bridge = MacOSReviewedAIAsk(recipient: recipient, approve: { $0.prompt == "allowed" }, provideApproved: {
            XCTAssertTrue($0.isCurrent())
            XCTAssertTrue($0.claimDispatch())
            XCTAssertFalse($0.claimDispatch())
            captured = $0
            return "answer"
        })

        do {
            _ = try await bridge.ask("denied", commandID: "fixture", installation: installation,
                                     isCurrent: { true }, isVisible: { true })
            XCTFail("Denied request entered provider")
        } catch MacOSReviewedAIAsk.Failure.denied {}
        XCTAssertNil(captured)
        let answer = try await bridge.ask("allowed", commandID: "fixture", installation: installation,
                                          isCurrent: { true }, isVisible: { true })
        XCTAssertEqual(answer.text, "answer")
        let finished = try XCTUnwrap(captured)
        XCTAssertFalse(finished.isCurrent())
        XCTAssertTrue(answer.isCurrent())
    }

    func testInvalidRecipientAndInjectedRequestFieldsFailClosed() throws {
        for raw in ["http://fixture.invalid/answer", "https://fixture.invalid/answer?secret=no",
                    "https://host:secret@fixture.invalid/answer", "https://fixture.invalid/answer#anchor"] {
            XCTAssertNil(MacOSReviewedAIAsk.Recipient(endpoint: try XCTUnwrap(URL(string: raw)), model: "fixture"))
        }
        let broker = MacOSReviewedDataBroker(transport: nil, authorized: { false })
        let decoder = JSONDecoder()
        func message(_ source: String) throws -> MacOSReviewedDataBroker.Command {
            try decoder.decode(MacOSReviewedDataBroker.Command.self, from: Data(source.utf8))
        }
        XCTAssertNoThrow(try broker.validate([message(#"{"kind":"aiAsk","id":1,"prompt":"synthetic"}"#)]))
        XCTAssertThrowsError(try broker.validate([message(#"{"kind":"aiAsk","id":1,"prompt":"synthetic","url":"https://other.invalid"}"#)]))
        XCTAssertThrowsError(try broker.validate([message(#"{"kind":"aiAsk","id":1,"prompt":"synthetic","headers":{"Authorization":"not allowed"}}"#)]))
        XCTAssertThrowsError(try broker.validate([message(#"{"kind":"aiAsk","id":1}"#)]))
    }
}
