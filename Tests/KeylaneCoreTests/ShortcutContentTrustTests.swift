import XCTest
@testable import KeylaneCore

/// Benign definitions and inert callbacks only; no URL, app or window is opened.
final class ShortcutContentTrustTests: XCTestCase {
    private let key = Shortcut(key: 2, modifiers: 2048)
    private func fixture() throws -> (UserDefaults, Quicklink, SyncedShortcutInbox, ShortcutContentTrust) {
        let suite = "org.keylane.tests.shortcut-content." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let link = Quicklink(title: "Synthetic reference", template: "https://example.invalid/first")
        // An existing, pre-migration local binding has no executable-content proof.
        defaults.set(try SyncHash.encode(QuicklinkLibrary(links: [link])), forKey: QuicklinkLibrary.storageKey)
        defaults.set(try SyncHash.encode([link.id: key, "synthetic-static-action": Shortcut(key: 3, modifiers: 4096)]), forKey: "shortcuts")
        return (defaults, link, SyncedShortcutInbox(defaults: defaults), ShortcutContentTrust(defaults: defaults))
    }
    private func approve(_ id: String, inbox: SyncedShortcutInbox) throws -> SyncedShortcutInbox.Candidate {
        let candidate = try XCTUnwrap(inbox.pending().first { $0.command == id })
        _ = try inbox.approve(candidate) { _ in }
        return candidate
    }
    func testExistingBindingNeedsContentProofAndStaticBindingIsUnchanged() throws {
        let (_, link, inbox, trust) = try fixture()
        XCTAssertNil(trust.approvedVersion(link.id))
        XCTAssertEqual(try inbox.activeBindings()[link.id], key) // Configured chord retained.
        XCTAssertTrue(trust.isApproved("synthetic-static-action", binding: key))
        let pending = try XCTUnwrap(inbox.pending().first)
        XCTAssertEqual(pending.command, link.id)
        XCTAssertNotNil(pending.contentVersion)
        XCTAssertTrue(pending.contentSummary?.contains(link.template) == true)
        _ = try inbox.approve(pending) { configured in
            XCTAssertEqual(configured[link.id], self.key)
            XCTAssertEqual(trust.approvedVersion(link.id), pending.contentVersion)
        }
        XCTAssertNotNil(trust.approvedVersion(link.id, payload: try ShortcutContentTrust.linkPayload(link)))
    }
    func testLegacyIDAndChordCandidateCannotApproveAnUnreviewedDefinition() throws {
        let (defaults, link, inbox, trust) = try fixture()
        let object: [String: Any] = ["id": UUID().uuidString, "command": link.id,
            "shortcut": ["key": key.key, "modifiers": key.modifiers],
            "localBinding": ["key": key.key, "modifiers": key.modifiers]]
        let data = try JSONSerialization.data(withJSONObject: object)
        let legacy = try JSONDecoder().decode(SyncedShortcutInbox.Candidate.self, from: data)
        defaults.set(try JSONSerialization.data(withJSONObject: [link.id: object]), forKey: SyncedShortcutInbox.storageKey)
        XCTAssertThrowsError(try inbox.approve(legacy) { _ in XCTFail("legacy approval activated new content") })
        XCTAssertNil(trust.approvedVersion(link.id))
        let current = try XCTUnwrap(inbox.pending().first)
        XCTAssertNotEqual(current.id, legacy.id)
        XCTAssertNotNil(current.contentVersion)
    }
    func testSameIDReplacementRevokesBindingAndStaleConfirmationBeforeUIRefresh() throws {
        let (defaults, link, inbox, trust) = try fixture()
        _ = try approve(link.id, inbox: inbox)
        let oldVersion = try XCTUnwrap(trust.approvedVersion(link.id))
        var changed = link; changed.template = "https://example.invalid/second"
        try QuicklinkLibrary(links: [changed]).save(to: defaults)
        XCTAssertNil(trust.approvedVersion(link.id))
        XCTAssertNotEqual(try trust.current(link.id)?.version, oldVersion)
        let confirmation = try XCTUnwrap(inbox.pending().first)
        changed.openingApplicationID = "org.keylane.tests.synthetic-handler"
        try QuicklinkLibrary(links: [changed]).save(to: defaults)
        XCTAssertThrowsError(try inbox.approve(confirmation) { _ in XCTFail("stale content activation") })
        XCTAssertEqual(try inbox.activeBindings()[link.id], key)
        let current = try approve(link.id, inbox: inbox)
        XCTAssertNotEqual(current.contentVersion, confirmation.contentVersion)
        XCTAssertNil(trust.approvedVersion(link.id, payload: try ShortcutContentTrust.linkPayload(link))) // Old controller snapshot.
        XCTAssertNotNil(trust.approvedVersion(link.id, payload: try ShortcutContentTrust.linkPayload(changed)))
    }
    func testDeletionAndSameContentRecreationCannotReviveOldProofAcrossRestart() throws {
        let (defaults, link, inbox, trust) = try fixture()
        let old = try approve(link.id, inbox: inbox)
        try QuicklinkLibrary(links: []).save(to: defaults)
        XCTAssertNil(trust.approvedVersion(link.id))
        let missing = try XCTUnwrap(inbox.pending().first)
        XCTAssertNil(missing.contentVersion)
        XCTAssertThrowsError(try inbox.approve(missing) { _ in XCTFail("missing definition") })
        try QuicklinkLibrary(links: [link]).save(to: defaults)
        let restarted = ShortcutContentTrust(defaults: defaults)
        XCTAssertNil(restarted.approvedVersion(link.id))
        XCTAssertNotEqual(try restarted.current(link.id)?.version, old.contentVersion)
        XCTAssertThrowsError(try inbox.approve(old) { _ in XCTFail("recreated definition") })
        _ = try approve(link.id, inbox: inbox)
        XCTAssertNotNil(ShortcutContentTrust(defaults: defaults).approvedVersion(link.id))
    }
    func testLocalExecutableEditRequiresNewRecognitionButOrganizationDoesNot() throws {
        let (defaults, link, inbox, trust) = try fixture()
        _ = try approve(link.id, inbox: inbox)
        let version = trust.approvedVersion(link.id)
        var organized = link; organized.title = "Renamed reference"; organized.tags = ["Synthetic tag"]; organized.pinned = true
        try QuicklinkLibrary(links: [organized]).save(to: defaults)
        XCTAssertEqual(trust.approvedVersion(link.id), version)
        XCTAssertTrue(try inbox.pending().isEmpty)
        organized.template = "https://example.invalid/local-edit"
        try QuicklinkLibrary(links: [organized]).save(to: defaults)
        XCTAssertNil(trust.approvedVersion(link.id))
        // Recording cannot recognize the new definition, including same-chord saves.
        try inbox.saveLocal(inbox.activeBindings(), touched: [link.id]) { effective in
            XCTAssertNil(effective[link.id])
        }
        XCTAssertNil(trust.approvedVersion(link.id))
        _ = try approve(link.id, inbox: inbox)
        XCTAssertNotNil(trust.approvedVersion(link.id))
    }
    func testRecorderCannotRecognizeExistingContentOnSameOrChangedChordAcrossRestart() throws {
        let (defaults, link, inbox, trust) = try fixture()
        for chord in [key, Shortcut(key: 5, modifiers: 2048)] {
            var recording = try inbox.activeBindings(); recording[link.id] = chord
            try inbox.saveLocal(recording, touched: [link.id]) { effective in
                XCTAssertNil(effective[link.id])
                XCTAssertNotNil(effective["synthetic-static-action"])
            }
            XCTAssertEqual(try inbox.activeBindings()[link.id], chord)
            XCTAssertNil(trust.approvedVersion(link.id))
            XCTAssertNil(ShortcutContentTrust(defaults: defaults).approvedVersion(link.id))
            let pending = try XCTUnwrap(SyncedShortcutInbox(defaults: defaults).pending().first)
            XCTAssertEqual(pending.shortcut, chord)
            XCTAssertNotNil(pending.contentVersion)
        }
        _ = try approve(link.id, inbox: inbox)
        XCTAssertNotNil(trust.approvedVersion(link.id))
    }
    func testRecorderTransfersOnlyAlreadyRecognizedUnchangedVersion() throws {
        let (_, link, inbox, trust) = try fixture()
        _ = try approve(link.id, inbox: inbox)
        let version = try XCTUnwrap(trust.approvedVersion(link.id))
        for chord in [key, Shortcut(key: 5, modifiers: 2048)] {
            var recording = try inbox.activeBindings(); recording[link.id] = chord
            try inbox.saveLocal(recording, touched: [link.id]) { effective in
                XCTAssertEqual(effective[link.id], chord)
                XCTAssertEqual(trust.approvedVersion(link.id), version)
            }
            XCTAssertTrue(trust.isApproved(link.id, binding: chord))
            XCTAssertTrue(try inbox.pending().isEmpty)
        }
        var recording = try inbox.activeBindings(); recording[link.id] = .init(key: 6, modifiers: 2048)
        XCTAssertThrowsError(try inbox.saveLocal(recording, touched: [link.id]) { _ in throw SyncError.unavailable })
        XCTAssertTrue(trust.isApproved(link.id, binding: .init(key: 5, modifiers: 2048)))
        XCTAssertEqual(try inbox.activeBindings()[link.id], .init(key: 5, modifiers: 2048))
    }
    func testContentChangeDuringRecordingCannotBeRecognizedByChordSave() throws {
        for sameChord in [true, false] {
            let (defaults, link, inbox, trust) = try fixture()
            _ = try approve(link.id, inbox: inbox)
            var recording = try inbox.activeBindings()
            if !sameChord { recording[link.id] = .init(key: 5, modifiers: 2048) }
            var changed = link; changed.template = "https://example.invalid/recording-update"
            try QuicklinkLibrary(links: [changed]).save(to: defaults)
            let stale = try XCTUnwrap(inbox.pending().first)
            try inbox.saveLocal(recording, touched: [link.id]) { effective in XCTAssertNil(effective[link.id]) }
            XCTAssertNil(trust.approvedVersion(link.id))
            XCTAssertEqual(try inbox.activeBindings()[link.id], recording[link.id])
            XCTAssertThrowsError(try inbox.approve(stale) { _ in XCTFail("superseded confirmation") })
            XCTAssertNil(ShortcutContentTrust(defaults: defaults).approvedVersion(link.id))
            _ = try approve(link.id, inbox: inbox)
            XCTAssertNotNil(trust.approvedVersion(link.id))
        }
    }
    func testMissingContentAndUntouchedBulkSaveCannotCreateRecognition() throws {
        let (defaults, link, inbox, trust) = try fixture()
        try inbox.saveLocal(inbox.activeBindings()) { effective in XCTAssertNil(effective[link.id]) }
        XCTAssertNil(trust.approvedVersion(link.id))
        try QuicklinkLibrary(links: []).save(to: defaults)
        try inbox.saveLocal(inbox.activeBindings(), touched: [link.id]) { effective in XCTAssertNil(effective[link.id]) }
        XCTAssertEqual(try inbox.activeBindings()[link.id], key)
        XCTAssertNil(try inbox.pending().first?.contentVersion)
        try QuicklinkLibrary(links: [link]).save(to: defaults)
        XCTAssertNil(trust.approvedVersion(link.id))
    }
    func testRegistrationFailureRestoresContentApprovalAndConfiguredBinding() throws {
        let (_, link, inbox, trust) = try fixture()
        let candidate = try XCTUnwrap(inbox.pending().first)
        XCTAssertThrowsError(try inbox.approve(candidate) { _ in
            XCTAssertNotNil(trust.approvedVersion(link.id)) // Scoped registration can see staged proof.
            throw SyncError.unavailable
        })
        XCTAssertNil(trust.approvedVersion(link.id))
        XCTAssertEqual(try inbox.activeBindings()[link.id], key)
        XCTAssertEqual(try inbox.pending().first?.id, candidate.id)
    }
    func testWindowDefinitionsAndReferencedLinksShareVersionedAdmission() throws {
        let (defaults, link, inbox, trust) = try fixture()
        var window = WindowLayoutEntry(bundleID: "org.keylane.tests.synthetic-window")
        window.argument = .quicklink(link.id)
        var layout = CustomWindowAction(windows: [window]); layout.name = "Synthetic layout"
        var geometry = CustomWindowAction(); geometry.name = "Synthetic geometry"
        try WindowActionsArchive(actions: [layout, geometry]).save(to: defaults)
        let layoutID = ShortcutContentTrust.windowPrefix + layout.id.uuidString
        let geometryID = ShortcutContentTrust.windowPrefix + geometry.id.uuidString
        try inbox.saveLocal([layoutID: key, geometryID: .init(key: 4, modifiers: 2048)], touched: [layoutID, geometryID]) { _ in }
        XCTAssertNil(trust.approvedVersion(layoutID))
        for candidate in try inbox.pending() { _ = try inbox.approve(candidate) { _ in } }
        let geometryVersion = trust.approvedVersion(geometryID)
        let layoutVersion = try XCTUnwrap(trust.approvedVersion(layoutID))
        var changed = link; changed.template = "https://example.invalid/layout-reference"
        try QuicklinkLibrary(links: [changed]).save(to: defaults)
        XCTAssertNil(trust.approvedVersion(layoutID))
        XCTAssertEqual(trust.approvedVersion(geometryID), geometryVersion)
        XCTAssertNotEqual(try trust.current(layoutID)?.version, layoutVersion)
        _ = try approve(layoutID, inbox: inbox)
        layout.otherWindows = .minimize
        try WindowActionsArchive(actions: [layout, geometry]).save(to: defaults)
        XCTAssertNil(trust.approvedVersion(layoutID))
        XCTAssertEqual(trust.approvedVersion(geometryID), geometryVersion)
        _ = try approve(layoutID, inbox: inbox)
        try WindowActionsArchive(actions: [geometry]).save(to: defaults)
        try WindowActionsArchive(actions: [layout, geometry]).save(to: defaults)
        XCTAssertNil(ShortcutContentTrust(defaults: defaults).approvedVersion(layoutID))
    }
    func testLayoutPreparationFreezesReferencesAndRejectsReentrantUpdate() throws {
        let (defaults, link, inbox, trust) = try fixture()
        var window = WindowLayoutEntry(bundleID: "org.keylane.tests.synthetic-window"); window.argument = .quicklink(link.id)
        var layout = CustomWindowAction(windows: [window]); layout.name = "Synthetic layout"
        let id = ShortcutContentTrust.windowPrefix + layout.id.uuidString
        try WindowActionsArchive(actions: [layout]).save(to: defaults)
        try inbox.saveLocal([id: key], touched: [id]) { _ in }
        _ = try approve(id, inbox: inbox)
        let frozen = try trust.freezeLayout(layout) { reference in XCTAssertEqual(reference, link.id); return link.template }
        XCTAssertEqual(frozen.first?.argument, .url(link.template))
        XCTAssertThrowsError(try trust.freezeLayout(layout) { _ in
            var changed = link; changed.template = "https://example.invalid/changed-during-preparation"
            try QuicklinkLibrary(links: [changed]).save(to: defaults)
            return changed.template
        })
        XCTAssertEqual(frozen.first?.argument, .url(link.template)) // A later lookup cannot retarget it.
    }
    func testInvalidLayoutFamilyDoesNotBlockRecognizedQuicklink() throws {
        let (defaults, link, inbox, trust) = try fixture()
        _ = try approve(link.id, inbox: inbox)
        let old = trust.approvedVersion(link.id)
        defaults.set(Data("invalid local layout".utf8), forKey: ShortcutContentTrust.windowStorageKey)
        XCTAssertEqual(trust.approvedVersion(link.id), old)
        var changed = link; changed.template = "https://example.invalid/ordinary-update"
        try QuicklinkLibrary(links: [changed]).save(to: defaults)
        XCTAssertNil(trust.approvedVersion(link.id))
    }
}
