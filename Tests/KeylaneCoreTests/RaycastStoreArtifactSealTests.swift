import CryptoKit
import XCTest
@testable import KeylaneCore

private final class FixtureRegistryAnchor: RaycastStoreRegistryAnchor, @unchecked Sendable {
    private let lock = NSLock()
    private var digest: String?
    func verify(expectedDigest: String?) throws {
        try lock.withLock {
            guard digest == expectedDigest else { throw RaycastStoreDiskRegistry.Failure.anchor }
        }
    }
    func advance(previousDigest: String?, to nextDigest: String) throws {
        try lock.withLock {
            guard digest == previousDigest else { throw RaycastStoreDiskRegistry.Failure.anchor }
            digest = nextDigest
        }
    }
}

private struct FixtureSealTrust: RaycastStoreArtifactTrust {
    let seal: RaycastStoreArtifactSeal
    var failRevocation = false

    func verify(bytes: Data, source: RaycastStoreSource, installationID: UUID) throws -> RaycastStoreTrustedDescription {
        try seal.verify(bytes: bytes, source: source, installationID: installationID)
    }
    func revoke(installationID: UUID, before generation: UInt64) async throws {
        if failRevocation { throw CocoaError(.fileWriteUnknown) }
    }
}

@MainActor
private final class SyntheticSealDriver: StoreRuntimeBridge.IsolatedEngine {
    private(set) var buildCount = 0
    private(set) var runGenerations: [UInt64] = []
    func verifiedRuntimeDigest() throws -> String { String(repeating: "b", count: 64) }
    func build(projectEnvelope envelope: Data, entry: String, runtimeDigest: String) async throws -> Data {
        guard runtimeDigest == (try verifiedRuntimeDigest()), !envelope.isEmpty, ["src/hello.js", "src/view.tsx"].contains(entry) else {
            throw StoreRuntimeBridge.Rejection.runtimeIdentity
        }
        buildCount += 1
        return Data("self-authored inert artifact contents".utf8)
    }
    func run(artifact: Data,
                         receipt: StoreRuntimeBridge.Receipt, installation: StoreRuntimeBridge.Installation) async throws {
        guard receipt.provenance.runtimeDigest == (try verifiedRuntimeDigest()), artifact == Data("self-authored inert artifact contents".utf8),
              receipt.provenance.installation.id == installation.id else {
            throw StoreRuntimeBridge.Rejection.artifactIdentity
        }
        runGenerations.append(installation.generation)
    }
}

final class RaycastStoreArtifactSealTests: XCTestCase {
    private let digest = String(repeating: "b", count: 64)
    private let commandID = "extension:raycast:fixture/seal-fixture/hello"

    @MainActor
    func testLegacyScopedPayloadEncodingIsUnchangedAndStillVerified() async throws {
        let (seal, issued, source, installation, publicKey) = try await fixture(scoped: [commandID: ["toast"]])
        struct Envelope: Decodable { let schema: Int; let payload: Data }
        let envelope = try JSONDecoder().decode(Envelope.self, from: issued.bytes)
        XCTAssertEqual(envelope.schema, 3)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: envelope.payload) as? [String: Any])
        XCTAssertNil(payload["rendererIdentity"])
        let canonicalLegacy = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        XCTAssertEqual(envelope.payload, canonicalLegacy)
        _ = try seal.verify(bytes: issued.bytes, source: source, installationID: installation)
        let buildRecipe = try MacOSExtensionBuild.Recipe(compilerSHA256:String(repeating:"1",count:64),helperSHA256:String(repeating:"2",count:64))
        let alternate = RaycastStoreArtifactSeal.Recipe(identifier:"test-only",runtimeDigest:digest,qualifiedAPIVersions:[],buildRecipe:buildRecipe,rendererIdentity:.react1931)
        let alternateSeal = try RaycastStoreArtifactSeal(publicKey:publicKey,recipe:alternate)
        XCTAssertThrowsError(try alternateSeal.verify(bytes:issued.bytes,source:source,installationID:installation)) {
            XCTAssertEqual($0 as? RaycastStoreArtifactSeal.Failure,.recipe)
        }
    }

    @MainActor
    private func fixture(scoped: [String: Set<String>]? = nil, additionalViewGrants: Set<String> = [], second: Bool = false, buildSecond: Bool = true) async throws -> (RaycastStoreArtifactSeal, RaycastStoreInstallCoordinator.BuiltArtifact,
                                             RaycastStoreSource, UUID, P256.Signing.PublicKey) {
        let privateKey = P256.Signing.PrivateKey() // Disposable in-memory test only.
        let recipe = RaycastStoreArtifactSeal.Recipe(identifier: "test-only", runtimeDigest: digest, qualifiedAPIVersions: [])
        let seal = try RaycastStoreArtifactSeal(publicKey: privateKey.publicKey, recipe: recipe)
        let revision = String(repeating: "a", count: 40)
        let source = try RaycastStoreSource(slug: "seal-fixture", catalog: .init(revision: revision, slugs: ["seal-fixture"]))
        var commands = [["name": "hello", "title": "Hello", "mode": "no-view"]]
        var files = ["src/hello.js": Data("// self-authored fixture; never executed".utf8)]
        if second {
            commands.append(["name": "view", "title": "View", "mode": "view"])
            files["src/view.tsx"] = Data("// second entry".utf8)
        }
        files["package.json"] = try JSONSerialization.data(withJSONObject: [
            "name": "seal-fixture", "author": "fixture", "title": "Seal", "commands": commands
        ])
        let tree = files.map { path, data -> [String: Any] in
            let sha = Insecure.SHA1.hash(data: Data("blob \(data.count)\0".utf8) + data).map { String(format: "%02x", $0) }.joined()
            return ["path": path, "sha": sha, "size": data.count, "mode": "100644", "type": "blob"]
        } + [["path": "src", "sha": revision, "mode": "040000", "type": "tree"]]
        let snapshot = try RaycastStoreSnapshot(source: source, treeSHA: revision,
            recursiveTreeJSON: JSONSerialization.data(withJSONObject: ["sha": revision, "truncated": false, "tree": tree]))
        let project = try RaycastStoreBuildProject(source: .init(snapshot: snapshot, files: files), supportedRuntimeAPIVersions: [], tarballs: [:])
        let id = UUID()
        let driver = SyntheticSealDriver()
        let bridge = StoreRuntimeBridge(engine: engine(driver)) { identity, operation in
            identity.id == id.uuidString && identity.generation == 0 && operation == .stagingBuild
        }
        var built: [StoreRuntimeBridge.BuiltCommand] = []
        for entry in ["src/hello.js"] + (second && buildSecond ? ["src/view.tsx"] : []) {
            built.append(try await bridge.prepare(installation: .init(id: id.uuidString, generation: 0), entry: entry,
                files: project.files.map { .init(path: $0.path, body: $0.body) }))
        }
        XCTAssertEqual(driver.buildCount, second && buildSecond ? 2 : 1)
        let issued = try seal.issue(source: source, installationID: id, project: project, built: built,
            capabilities: second ? (buildSecond ? Set(["feedback.toast", "view.render"]).union(additionalViewGrants) : ["feedback.toast"]) : ["toast"], commandCapabilities: scoped, sign: { try privateKey.signature(for: $0) })
        return (seal, issued, source, id, privateKey.publicKey)
    }

    @MainActor
    func testSignedCommandGrantsKeepSiblingAndUnknownCommandsSeparate() async throws {
        let view = "extension:raycast:fixture/seal-fixture/view"
        let (seal, artifact, source, id, _) = try await fixture(
            scoped: [commandID: ["feedback.toast"], view: ["view.render"]], second: true)
        let trusted = try seal.verify(bytes: artifact.bytes, source: source, installationID: id)
        XCTAssertEqual(trusted.requiredCapabilities, ["feedback.toast", "view.render"])
        XCTAssertEqual(trusted.capabilities(for: commandID), ["feedback.toast"])
        XCTAssertEqual(trusted.capabilities(for: view), ["view.render"])
        XCTAssertEqual(trusted.capabilities(for: "unknown"), [])
        XCTAssertTrue(MacOSExtensionRunAdmission.supports(commandID: commandID, trusted: trusted))
        XCTAssertTrue(MacOSExtensionRunAdmission.supports(commandID: view, trusted: trusted))
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: artifact.bytes) as? [String: Any])
        envelope["schema"] = 1
        let downgraded = try JSONSerialization.data(withJSONObject: envelope)
        XCTAssertThrowsError(try seal.verify(bytes: downgraded, source: source, installationID: id)) {
            XCTAssertEqual($0 as? RaycastStoreArtifactSeal.Failure, .untrusted)
        }
    }

    @MainActor
    func testReviewedAIRequestGrantBindsSignedCommandGenerationAndRevocation() async throws {
        let view = "extension:raycast:fixture/seal-fixture/view"
        let capability = MacOSReviewedAIAsk.capability
        let (seal, artifact, source, id, _) = try await fixture(
            scoped: [commandID: ["feedback.toast"], view: ["view.render", capability]],
            additionalViewGrants: [capability], second: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let anchor = FixtureRegistryAnchor()
        let registry = try RaycastStoreDiskRegistry(root: root, trust: FixtureSealTrust(seal: seal), anchor: anchor)
        let prepared = try await registry.prepare(bytes: artifact.bytes, expectedDigest: artifact.digest, source: source,
                                                  grantedCapabilities: artifact.capabilities, installationID: id)
        let initial = try await registry.activate(prepared)
        let connection = UUID()
        XCTAssertEqual(initial.reviewedAICommands, [view])
        XCTAssertTrue(initial.aiRequestAuthorizations.isEmpty)
        do {
            _ = try await registry.setAIRequestAuthorization(installation: initial, commandID: commandID, connectionID: connection)
            XCTFail("Unsigned sibling permission changed")
        } catch RaycastStoreDiskRegistry.Failure.capability {}

        let granted = try await registry.setAIRequestAuthorization(installation: initial, commandID: view, connectionID: connection)
        let authorization = try XCTUnwrap(granted.aiRequestAuthorizations[view])
        XCTAssertEqual(authorization.connectionID, connection)
        XCTAssertNil(authorization.modelSelector)
        let reopened = try RaycastStoreDiskRegistry(root: root, trust: FixtureSealTrust(seal: seal), anchor: anchor)
        try await reopened.validateAIRequestAuthorization(installation: granted, commandID: view, authorization: authorization)
        do {
            _ = try await reopened.setAIRequestAuthorization(installation: initial, commandID: view, connectionID: UUID())
            XCTFail("Stale settings may not replace a newer grant")
        } catch RaycastStoreDiskRegistry.Failure.stale {}
        let selector = "raycast-sdk:OpenAI_GPT-4.1_mini"
        do {
            _ = try await reopened.setAIRequestAuthorization(installation: granted, commandID: view,
                connectionID: connection, modelSelector: "untrusted-provider-id")
            XCTFail("Provider IDs must not be accepted as SDK selectors")
        } catch RaycastStoreDiskRegistry.Failure.capability {}
        let mapped = try await reopened.setAIRequestAuthorization(installation: granted, commandID: view,
            connectionID: connection, modelSelector: selector)
        let mappedAuthorization = try XCTUnwrap(mapped.aiRequestAuthorizations[view])
        XCTAssertNotEqual(mappedAuthorization, authorization)
        XCTAssertEqual(mappedAuthorization.modelSelector, selector)
        XCTAssertEqual(mappedAuthorization.connectionID, connection)
        let reopenedMapped = try RaycastStoreDiskRegistry(root: root, trust: FixtureSealTrust(seal: seal), anchor: anchor)
        try await reopenedMapped.validateAIRequestAuthorization(installation: mapped, commandID: view, authorization: mappedAuthorization)
        do {
            try await reopenedMapped.validateAIRequestAuthorization(installation: granted, commandID: view, authorization: authorization)
            XCTFail("Changing only the model selector must retire the old grant")
        } catch RaycastStoreDiskRegistry.Failure.capability {}
        let revoked = try await reopenedMapped.setAIRequestAuthorization(installation: mapped, commandID: view, connectionID: nil)
        XCTAssertTrue(revoked.aiRequestAuthorizations.isEmpty)
        let restored = try await reopened.setAIRequestAuthorization(installation: revoked, commandID: view, connectionID: connection)
        XCTAssertNotEqual(authorization, restored.aiRequestAuthorizations[view])
        do {
            try await reopened.validateAIRequestAuthorization(installation: granted, commandID: view, authorization: authorization)
            XCTFail("Regrant must not restore old authorization")
        } catch RaycastStoreDiskRegistry.Failure.capability {}
        do {
            try await reopened.validateAIRequestAuthorization(installation: mapped, commandID: view, authorization: mappedAuthorization)
            XCTFail("Regrant did not include the old selector")
        } catch RaycastStoreDiskRegistry.Failure.capability {}
        let disabled = try await reopened.setEnabled(installationID: id, expectedGeneration: restored.generation, enabled: false)
        let reenabled = try await reopened.setEnabled(installationID: id, expectedGeneration: disabled.generation, enabled: true)
        XCTAssertTrue(reenabled.aiRequestAuthorizations.isEmpty)
        do {
            _ = try await reopened.setAIRequestAuthorization(installation: restored, commandID: view, connectionID: connection)
            XCTFail("An older installation cannot grant access")
        } catch RaycastStoreDiskRegistry.Failure.stale {}
    }

    @MainActor
    func testSkippedManifestCommandIsNotInstalledOrGivenGrants() async throws {
        let (seal, artifact, source, id, _) = try await fixture(
            scoped: [commandID: ["feedback.toast"]], second: true, buildSecond: false)
        let trusted = try seal.verify(bytes: artifact.bytes, source: source, installationID: id)
        XCTAssertEqual(trusted.manifest.commands.map(\.id), [commandID])
        XCTAssertTrue(MacOSExtensionRunAdmission.supports(commandID: commandID, trusted: trusted))
        XCTAssertFalse(MacOSExtensionRunAdmission.supports(commandID: "extension:raycast:fixture/seal-fixture/view", trusted: trusted))
    }

    @MainActor
    func testScopedSealRejectsMissingCommandAndUnionMismatch() async throws {
        let view = "extension:raycast:fixture/seal-fixture/view"
        let invalid: [[String: Set<String>]] = [
            [commandID: ["feedback.toast", "view.render"]],
            [commandID: ["feedback.toast"], view: ["view.render", "clipboard.read"]],
            [commandID: ["feedback.toast"], view: [], "unknown": ["view.render"]]
        ]
        for table in invalid {
            do {
                _ = try await fixture(scoped: table, second: true)
                XCTFail("Invalid command grants were sealed")
            } catch { XCTAssertEqual(error as? RaycastStoreArtifactSeal.Failure, .command) }
        }
    }

    #if KEYLANE_LOCAL_STORE_TEST
    func testLocalViewEntriesPreserveImportedCommandsAndAuthenticateWrappers() throws {
        typealias Build = MacOSExtensionBuild
        let first = "src/sub/extensions.tsx", second = "src/sub/install.tsx", plain = "src/run.ts"
        let original = Data("export const useLocalExtensions = () => 7; export default () => 1".utf8)
        let files: [Build.File] = [
            .init(path: "package.json", body: Data("{}".utf8)),
            .init(path: first, body: original),
            .init(path: second, body: Data(#"import { useLocalExtensions } from "./extensions"; export default useLocalExtensions"#.utf8)),
            .init(path: plain, body: Data("export default () => 3".utf8)),
            .init(path: Build.reactViewRuntimeModule, body: Data()),
            .init(path: Build.viewAPIAdapterPath, body: Data()),
            .init(path: Build.viewUtilsAdapterPath, body: Data())
        ]
        let entries = [first, second, plain]
        let plan = try Build.Plan.localViews(files: files, entries: entries, views: [first, second], timerViews: [])
        let decoded = try JSONDecoder().decode(Build.Plan.self, from: Build.encode(plan))
        XCTAssertEqual(try decoded.digest, try plan.digest)
        XCTAssertEqual(decoded.entries, entries.sorted())
        XCTAssertEqual(decoded.compilerEntry(plain), plain)
        XCTAssertEqual(decoded.files.first { $0.path == first }?.body, original)
        let path = "src/sub/__keylane-start-extensions.tsx"
        XCTAssertEqual(decoded.compilerEntry(first), path)
        XCTAssertEqual(decoded.files.first { $0.path == path }?.body,
                       MacOSReviewedRaycastViewAdapter.wrapper(command: "extensions.tsx"))
        let missing = plan.files.filter { $0.path != path }
        let forged = Build.File(path: path, body: original)
        for invalid in [missing, missing + [forged]] {
            XCTAssertThrowsError(try Build.Plan(files: invalid, entries: entries, viewEntries: [first, second],
                                               localViewWrappers: true))
        }
        XCTAssertThrowsError(try Build.Plan.localViews(files: files + [forged], entries: entries,
                                                      views: [first, second], timerViews: []))
    }
    #endif

    func testMixedBuildPlanWrapsOnlyViewAndMenuEntries() throws {
        let source = Data("export default () => {}".utf8)
        let files: [MacOSExtensionBuild.File] = [
            .init(path: "package.json", body: Data("{}".utf8)),
            .init(path: "src/run.ts", body: source),
            .init(path: "src/view.tsx", body: source),
            .init(path: "src/menu.tsx", body: source),
            .init(path: MacOSExtensionBuild.reactViewRuntimeModule, body: source),
            .init(path: MacOSExtensionBuild.viewAPIAdapterPath, body: source),
            .init(path: MacOSExtensionBuild.viewUtilsAdapterPath, body: source),
        ]
        let entries = ["src/run.ts", "src/view.tsx", "src/menu.tsx"]
        let plan = try MacOSReviewedRaycastViewAdapter.plan(files: files, entries: entries,
            wrapped: ["src/view.tsx", "src/menu.tsx"], perEntryAdapter: true)
        XCTAssertEqual(plan.viewEntries, ["src/menu.tsx", "src/view.tsx"])
        XCTAssertEqual(Set(plan.entries), Set(entries))
        XCTAssertEqual(plan.files.first { $0.path == "src/run.ts" }?.body, source)
        XCTAssertEqual(plan.files.first { $0.path == "src/__keylane-view-menu.tsx" }?.body, source)
        let decoded = try JSONDecoder().decode(MacOSExtensionBuild.Plan.self, from: JSONEncoder().encode(plan))
        XCTAssertEqual(try decoded.digest, try plan.digest)
        XCTAssertNotEqual(try MacOSExtensionBuild.Plan(files: plan.files, entries: entries).digest, try plan.digest)
    }

    @MainActor
    private func engine(_ driver: SyntheticSealDriver) -> any StoreRuntimeBridge.IsolatedEngine { driver }

    @MainActor
    func testDurableEnvelopeRecoversUnderSamePublicKeyButRejectsDifferentKeyRecipeOrIdentity() async throws {
        let (seal, issued, source, id, key) = try await fixture()
        let trusted = try seal.verify(bytes: issued.bytes, source: source, installationID: id)
        XCTAssertEqual(trusted.manifest.commands.first?.id, commandID)
        XCTAssertEqual(trusted.requiredCapabilities, ["toast"])
        XCTAssertEqual(trusted.capabilities(for: commandID), ["toast"])
        XCTAssertThrowsError(try seal.verify(bytes: issued.bytes, source: source, installationID: UUID())) {
            XCTAssertEqual($0 as? RaycastStoreArtifactSeal.Failure, .identity)
        }
        let shadowKey = P256.Signing.PrivateKey()
        let changedKey = try RaycastStoreArtifactSeal(publicKey: shadowKey.publicKey,
            recipe: .init(identifier: "test-only", runtimeDigest: digest, qualifiedAPIVersions: []))
        XCTAssertThrowsError(try changedKey.verify(bytes: issued.bytes, source: source, installationID: id)) {
            XCTAssertEqual($0 as? RaycastStoreArtifactSeal.Failure, .untrusted)
        }
        let changedRuntime = try RaycastStoreArtifactSeal(publicKey: key,
            recipe: .init(identifier: "test-only", runtimeDigest: String(repeating: "c", count: 64), qualifiedAPIVersions: []))
        XCTAssertThrowsError(try changedRuntime.verify(bytes: issued.bytes, source: source, installationID: id)) {
            XCTAssertEqual($0 as? RaycastStoreArtifactSeal.Failure, .recipe)
        }
        var modified = try XCTUnwrap(JSONSerialization.jsonObject(with: issued.bytes) as? [String: Any])
        let oldPayload = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(modified["payload"] as? String)))
        modified["payload"] = (oldPayload + Data([0x20])).base64EncodedString()
        let forged = try JSONSerialization.data(withJSONObject: modified)
        XCTAssertThrowsError(try seal.verify(bytes: forged, source: source, installationID: id)) {
            XCTAssertEqual($0 as? RaycastStoreArtifactSeal.Failure, .untrusted)
        }
    }

    @MainActor
    func testSDKExpansionPreservesPreviouslyInstalledSignedCommand() async throws {
        let (oldSeal, issued, source, id, key) = try await fixture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = ProtectedReceiptFixtureStore()
        let registryID = UUID()
        let oldVersions = MacOSBuildProfile.sdkVersionsBeforeJSONFormat
        let oldRecipe = RaycastStoreArtifactSeal.Recipe(identifier: "test-only", runtimeDigest: digest, qualifiedAPIVersions: oldVersions)
        let newRecipe = RaycastStoreArtifactSeal.Recipe(identifier: "test-only", runtimeDigest: digest,
                                                       qualifiedAPIVersions: MacOSBuildProfile.qualifiedRuntimeSDKVersions)
        #if KEYLANE_LOCAL_STORE_TEST
        XCTAssertEqual(newRecipe.qualifiedAPIVersions, oldVersions.union(["1.81.2", "2.15.1"]))
        #else
        XCTAssertEqual(newRecipe.qualifiedAPIVersions, oldVersions.union(["1.81.2"]))
        #endif
        let before = try RaycastStoreProtectedReceiptState(storage: storage, registryID: registryID, publicKey: key, recipe: oldRecipe)
        try before.initializeNewRegistry(observedRegistryDigest: nil)
        let oldRegistry = try RaycastStoreDiskRegistry(root: root, trust: FixtureSealTrust(seal: oldSeal), anchor: before)
        let staged = try await oldRegistry.prepare(bytes: issued.bytes, expectedDigest: issued.digest, source: source,
                                                   grantedCapabilities: issued.capabilities, installationID: id)
        let file = root.appendingPathComponent("registry.json")
        let stagedSnapshot = try Data(contentsOf: file)
        let active = try await oldRegistry.activate(staged)
        let activeSnapshot = try Data(contentsOf: file)

        let upgraded = try RaycastStoreProtectedReceiptState(storage: storage, registryID: registryID, publicKey: key,
                                                            recipe: newRecipe, owner: nil, previousQualifiedAPIVersions: [oldVersions])
        let seal = try RaycastStoreArtifactSeal(publicKey: key, recipe: newRecipe)
        let registry = try RaycastStoreDiskRegistry(root: root, trust: FixtureSealTrust(seal: seal), anchor: upgraded)
        let didMigrate = try await registry.migrateSDKQualifications()
        XCTAssertTrue(didMigrate)
        XCTAssertEqual(try Data(contentsOf: file), activeSnapshot)
        let restored = try await registry.installations()
        XCTAssertEqual(restored.first?.id, active.id)
        XCTAssertEqual(restored.first?.generation, active.generation)
        XCTAssertEqual(restored.first?.enabled, true)
        let artifact = try await registry.validate(installationID: id, generation: active.generation,
                                                   commandID: commandID, capabilities: ["toast"])
        let command = try seal.open(artifact, installation: active, commandID: commandID)
        let driver = SyntheticSealDriver()
        let checkedCommand = commandID
        let bridge = StoreRuntimeBridge(engine: engine(driver)) { installation, operation in
            guard operation == .enabledRun else { return false }
            return (try? await registry.validate(installationID: id, generation: installation.generation,
                                                  commandID: checkedCommand, capabilities: ["toast"])) != nil
        }
        try await bridge.run(artifact: command.bytes, expectedReceipt: command.receipt,
                             installation: .init(id: id.uuidString, generation: active.generation))
        XCTAssertEqual(driver.runGenerations, [active.generation])
        let didMigrateAgain = try await registry.migrateSDKQualifications()
        XCTAssertFalse(didMigrateAgain)
        try stagedSnapshot.write(to: file, options: .atomic)
        do {
            _ = try await registry.installations()
            XCTFail("The old signed snapshot must not revive a previous generation")
        } catch RaycastStoreDiskRegistry.Failure.protectedStateRecovery(.interruptedWriteOrRollback) {}
    }

    @MainActor
    func testReopenedRegistryRejectsRollbackAfterFailedRevocation() async throws {
        let (seal, issued, source, id, key) = try await fixture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let anchor = FixtureRegistryAnchor()
        let first = try RaycastStoreDiskRegistry(root: root, trust: FixtureSealTrust(seal: seal, failRevocation: true), anchor: anchor)
        let staged = try await first.prepare(bytes: issued.bytes, expectedDigest: issued.digest, source: source,
                                             grantedCapabilities: issued.capabilities, installationID: id)
        let active = try await first.activate(staged)
        let path = root.appendingPathComponent("registry.json")
        let oldActiveState = try Data(contentsOf: path)
        let current = try RaycastStoreArtifactSeal(publicKey: key,
            recipe: .init(identifier: "test-only", runtimeDigest: digest, qualifiedAPIVersions: []))
        let reopened = try RaycastStoreDiskRegistry(root: root, trust: FixtureSealTrust(seal: current), anchor: anchor)
        let restored = try await reopened.installations()
        XCTAssertEqual(restored.first?.id, id)
        let artifact = try await reopened.validate(installationID: id, generation: 1, commandID: commandID, capabilities: ["toast"])
        let command = try current.open(artifact, installation: active, commandID: commandID)
        XCTAssertEqual(command.receipt.provenance.installation.id, id.uuidString)
        XCTAssertEqual(command.receipt.provenance.installation.generation, 0)
        let runDriver = SyntheticSealDriver()
        let bridge = StoreRuntimeBridge(engine: engine(runDriver)) { installation, operation in
            guard operation == .enabledRun, installation.id == id.uuidString else { return false }
            return (try? await reopened.validate(installationID: id, generation: installation.generation,
                                                 commandID: self.commandID, capabilities: ["toast"])) != nil
        }
        let enabled = StoreRuntimeBridge.Installation(id: id.uuidString, generation: 1)
        try await bridge.run(artifact: command.bytes, expectedReceipt: command.receipt, installation: enabled)
        XCTAssertEqual(runDriver.runGenerations, [1])
        do { try await first.uninstall(installationID: id, expectedGeneration: 1); XCTFail() }
        catch { XCTAssertEqual((error as? CocoaError)?.code, .fileWriteUnknown) }
        let quarantined = try await reopened.installations()
        XCTAssertEqual(quarantined.first?.enabled, false)
        XCTAssertEqual(quarantined.first?.generation, 2)
        do { try await bridge.run(artifact: command.bytes, expectedReceipt: command.receipt, installation: enabled); XCTFail() }
        catch { XCTAssertEqual(error as? StoreRuntimeBridge.Rejection, .staleInstallation) }
        XCTAssertEqual(runDriver.runGenerations, [1])
        do { _ = try await reopened.validate(installationID: id, generation: 2, commandID: commandID, capabilities: []); XCTFail() }
        catch { XCTAssertEqual(error as? RaycastStoreDiskRegistry.Failure, .inactive) }

        try oldActiveState.write(to: path, options: .atomic)
        do { _ = try await reopened.installations(); XCTFail("Old valid signature must not revive this version of the registry") }
        catch { XCTAssertEqual(error as? RaycastStoreDiskRegistry.Failure, .anchor) }
        try FileManager.default.removeItem(at: path)
        do { _ = try await reopened.installations(); XCTFail("Deletion must not reset established authority") }
        catch { XCTAssertEqual(error as? RaycastStoreDiskRegistry.Failure, .anchor) }
    }
}
