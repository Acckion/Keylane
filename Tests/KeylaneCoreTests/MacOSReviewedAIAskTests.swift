import Foundation
import os
import XCTest
@testable import KeylaneCore

final class MacOSReviewedAIAskTests: XCTestCase {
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
