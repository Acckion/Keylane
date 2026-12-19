import CryptoKit
import XCTest
@testable import KeylaneCore

private struct DiskRegistryFixtureTrust: RaycastStoreArtifactTrust {
    let source: RaycastStoreSource
    let bytes: Data
    let manifest: RaycastExtensionManifest
    var replacement: (source: RaycastStoreSource, manifest: RaycastExtensionManifest)?
    var replacementGrants: Set<String>?
    var revocationFails = false
    var expectedInstallationID: UUID?
    var grants: Set<String> = ["toast"]

    func verify(bytes: Data, source: RaycastStoreSource, installationID: UUID) throws -> RaycastStoreTrustedDescription {
        guard bytes == self.bytes, source == self.source || source == replacement?.source, expectedInstallationID == nil || installationID == expectedInstallationID else { throw RaycastStoreDiskRegistry.Failure.integrity }
        return .init(extensionID: source.slug, manifest: source == self.source ? manifest : (replacement?.manifest ?? manifest), requiredCapabilities: source == self.source ? grants : (replacementGrants ?? grants))
    }

    func revoke(installationID: UUID, before generation: UInt64) async throws {
        if revocationFails { throw CocoaError(.fileWriteUnknown) }
    }
}

private final class CountingRegistryTrust: RegistryArtifactVerifier, @unchecked Sendable {
    let fixture: DiskRegistryFixtureTrust
    let checks = NSLock()
    private var count = 0
    private var blocked = false
    var verifications: Int { checks.withLock { count } }
    func block() { checks.withLock { blocked = true } }
    init(_ fixture: DiskRegistryFixtureTrust) { self.fixture = fixture }
    func verifyRegistryAccess() throws {
        if checks.withLock({ blocked }) { throw RaycastStoreDiskRegistry.Failure.anchor }
    }
    func verifyArtifact(bytes: Data, source: RaycastStoreSource, installationID: UUID) throws -> RaycastStoreTrustedDescription {
        checks.withLock { count += 1 }
        return try fixture.verify(bytes: bytes, source: source, installationID: installationID)
    }
    func verify(bytes: Data, source: RaycastStoreSource, installationID: UUID) throws -> RaycastStoreTrustedDescription {
        try verifyRegistryAccess()
        return try verifyArtifact(bytes: bytes, source: source, installationID: installationID)
    }
    func revoke(installationID: UUID, before generation: UInt64) async throws {}
}

final class RaycastStoreDiskRegistryTests: XCTestCase {
    func testRepeatedLaunchReusesOnlyImmutableDescription() async throws {
        let (root, fixture, digest) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let trust = CountingRegistryTrust(fixture)
        let store = try RaycastStoreDiskRegistry(root: root, trust: trust)
        let stage = try await store.prepare(bytes: fixture.bytes, expectedDigest: digest, source: fixture.source,
                                            grantedCapabilities: fixture.grants)
        let app = try await store.activate(stage)
        let command = try XCTUnwrap(app.manifest.commands.first)
        for _ in 0..<10 {
            _ = try await store.validate(installationID: app.id, generation: app.generation, commandID: command.id, capabilities: [])
        }
        XCTAssertEqual(trust.verifications, 1)
        do {
            _ = try await store.validate(installationID: app.id, generation: app.generation, commandID: command.id, capabilities: ["ungranted"])
            XCTFail("Cached description must not grant capabilities")
        } catch { XCTAssertEqual(error as? Failure, .capability) }
        let file = root.appendingPathComponent("registry.json")
        let original = try Data(contentsOf: file)
        var state = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var rows = try XCTUnwrap(state["records"] as? [[String: Any]])
        let changed = Data("different signed input".utf8)
        rows[0]["bytes"] = changed.base64EncodedString()
        rows[0]["digest"] = SHA256.hash(data: changed).map { String(format: "%02x", $0) }.joined()
        state["records"] = rows
        try JSONSerialization.data(withJSONObject: state).write(to: file, options: .atomic)
        do {
            _ = try await store.installations()
            XCTFail("Different bytes must be reverified even with a matching disk digest")
        } catch { XCTAssertEqual(error as? Failure, .integrity) }
        XCTAssertEqual(trust.verifications, 2)
        try original.write(to: file, options: .atomic)
        trust.block()
        do {
            _ = try await store.validate(installationID: app.id, generation: app.generation, commandID: command.id, capabilities: [])
            XCTFail("Registry access must still be checked")
        } catch { XCTAssertEqual(error as? Failure, .anchor) }
    }

    private typealias Failure = RaycastStoreDiskRegistry.Failure

    private func source(revision: String = String(repeating: "a", count: 40)) throws -> RaycastStoreSource {
        try .init(slug: "demo", catalog: .init(revision: revision, slugs: ["demo"]))
    }

    private func fixture(withPreferences: Bool = false) throws -> (root: URL, trust: DiskRegistryFixtureTrust, digest: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let manifestRoot = root.appendingPathComponent("manifest")
        try FileManager.default.createDirectory(at: manifestRoot.appendingPathComponent("src"), withIntermediateDirectories: true)
        let manifest = withPreferences
            ? #"{"name":"demo","author":"tests","title":"Fixture","preferences":[{"name":"value","type":"textfield"},{"name":"password","type":"password"},{"name":"path","type":"file"}],"commands":[{"name":"hello","title":"Hello","mode":"no-view","preferences":[{"name":"value","type":"checkbox"},{"name":"option","type":"dropdown","data":[{"title":"A","value":"a"}]}]}]}"#
            : #"{"name":"demo","author":"tests","title":"Fixture","commands":[{"name":"hello","title":"Hello","mode":"no-view"}]}"#
        try Data(manifest.utf8).write(to: manifestRoot.appendingPathComponent("package.json"))
        try Data("// metadata only".utf8).write(to: manifestRoot.appendingPathComponent("src/hello.js"))
        let bytes = Data("synthetic verified test artifact".utf8)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return (root, try .init(source: source(), bytes: bytes, manifest: .read(directory: manifestRoot)), digest)
    }

    func testCrossRevisionIdentityMismatchCannotStageRecoverOrActivateOverOriginal() async throws {
        for (author, name) in [("other", "demo"), ("tests", "renamed")] {
            let (root, trust, digest) = try fixture()
            defer { try? FileManager.default.removeItem(at: root) }
            let target = try source(revision: String(repeating: "b", count: 40))
            var valid = trust
            valid.replacement = (target, trust.manifest)
            let registry = try RaycastStoreDiskRegistry(root: root, trust: valid)
            let initial = try await registry.prepare(bytes: trust.bytes, expectedDigest: digest, source: trust.source,
                                                     grantedCapabilities: trust.grants)
            let installed = try await registry.activate(initial)
            let directory = root.appendingPathComponent("manifest")
            let json = #"{"name":"\#(name)","author":"\#(author)","title":"Fixture","commands":[{"name":"hello","title":"Hello","mode":"no-view"}]}"#
            try Data(json.utf8).write(to: directory.appendingPathComponent("package.json"))
            var changed = trust
            changed.replacement = (target, try RaycastExtensionManifest.read(directory: directory))
            let reopened = try RaycastStoreDiskRegistry(root: root, trust: changed)
            do {
                _ = try await reopened.replaceUpdateCandidate(nil, replacing: installed, bytes: trust.bytes,
                    expectedDigest: digest, source: target, grantedCapabilities: trust.grants)
                XCTFail("An identity mismatch must not be staged")
            } catch { XCTAssertEqual(error as? Failure, .identity) }

            // Simulate a candidate persisted before the identity check was introduced.
            let staged = try await registry.replaceUpdateCandidate(nil, replacing: installed, bytes: trust.bytes,
                expectedDigest: digest, source: target, grantedCapabilities: trust.grants)
            do {
                _ = try await reopened.recoverUpdateCandidate(for: target, replacing: installed)
                XCTFail("An identity mismatch must not be resumed")
            } catch { XCTAssertEqual(error as? Failure, .identity) }
            do {
                _ = try await reopened.activate(staged)
                XCTFail("An identity mismatch must not be activated")
            } catch { XCTAssertEqual(error as? Failure, .identity) }
            let records = try await reopened.installations()
            XCTAssertEqual(records.count, 1)
            XCTAssertEqual(records.first?.source, installed.source)
            XCTAssertEqual(records.first?.generation, installed.generation)
            XCTAssertEqual(records.first?.enabled, true)
            _ = try await reopened.validate(installationID: installed.id, generation: installed.generation,
                commandID: installed.manifest.commands[0].id, capabilities: trust.grants)
        }
    }

    func testBootstrapVerifiesExistingProfileWithoutCreatingRootOrLock() async throws {
        let (root, trust, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let registryRoot = root.appendingPathComponent("existing-registry")
        let storage = ProtectedReceiptFixtureStore()
        let recipe = RaycastStoreArtifactSeal.Recipe(identifier: "synthetic", runtimeDigest: String(repeating: "0", count: 64),
                                                   qualifiedAPIVersions: [])
        let anchor = try RaycastStoreProtectedReceiptState(storage: storage, registryID: UUID(),
            publicKey: P256.Signing.PrivateKey().publicKey, recipe: recipe)
        XCTAssertThrowsError(try RaycastStoreDiskRegistry(root: registryRoot, trust: trust, anchor: anchor,
                                                          requiresExistingRoot: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: registryRoot.path))

        try FileManager.default.createDirectory(at: registryRoot, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let registry = try RaycastStoreDiskRegistry(root: registryRoot, trust: trust, anchor: anchor,
                                                    requiresExistingRoot: true)
        do {
            try await registry.verifyExistingProtectedRegistry()
            XCTFail("Unenrolled profile may not activate Store")
        } catch { XCTAssertEqual(error as? Failure, .protectedStateRecovery(.setupRequired)) }
        XCTAssertNil(try storage.read())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: registryRoot.path), [])

        try anchor.initializeNewRegistry(observedRegistryDigest: nil) // Inert fixture only.
        let enrolled = try storage.read()
        try await registry.verifyExistingProtectedRegistry()
        XCTAssertEqual(try storage.read(), enrolled)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: registryRoot.path), [])
    }

    func testUpdateDropsRemovedScopedPreferencesAndUninstallForgetsSurvivors() async throws {
        let (root, original, digest) = try fixture(withPreferences: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = try source(revision: String(repeating: "b", count: 40))
        let directory = root.appendingPathComponent("manifest")
        let json = #"""
        {"name":"demo","author":"tests","title":"Fixture","preferences":[{"name":"value","type":"textfield"}],
         "commands":[{"name":"hello","title":"Hello","mode":"no-view"}]}
        """#
        try Data(json.utf8).write(to: directory.appendingPathComponent("package.json"))
        var trust = original
        trust.replacement = (target, try RaycastExtensionManifest.read(directory: directory))
        let registryRoot = root.appendingPathComponent("registry")
        let store = try RaycastStoreDiskRegistry(root: registryRoot, trust: trust)
        let initial = try await store.prepare(bytes: trust.bytes, expectedDigest: digest, source: trust.source,
                                              grantedCapabilities: trust.grants)
        let old = try await store.activate(initial)
        let candidate = try await store.replaceUpdateCandidate(nil, replacing: old, bytes: trust.bytes,
            expectedDigest: digest, source: target, grantedCapabilities: trust.grants)
        let command = try XCTUnwrap(old.manifest.commands.first)
        let global = RaycastStorePreferenceKey(scope: .extensionWide, name: "value")
        var draft = RaycastStorePreferenceChanges()
        draft.values[global] = .set(.string("after-staging"))
        draft.values[.init(scope: .command(command.id), name: "value")] = .set(.bool(true))
        try await store.save(installationID: old.id, generation: old.generation, changes: draft)
        let updated = try await store.activate(candidate)
        let reopened = try RaycastStoreDiskRegistry(root: registryRoot, trust: trust)
        let retained = try await reopened.load(installationID: updated.id, generation: updated.generation)
        XCTAssertEqual(retained.values, [global: .string("after-staging")])
        try await reopened.uninstall(installationID: updated.id, expectedGeneration: updated.generation)
        let fresh = try await reopened.prepare(bytes: trust.bytes, expectedDigest: digest, source: target,
                                               grantedCapabilities: trust.grants)
        let reinstalled = try await reopened.activate(fresh)
        XCTAssertNotEqual(reinstalled.id, old.id)
        let empty = try await reopened.load(installationID: reinstalled.id, generation: reinstalled.generation)
        XCTAssertTrue(empty.values.isEmpty)
    }

    func testCrossRevisionPreferenceTypesAndPasswordIsolation() async throws {
        for (textType, pathType, retainsSelection, succeeds) in [
            ("file", "file", true, false),
            ("textfield", "textfield", true, false),
            ("textfield", "directory", true, false),
            ("textfield", "file", true, true),
            ("textfield", "textfield", false, true)
        ] {
            let (root, original, digest) = try fixture(withPreferences: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let target = try source(revision: String(repeating: "b", count: 40))
            let directory = root.appendingPathComponent("manifest")
            let json = #"""
            {"name":"demo","author":"tests","title":"Fixture","preferences":[
            {"name":"value","type":"\#(textType)"},{"name":"password","type":"password"},
            {"name":"path","type":"\#(pathType)"}],"commands":[{"name":"hello","title":"Hello","mode":"no-view"}]}
            """#
            try Data(json.utf8).write(to: directory.appendingPathComponent("package.json"))
            var trust = original
            trust.replacement = (target, try RaycastExtensionManifest.read(directory: directory))
            trust.grants = [MacOSNoViewCapabilities.preferences, MacOSNoViewCapabilities.secretPreferences,
                            MacOSNoViewCapabilities.selectedPreferences]
            let grants = retainsSelection ? trust.grants : trust.grants.subtracting([MacOSNoViewCapabilities.selectedPreferences])
            trust.replacementGrants = grants
            let profileID = UUID(), key = P256.Signing.PrivateKey()
            let vault = MacOSReviewedPreferenceVault(profileKey: key.rawRepresentation, profileID: profileID)
            let anchor = try RaycastStoreProtectedReceiptState(storage: ProtectedReceiptFixtureStore(), registryID: profileID,
                publicKey: key.publicKey, recipe: .init(identifier: "test", runtimeDigest: String(repeating: "0", count: 64),
                                                       qualifiedAPIVersions: []))
            try anchor.initializeNewRegistry(observedRegistryDigest: nil)
            let registry = try RaycastStoreDiskRegistry(root: root.appendingPathComponent("preferences"), trust: trust,
                anchor: anchor, requiresExistingRoot: false, preferenceVault: vault)
            let initial = try await registry.prepare(bytes: trust.bytes, expectedDigest: digest, source: trust.source,
                                                     grantedCapabilities: trust.grants)
            let old = try await registry.activate(initial)
            let text = RaycastStorePreferenceKey(scope: .extensionWide, name: "value")
            let path = RaycastStorePreferenceKey(scope: .extensionWide, name: "path")
            let password = RaycastStorePreferenceKey(scope: .extensionWide, name: "password")
            var changes = RaycastStorePreferenceChanges()
            changes.values[text] = .set(.string("/synthetic/text"))
            changes.values[path] = .set(.string("/synthetic/selected"))
            changes.secrets[password] = .set("synthetic-secret")
            try await registry.save(installationID: old.id, generation: old.generation, changes: changes)
            let candidate = try await registry.replaceUpdateCandidate(nil, replacing: old, bytes: trust.bytes,
                expectedDigest: digest, source: target, grantedCapabilities: grants)
            do {
                _ = try await registry.activate(candidate)
                XCTAssertTrue(succeeds)
            } catch {
                XCTAssertFalse(succeeds)
                XCTAssertEqual(error as? Failure, .preference)
            }
            let records = try await registry.installations()
            let current = try XCTUnwrap(records.first)
            XCTAssertEqual(current.id, old.id)
            XCTAssertEqual(current.source, succeeds ? target : old.source)
            XCTAssertEqual(current.generation, succeeds ? old.generation + 1 : old.generation)
            let command = try XCTUnwrap(current.manifest.commands.first)
            let artifact = try await registry.validate(installationID: current.id, generation: current.generation,
                                                       commandID: command.id, capabilities: [])
            let run = RaycastStoreInstallCoordinator.RunContext(installation: current, commandID: command.id,
                                                                artifact: artifact, registry: registry)
            let snapshot = try await registry.withCurrentRun(run, includeSecrets: true) { _, _, snapshot in snapshot }
            let direct = RaycastStoreInstallCoordinator.LaunchRequest(installation: current, commandID: command.id,
                registry: registry, arguments: [:], input: .init(), expected: nil)
            let selected = try await registry.withLaunchRequest(direct, includeSecrets: true) { _, _, values, signed in
                (signed.bytes, values.launchSecrets)
            }
            XCTAssertEqual(selected.0, artifact.bytes)
            XCTAssertEqual(selected.1, snapshot.launchSecrets)
            if succeeds {
                let stale = RaycastStoreInstallCoordinator.LaunchRequest(installation: old, commandID: command.id,
                    registry: registry, arguments: [:], input: .init(), expected: nil)
                do {
                    _ = try await registry.withLaunchRequest(stale, includeSecrets: true) { _, _, _, _ in true }
                    XCTFail("An old declaration must not launch an updated extension")
                } catch { XCTAssertEqual(error as? Failure, .stale) }
            }
            XCTAssertEqual(snapshot.values[text], .string("/synthetic/text"))
            XCTAssertEqual(snapshot.values[path], retainsSelection ? .string("/synthetic/selected") : nil)
            XCTAssertEqual(snapshot.launchSecrets[password], succeeds ? nil : "synthetic-secret")
            XCTAssertEqual(snapshot.storedSecretKeys.contains(password), !succeeds)
        }
    }

    func testProtectedPasswordAndFilePreferenceSurviveReopenWithoutDisclosingPasswordToSettings() async throws {
        let (root, original, digest) = try fixture(withPreferences: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let registryRoot = root.appendingPathComponent("protected-preferences")
        var configured = original
        configured.grants = [MacOSNoViewCapabilities.preferences, MacOSNoViewCapabilities.secretPreferences,
                             MacOSNoViewCapabilities.selectedPreferences]
        let trust = configured
        let profileID = UUID(), key = P256.Signing.PrivateKey()
        let vault = MacOSReviewedPreferenceVault(profileKey: key.rawRepresentation, profileID: profileID)
        let anchor = try RaycastStoreProtectedReceiptState(storage: ProtectedReceiptFixtureStore(), registryID: profileID,
            publicKey: key.publicKey, recipe: .init(identifier: "test", runtimeDigest: String(repeating: "0", count: 64),
                                                   qualifiedAPIVersions: []))
        try anchor.initializeNewRegistry(observedRegistryDigest: nil)
        let registry = try RaycastStoreDiskRegistry(root: registryRoot, trust: trust, anchor: anchor,
                                                    requiresExistingRoot: false, preferenceVault: vault)
        let prepared = try await registry.prepare(bytes: trust.bytes, expectedDigest: digest, source: trust.source,
                                                  grantedCapabilities: trust.grants)
        let installation = try await registry.activate(prepared)
        let command = try XCTUnwrap(installation.manifest.commands.first)
        let password = RaycastStorePreferenceKey(scope: .extensionWide, name: "password")
        let path = RaycastStorePreferenceKey(scope: .extensionWide, name: "path")
        let plain = "synthesized-unit-test-password"
        var changes = RaycastStorePreferenceChanges()
        changes.secrets[password] = .set(plain)
        changes.values[path] = .set(.string("/test/selected.txt"))
        try await registry.save(installationID: installation.id, generation: installation.generation, changes: changes)

        let persisted = try Data(contentsOf: registryRoot.appendingPathComponent("registry.json"))
        XCTAssertNil(persisted.range(of: Data(plain.utf8)))
        let reopened = try RaycastStoreDiskRegistry(root: registryRoot, trust: trust, anchor: anchor,
                                                    requiresExistingRoot: true, preferenceVault: vault)
        let metadata = try await reopened.load(installationID: installation.id, generation: installation.generation)
        XCTAssertEqual(metadata.storedSecretKeys, [password])
        XCTAssertTrue(metadata.launchSecrets.isEmpty)
        XCTAssertEqual(metadata.values[path], .string("/test/selected.txt"))
        let artifact = try await reopened.validate(installationID: installation.id, generation: installation.generation,
                                                   commandID: command.id, capabilities: [])
        let run = RaycastStoreInstallCoordinator.RunContext(installation: installation, commandID: command.id,
                                                            artifact: artifact, registry: reopened)
        let secrets = try await reopened.withCurrentRun(run, includeSecrets: true) { _, _, snapshot in snapshot.launchSecrets }
        XCTAssertEqual(secrets[password], plain)
        let ciphertext = try vault.seal(secrets, installationID: installation.id)
        XCTAssertThrowsError(try vault.open(ciphertext, installationID: UUID()))
        try await reopened.uninstall(installationID: installation.id, expectedGeneration: installation.generation)
        let remaining = try await reopened.installations()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testOrdinaryPreferencesPersistAcrossReopenAndLifecycleButNotReinstall() async throws {
        let (root, trust, digest) = try fixture(withPreferences: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let registryRoot = root.appendingPathComponent("registry")
        let store = try RaycastStoreDiskRegistry(root: registryRoot, trust: trust)
        let prepared = try await store.prepare(bytes: trust.bytes, expectedDigest: digest, source: trust.source, grantedCapabilities: ["toast"])
        let installed = try await store.activate(prepared)
        let command = try XCTUnwrap(installed.manifest.commands.first)
        let regular = RaycastStorePreferenceKey(scope: .extensionWide, name: "value")
        let scoped = RaycastStorePreferenceKey(scope: .command(command.id), name: "value")
        var draft = RaycastStorePreferenceChanges()
        draft.values[regular] = .set(.string("synthetic"))
        draft.values[scoped] = .set(.bool(true))
        try await store.save(installationID: installed.id, generation: 1, changes: draft)

        let reopened = try RaycastStoreDiskRegistry(root: registryRoot, trust: trust)
        let first = try await reopened.load(installationID: installed.id, generation: 1)
        XCTAssertEqual(first.values, [regular: .string("synthetic"), scoped: .bool(true)])
        XCTAssertTrue(first.storedSecretKeys.isEmpty)
        do { try await reopened.save(installationID: UUID(), generation: 1, changes: draft); XCTFail() }
        catch { XCTAssertEqual(error as? Failure, .missing) }

        let disabled = try await store.setEnabled(installationID: installed.id, expectedGeneration: 1, enabled: false)
        do { try await reopened.save(installationID: installed.id, generation: 1, changes: draft); XCTFail() }
        catch { XCTAssertEqual(error as? Failure, .stale) }
        do { try await reopened.save(installationID: installed.id, generation: disabled.generation, changes: draft); XCTFail() }
        catch { XCTAssertEqual(error as? Failure, .inactive) }
        do { _ = try await reopened.load(installationID: installed.id, generation: disabled.generation); XCTFail() }
        catch { XCTAssertEqual(error as? Failure, .inactive) }

        let enabled = try await store.setEnabled(installationID: installed.id, expectedGeneration: disabled.generation, enabled: true)
        let retained = try await reopened.load(installationID: installed.id, generation: enabled.generation)
        XCTAssertEqual(retained.values, first.values)
        var reset = RaycastStorePreferenceChanges()
        reset.values[regular] = .reset
        try await reopened.save(installationID: installed.id, generation: enabled.generation, changes: reset)
        let resetSnapshot = try await store.load(installationID: installed.id, generation: enabled.generation)
        XCTAssertEqual(resetSnapshot.values, [scoped: .bool(true)])

        try await store.uninstall(installationID: installed.id, expectedGeneration: enabled.generation)
        do { try await reopened.save(installationID: installed.id, generation: enabled.generation, changes: draft); XCTFail() }
        catch { XCTAssertEqual(error as? Failure, .missing) }
        let preparedAgain = try await store.prepare(bytes: trust.bytes, expectedDigest: digest, source: trust.source, grantedCapabilities: ["toast"])
        let installedAgain = try await store.activate(preparedAgain)
        XCTAssertNotEqual(installed.id, installedAgain.id)
        let empty = try await reopened.load(installationID: installedAgain.id, generation: installedAgain.generation)
        XCTAssertTrue(empty.values.isEmpty)
    }

    func testOrdinaryPreferencesRejectEntireInvalidTransactionWithoutPersistingSecrets() async throws {
        let (root, trust, digest) = try fixture(withPreferences: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let registryRoot = root.appendingPathComponent("registry")
        let store = try RaycastStoreDiskRegistry(root: registryRoot, trust: trust)
        let prepared = try await store.prepare(bytes: trust.bytes, expectedDigest: digest, source: trust.source, grantedCapabilities: ["toast"])
        let installed = try await store.activate(prepared)
        let command = try XCTUnwrap(installed.manifest.commands.first)
        let regular = RaycastStorePreferenceKey(scope: .extensionWide, name: "value")
        let secret = RaycastStorePreferenceKey(scope: .extensionWide, name: "password")
        let original = try Data(contentsOf: registryRoot.appendingPathComponent("registry.json"))

        var invalid = RaycastStorePreferenceChanges()
        invalid.values[regular] = .set(.string("not committed"))
        invalid.secrets[secret] = .set("SYNTHETIC-CREDENTIAL")
        do { try await store.save(installationID: installed.id, generation: 1, changes: invalid); XCTFail() }
        catch { XCTAssertEqual(error as? Failure, .preference) }
        for (key, invalidValue) in [
            (secret, RaycastExtensionManifest.PreferenceValue.string("ordinary password bypass")),
            (.init(scope: .extensionWide, name: "path"), .string("synthetic-path")),
            (.init(scope: .command("unknown"), name: "value"), .bool(true)),
            (.init(scope: .command(command.id), name: "option"), .string("not-supported")),
            (regular, .string(String(repeating: "a", count: 4_097))),
        ] {
            var change = RaycastStorePreferenceChanges()
            change.values[key] = .set(invalidValue)
            do { try await store.save(installationID: installed.id, generation: 1, changes: change); XCTFail() }
            catch { XCTAssertEqual(error as? Failure, .preference) }
        }
        XCTAssertEqual(try Data(contentsOf: registryRoot.appendingPathComponent("registry.json")), original)
    }

    func testOrdinaryPreferencesUseProtectedHeadAndRejectRollbackOrFailedAdvance() async throws {
        let (root, trust, digest) = try fixture(withPreferences: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let registryRoot = root.appendingPathComponent("registry")
        let registryFile = registryRoot.appendingPathComponent("registry.json")
        let storage = ProtectedReceiptFixtureStore(), registryID = UUID()
        let testPublicKey = P256.Signing.PrivateKey().publicKey
        let recipe = RaycastStoreArtifactSeal.Recipe(identifier: "synthetic-recipe",
            runtimeDigest: String(repeating: "0", count: 64), qualifiedAPIVersions: [])
        func makeAnchor() throws -> RaycastStoreProtectedReceiptState {
            try .init(storage: storage, registryID: registryID, publicKey: testPublicKey, recipe: recipe)
        }
        let anchor = try makeAnchor()
        try anchor.initializeNewRegistry(observedRegistryDigest: nil)
        let store = try RaycastStoreDiskRegistry(root: registryRoot, trust: trust, anchor: anchor)
        let prepared = try await store.prepare(bytes: trust.bytes, expectedDigest: digest, source: trust.source, grantedCapabilities: ["toast"])
        let installed = try await store.activate(prepared)
        let oldBytes = try Data(contentsOf: registryFile)
        let key = RaycastStorePreferenceKey(scope: .extensionWide, name: "value")
        var accepted = RaycastStorePreferenceChanges()
        accepted.values[key] = .set(.string("synthetic ordinary value"))
        try await store.save(installationID: installed.id, generation: installed.generation, changes: accepted)

        let reopened = try RaycastStoreDiskRegistry(root: registryRoot, trust: trust, anchor: makeAnchor())
        let persisted = try await reopened.load(installationID: installed.id, generation: installed.generation)
        XCTAssertEqual(persisted.values[key], .string("synthetic ordinary value"))
        let newBytes = try Data(contentsOf: registryFile)
        XCTAssertNotEqual(oldBytes, newBytes)
        let newAnchor = try storage.read()

        var rejected = RaycastStorePreferenceChanges()
        rejected.values[key] = .set(.string("never committed"))
        storage.rejectReplacement()
        do {
            try await reopened.save(installationID: installed.id, generation: installed.generation, changes: rejected)
            XCTFail("Rejected anchor update must not commit")
        } catch { XCTAssertEqual(error as? Failure, .anchor) }
        XCTAssertEqual(try Data(contentsOf: registryFile), newBytes)
        XCTAssertEqual(try storage.read(), newAnchor)

        try oldBytes.write(to: registryFile, options: .atomic)
        do {
            _ = try await reopened.load(installationID: installed.id, generation: installed.generation)
            XCTFail("An older valid registry may not be revived")
        } catch { XCTAssertEqual(error as? Failure, .protectedStateRecovery(.interruptedWriteOrRollback)) }
        do {
            try await reopened.save(installationID: installed.id, generation: installed.generation, changes: rejected)
            XCTFail("An older valid registry may not be advanced")
        } catch { XCTAssertEqual(error as? Failure, .protectedStateRecovery(.interruptedWriteOrRollback)) }
        XCTAssertEqual(try Data(contentsOf: registryFile), oldBytes)
        XCTAssertEqual(try storage.read(), newAnchor)
    }

    func testRestartReusesUncommittedStageAndActivationPersists() async throws {
        let (root, fixtureTrust, digest) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var trust = fixtureTrust
        let installationID = UUID()
        trust.expectedInstallationID = installationID
        let store = try RaycastStoreDiskRegistry(root: root, trust: trust)
        let pending = try await store.prepare(bytes: trust.bytes, expectedDigest: digest, source: trust.source, grantedCapabilities: ["toast"], installationID: installationID)
        let beforeActivation = try await store.installations()
        XCTAssertTrue(beforeActivation.isEmpty)

        let reopened = try RaycastStoreDiskRegistry(root: root, trust: trust)
        let persistedReceipt = try await reopened.stagedArtifact(for: trust.source)
        XCTAssertEqual(persistedReceipt?.id, installationID)
        XCTAssertEqual(persistedReceipt?.contentDigest, digest)
        let recovered = try await reopened.prepare(bytes: trust.bytes, expectedDigest: digest, source: trust.source, grantedCapabilities: ["toast"])
        XCTAssertEqual(recovered.id, pending.id)
        let installed = try await reopened.activate(recovered)
        XCTAssertTrue(installed.enabled)
        XCTAssertEqual(installed.generation, 1)

        let receipt = try await store.installations().first
        XCTAssertEqual(receipt?.id, installed.id)
        let command = try XCTUnwrap(installed.manifest.commands.first)
        let artifact = try await store.validate(installationID: installed.id, generation: 1, commandID: command.id, capabilities: ["toast"])
        XCTAssertEqual(artifact.bytes, trust.bytes)
        XCTAssertEqual(artifact.digest, digest)
        do {
            try await store.validate(installationID: installed.id, generation: 1, commandID: command.name, capabilities: [])
            XCTFail("Raw path is not a registered command identity")
        } catch { XCTAssertEqual(error as? Failure, .identity) }
        do {
            try await store.validate(installationID: installed.id, generation: 1, commandID: command.id, capabilities: ["clipboard"])
            XCTFail("A command cannot exceed the installed grant")
        } catch { XCTAssertEqual(error as? Failure, .capability) }
    }

    func testStagingRejectsUntrustedInputsAndDiscardCannotRemoveInstalledRecord() async throws {
        let (root, trust, digest) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RaycastStoreDiskRegistry(root: root, trust: trust)
        do {
            _ = try await store.prepare(bytes: trust.bytes, expectedDigest: digest, source: source(revision: String(repeating: "b", count: 40)), grantedCapabilities: ["toast"])
            XCTFail()
        } catch { XCTAssertEqual(error as? Failure, .integrity) }
        do {
            _ = try await store.prepare(bytes: Data("different".utf8), expectedDigest: digest, source: trust.source, grantedCapabilities: ["toast"])
            XCTFail()
        } catch { XCTAssertEqual(error as? Failure, .integrity) }
        do {
            _ = try await store.prepare(bytes: trust.bytes, expectedDigest: digest, source: trust.source, grantedCapabilities: [])
            XCTFail()
        } catch { XCTAssertEqual(error as? Failure, .capability) }
        let valid = try await store.prepare(bytes: trust.bytes, expectedDigest: digest, source: trust.source, grantedCapabilities: ["toast"])
        try await store.discard(valid)
        let retry = try await store.prepare(bytes: trust.bytes, expectedDigest: digest, source: trust.source, grantedCapabilities: ["toast"])
        XCTAssertNotEqual(valid.id, retry.id)
        let spoofed = RaycastStorePreparedArtifact(id: retry.id, source: retry.source, contentDigest: String(repeating: "0", count: 64))
        do { _ = try await store.activate(spoofed); XCTFail() }
        catch { XCTAssertEqual(error as? Failure, .stale) }
        _ = try await store.activate(retry)
        do { try await store.discard(retry); XCTFail() }
        catch { XCTAssertEqual(error as? Failure, .stale) }
        let installed = try await store.installations()
        XCTAssertEqual(installed.map(\.id), [retry.id])
    }

    func testFailedRevocationRemainsDisabledAndRequiresNewGeneration() async throws {
        let (root, trust, digest) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var failingTrust = trust
        failingTrust.revocationFails = true
        let store = try RaycastStoreDiskRegistry(root: root, trust: failingTrust)
        let staged = try await store.prepare(bytes: trust.bytes, expectedDigest: digest, source: trust.source, grantedCapabilities: ["toast"])
        let initial = try await store.activate(staged)
        do { try await store.uninstall(installationID: initial.id, expectedGeneration: initial.generation); XCTFail() }
        catch { XCTAssertEqual((error as? CocoaError)?.code, .fileWriteUnknown) }

        let restored = try RaycastStoreDiskRegistry(root: root, trust: trust)
        let pending = try await restored.installations()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending[0].generation, 2)
        XCTAssertFalse(pending[0].enabled)
        do {
            try await restored.validate(installationID: initial.id, generation: 2, commandID: initial.manifest.commands[0].id, capabilities: [])
            XCTFail()
        } catch { XCTAssertEqual(error as? Failure, .inactive) }
        do { try await restored.uninstall(installationID: initial.id, expectedGeneration: 1); XCTFail() }
        catch { XCTAssertEqual(error as? Failure, .stale) }
        let enabled = try await restored.setEnabled(installationID: initial.id, expectedGeneration: 2, enabled: true)
        XCTAssertTrue(enabled.enabled)
        XCTAssertEqual(enabled.generation, 3)
        try await restored.uninstall(installationID: enabled.id, expectedGeneration: 3)
        let empty = try await store.installations()
        XCTAssertTrue(empty.isEmpty)
    }

    func testCorruptedOpaqueEnvelopeCannotBeRestored() async throws {
        let (root, trust, digest) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RaycastStoreDiskRegistry(root: root, trust: trust)
        let staged = try await store.prepare(bytes: trust.bytes, expectedDigest: digest, source: trust.source, grantedCapabilities: ["toast"])
        _ = try await store.activate(staged)
        let stateURL = root.appendingPathComponent("registry.json")
        let clean = try Data(contentsOf: stateURL)
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: clean) as? [String: Any])
        var rows = try XCTUnwrap(envelope["records"] as? [[String: Any]])
        rows[0]["grants"] = ["toast", "clipboard"]
        envelope["records"] = rows
        try JSONSerialization.data(withJSONObject: envelope).write(to: stateURL, options: .atomic)
        do { _ = try await store.installations(); XCTFail("A changed disk grant cannot expand artifact authority") }
        catch { XCTAssertEqual(error as? Failure, .capability) }
        rows[0]["grants"] = ["toast"]
        let changed = Data("changed".utf8)
        rows[0]["bytes"] = changed.base64EncodedString()
        rows[0]["digest"] = SHA256.hash(data: changed).map { String(format: "%02x", $0) }.joined()
        envelope["records"] = rows
        try JSONSerialization.data(withJSONObject: envelope).write(to: stateURL, options: .atomic)
        do { _ = try await store.installations(); XCTFail("Checksum without trusted provenance is insufficient") }
        catch { XCTAssertEqual(error as? Failure, .integrity) }
    }

}
