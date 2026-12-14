import Foundation
import XCTest
import os
@testable import KeylaneCore

final class TrialExtensionDirectoriesTests: XCTestCase {
    private let manager = FileManager.default

    private func fixture() throws -> TrialExtensionDirectories {
        let root = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return TrialExtensionDirectories(root: root, installationID: UUID())
    }

    #if KEYLANE_LOCAL_STORE_TEST
    func testHostPathsThroughHelperAndRetirement() throws {
        guard let helper = ProcessInfo.processInfo.environment["TEST_RUN_HELPER"] else {
            throw XCTSkip("Requires trial run helper")
        }
        let dirs = try fixture()
        let storage = MacOSReviewedRaycastStorage(root: dirs.root)
        let driver = MacOSRestrictedNoViewDriver(application: .main, expectedDigest: "", signingRequirement: "", storage: storage)
        let installation = StoreRuntimeBridge.Installation(id: dirs.installationID.uuidString, generation: 1)
        let lease = OSAllocatedUnfairLock(initialState: true)
        var context = StoreGuestLaunchContext()
        context.isLocalTrialCommand = true
        context.installationAssets = ["/assets/icon": Data([7])]
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: installation,
            receipt: .init(provenance: .init(installation: installation, entry: "src/main.js",
                                           projectDigest: "", runtimeDigest: ""), artifactDigest: ""),
            commandID: "extension:raycast:test/demo/hello",
            capabilities: ["files.assets.read", "files.support.write"], launchContext: context,
            macOSLease: lease, liveLease: { true })
        XCTAssertThrowsError(try ticket.prepareInstallationPaths(storage: storage))
        XCTAssertTrue(ticket.consumeForStart())
        try ticket.prepareInstallationPaths(storage: storage, support: [:])
        let script = """
        var __keylaneCommandExports = {default: () => {
          keylane.toast(keylane.environment.assetsPath);
          keylane.toast(keylane.environment.supportPath);
        }};
        """
        let input = try MacOSRestrictedNoViewDriver.prebuiltRequest(source: script)
        var frame = try XCTUnwrap(JSONSerialization.jsonObject(with: input) as? [String:Any])
        frame["environment"] = driver.environment(for: ticket)
        let reply = try MacOSOwnedHelperProcess().run(helper: URL(fileURLWithPath: helper),
            input: JSONSerialization.data(withJSONObject: frame), timeout: .seconds(5), outputLimit: 192*1024)
        let response = try JSONDecoder().decode(MacOSNoViewCapabilities.Response.self, from: reply)
        XCTAssertEqual(response.effects.map(\.value), [dirs.assets.path, dirs.support.path])
        XCTAssertEqual(try Data(contentsOf: dirs.assets.appendingPathComponent("icon")), Data([7]))
        try storage.write(cache: nil, localStorage: nil,
            supportFiles: JSONEncoder().encode(["/support/state":Data([8])]), for: ticket)
        XCTAssertEqual(try Data(contentsOf: dirs.support.appendingPathComponent("state")), Data([8]))
        lease.withLock { $0 = false }
        try storage.remove(installationID: dirs.installationID)
        XCTAssertThrowsError(try ticket.prepareInstallationPaths(storage: storage))
        XCTAssertFalse(manager.fileExists(atPath: dirs.support.path))
    }
    #endif

    func testStableProjectionAndScopedRemoval() throws {
        let first = try fixture()
        let bytes = Data([0, 255])
        try first.prepare(assets: ["/assets/icons/a": bytes],
                          support: ["/support/empty/": Data(), "/support/db/state": bytes])
        let second = TrialExtensionDirectories(root: first.root, installationID: UUID())
        try second.prepare(assets: nil, support: ["/support/db/state": bytes])
        let reopened = TrialExtensionDirectories(root: first.root, installationID: first.installationID)
        XCTAssertEqual(reopened.assets, first.assets)
        XCTAssertEqual(reopened.support, first.support)
        XCTAssertNotEqual(second.support, first.support)
        for folder in [first.assets, first.support, first.assets.deletingLastPathComponent(),
                       first.support.appendingPathComponent("empty")] {
            let attributes = try manager.attributesOfItem(atPath: folder.path)
            XCTAssertEqual(attributes[.posixPermissions] as? NSNumber, NSNumber(value: 0o700))
        }
        XCTAssertEqual(try Data(contentsOf: first.assets.appendingPathComponent("icons/a")), bytes)
        let external = first.support.appendingPathComponent("db/external")
        try bytes.write(to: external)
        try reopened.prepare(assets: [:], support: nil)
        let state = first.support.appendingPathComponent("db/state")
        XCTAssertEqual(try Data(contentsOf: state), bytes)
        XCTAssertFalse(manager.fileExists(atPath: first.assets.appendingPathComponent("icons").path))
        try reopened.prepare(assets: nil, support: [:])
        XCTAssertFalse(manager.fileExists(atPath: state.path))
        XCTAssertFalse(manager.fileExists(atPath: first.support.appendingPathComponent("empty").path))
        XCTAssertEqual(try Data(contentsOf: external), bytes)
        try first.remove()
        try first.remove()
        XCTAssertFalse(manager.fileExists(atPath: first.support.deletingLastPathComponent().path))
        XCTAssertEqual(try Data(contentsOf: second.support.appendingPathComponent("db/state")), bytes)
    }

    func testRejectsTraversalAndLinksWithoutFollowingOnUninstall() throws {
        let dirs = try fixture()
        for key in ["/assets/../outside", "/assets//bad", "/support/a", "/assets/a\\b", "/assets/x\0z"] {
            XCTAssertThrowsError(try dirs.prepare(assets: [key: Data()], support: nil))
        }
        for key in ["/support/../outside", "/support//bad", "/support/./bad", "/support/a/\u{301}x/../outside"] {
            XCTAssertThrowsError(try dirs.prepare(assets: nil, support: [key: Data()]))
        }
        try dirs.prepare(assets: nil, support: nil)
        let outside = dirs.root.appendingPathComponent("outside")
        let bytes = Data([42])
        try bytes.write(to: outside)
        try manager.createSymbolicLink(at: dirs.support.appendingPathComponent("alias"), withDestinationURL: dirs.root)
        try manager.createSymbolicLink(at: dirs.support.appendingPathComponent("file"), withDestinationURL: outside)
        for key in ["/support/alias/outside", "/support/file"] {
            XCTAssertThrowsError(try dirs.prepare(assets: nil, support: [key: Data()]))
        }
        try dirs.remove()
        XCTAssertEqual(try Data(contentsOf: outside), bytes)
    }
}
