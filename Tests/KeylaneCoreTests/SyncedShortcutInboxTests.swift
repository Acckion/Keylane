import XCTest
@testable import KeylaneCore

/// Data and state only. activate callbacks are inert assertions, never ShortcutManager.
final class SyncedShortcutInboxTests: XCTestCase {
    private let command = "synthetic-test-action"
    private let original = Shortcut(key: 1, modifiers: 2048)
    private let first = Shortcut(key: 2, modifiers: 2048)
    private let second = Shortcut(key: 3, modifiers: 4096)
    private func fixture(_ bindings: [String: Shortcut]? = nil) throws -> (UserDefaults, SyncedShortcutInbox) {
        let suite = "org.keylane.tests.synced-shortcut-inbox." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(try SyncHash.encode(bindings ?? [command: original]), forKey: "shortcuts")
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return (defaults, SyncedShortcutInbox(defaults: defaults))
    }
    func testMissingPreferencesPreserveTheHostLauncherDefault() throws {
        let (defaults, inbox) = try fixture()
        defaults.removeObject(forKey: "shortcuts")
        XCTAssertEqual(try inbox.activeBindings(), ["launcher": .launcher])
        try inbox.receive(command: command, data: SyncHash.encode(first))
        XCTAssertNil(defaults.data(forKey: "shortcuts"))
        let pending = try XCTUnwrap(inbox.pending().first)
        let result = try inbox.approve(pending) { _ in }
        XCTAssertEqual(result["launcher"], .launcher)
        XCTAssertEqual(result[command], first)
    }
    func testReceiveQuarantinesAndApprovalPersistsOnlyTheExactLocalBinding() throws {
        let (defaults, inbox) = try fixture()
        let before = defaults.data(forKey: "shortcuts")
        try inbox.receive(command: command, data: SyncHash.encode(first))
        XCTAssertEqual(defaults.data(forKey: "shortcuts"), before)
        XCTAssertEqual(try inbox.activeBindings()[command], original)
        XCTAssertEqual(try inbox.wireBindings()[command], first)
        let pending = try XCTUnwrap(inbox.pending().first)
        XCTAssertEqual(pending.command, command); XCTAssertEqual(pending.shortcut, first)
        var callbacks = 0
        let approved = try inbox.approve(pending) { bindings in
            callbacks += 1; XCTAssertEqual(bindings[self.command], self.first)
        }
        XCTAssertEqual(callbacks, 1); XCTAssertEqual(approved[command], first)
        let restarted = SyncedShortcutInbox(defaults: defaults)
        XCTAssertTrue(try restarted.pending().isEmpty)
        XCTAssertEqual(try restarted.activeBindings()[command], first)
        XCTAssertEqual(try restarted.wireBindings()[command], first)
        XCTAssertThrowsError(try restarted.approve(pending) { _ in XCTFail("replayed approval") })
        let (_, receiver) = try fixture()
        try receiver.receive(command: command, data: SyncHash.encode(try restarted.wireBindings()[command]!))
        XCTAssertEqual(try receiver.activeBindings()[command], original)
        XCTAssertEqual(try receiver.pending().count, 1)
    }
    func testChangedDeletedAndReintroducedProposalRejectsOldApprovalWithoutActivation() throws {
        let (_, inbox) = try fixture()
        try inbox.receive(command: command, data: SyncHash.encode(first))
        let old = try XCTUnwrap(inbox.pending().first)
        try inbox.receive(command: command, data: SyncHash.encode(second))
        XCTAssertThrowsError(try inbox.approve(old) { _ in XCTFail("stale changed approval") })
        try inbox.receive(command: command, data: nil)
        let deletion = try XCTUnwrap(inbox.pending().first)
        XCTAssertNil(deletion.shortcut)
        XCTAssertEqual(try inbox.activeBindings()[command], original)
        try inbox.receive(command: command, data: SyncHash.encode(first))
        XCTAssertThrowsError(try inbox.approve(old) { _ in XCTFail("ABA approval") })
        XCTAssertThrowsError(try inbox.approve(deletion) { _ in XCTFail("stale removal") })
        let latest = try XCTUnwrap(inbox.pending().first)
        XCTAssertNotEqual(latest.id, old.id)
        XCTAssertEqual(try inbox.approve(latest) { _ in }[command], first)
    }
    func testRemoteDeletionDoesNotRemoveActiveBindingUntilExactLocalApproval() throws {
        let (_, inbox) = try fixture()
        try inbox.receive(command: command, data: nil)
        let deletion = try XCTUnwrap(inbox.pending().first)
        XCTAssertEqual(try inbox.activeBindings()[command], original)
        XCTAssertNil(try inbox.wireBindings()[command])
        XCTAssertNil(try inbox.approve(deletion) { _ in }[command])
        XCTAssertTrue(try inbox.pending().isEmpty)
        let (_, empty) = try fixture([:])
        try empty.receive(command: command, data: SyncHash.encode(first))
        let old = try XCTUnwrap(empty.pending().first)
        try empty.receive(command: command, data: nil)
        XCTAssertTrue(try empty.pending().isEmpty)
        XCTAssertThrowsError(try empty.approve(old) { _ in XCTFail("deleted new binding") })
    }
    func testManualEditsAndExplicitReaffirmationInvalidatePendingApprovals() throws {
        let (_, inbox) = try fixture()
        try inbox.receive(command: command, data: SyncHash.encode(first))
        let old = try XCTUnwrap(inbox.pending().first)
        try inbox.saveLocal([command: second]) { _ in }
        XCTAssertThrowsError(try inbox.approve(old) { _ in XCTFail("manual edit overwritten") })
        XCTAssertEqual(try inbox.wireBindings()[command], second)
        try inbox.receive(command: command, data: SyncHash.encode(first))
        let next = try XCTUnwrap(inbox.pending().first)
        try inbox.saveLocal([command: second], touched: [command]) { _ in }
        XCTAssertTrue(try inbox.pending().isEmpty)
        XCTAssertThrowsError(try inbox.approve(next) { _ in XCTFail("reaffirmed local binding overwritten") })
        try inbox.receive(command: command, data: SyncHash.encode(first))
        try inbox.invalidatePendingAfterImport()
        XCTAssertTrue(try inbox.pending().isEmpty)
        XCTAssertEqual(try inbox.activeBindings()[command], second)
    }
    func testConflictsRemainQuarantinedAndAreCheckedAgainAtApproval() throws {
        let (_, inbox) = try fixture([command: original, "synthetic-other-action": first])
        XCTAssertThrowsError(try inbox.receive(command: command, data: SyncHash.encode(first)))
        let pending = try XCTUnwrap(inbox.pending().first)
        XCTAssertThrowsError(try inbox.approve(pending) { _ in XCTFail("conflicting activation") })
        XCTAssertEqual(try inbox.activeBindings()[command], original)
        try inbox.saveLocal([command: original, "synthetic-other-action": second]) { _ in }
        XCTAssertEqual(try inbox.approve(pending) { _ in }[command], first)
    }
    func testActivationFailureDoesNotCommitAndExactReplayDoesNotInvalidateCurrentProposal() throws {
        let (defaults, inbox) = try fixture()
        try inbox.receive(command: command, data: SyncHash.encode(first))
        let pending = try XCTUnwrap(inbox.pending().first)
        try inbox.receive(command: command, data: SyncHash.encode(first))
        XCTAssertEqual(try inbox.pending().first, pending)
        XCTAssertThrowsError(try inbox.approve(pending) { _ in throw SyncError.unavailable })
        XCTAssertEqual(try inbox.activeBindings()[command], original)
        XCTAssertEqual(try SyncedShortcutInbox(defaults: defaults).pending().first, pending)
    }
    func testExplicitManualSaveCanRepairDamagedLocalPreferencesWithoutTrustingInbox() throws {
        let (defaults, inbox) = try fixture()
        defaults.set(Data("not a binding map".utf8), forKey: "shortcuts")
        defaults.set(Data("not an inbox".utf8), forKey: SyncedShortcutInbox.storageKey)
        try inbox.saveLocal([command: original], touched: [command]) { proposed in
            XCTAssertEqual(proposed, [self.command: self.original])
        }
        XCTAssertEqual(try inbox.activeBindings(), [command: original])
        XCTAssertTrue(try inbox.pending().isEmpty)
    }
    func testMalformedRevisionAndUnsupportedModifiersCannotReuseApproval() throws {
        let (_, inbox) = try fixture()
        try inbox.receive(command: command, data: SyncHash.encode(first))
        let pending = try XCTUnwrap(inbox.pending().first)
        XCTAssertThrowsError(try inbox.receive(command: command, data: Data("not a binding".utf8)))
        XCTAssertThrowsError(try inbox.approve(pending) { _ in XCTFail("approval survived rejected update") })
        let invalid = try XCTUnwrap(inbox.pending().first)
        XCTAssertNotNil(invalid.invalidReceipt)
        XCTAssertThrowsError(try inbox.approve(invalid) { _ in XCTFail("invalid receipt activation") })
        let unsupported = Shortcut(key: 2, modifiers: 2048 | 65536)
        XCTAssertThrowsError(try inbox.receive(command: command, data: SyncHash.encode(unsupported)))
        XCTAssertThrowsError(try inbox.approve(XCTUnwrap(inbox.pending().first)) { _ in XCTFail("hidden modifiers") })
        XCTAssertEqual(try inbox.activeBindings()[command], original)
    }
}
