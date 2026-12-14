import CryptoKit
import Darwin
import os
import XCTest
@testable import KeylaneCore

private final class M1Anchor: RaycastStoreRegistryAnchor, @unchecked Sendable {
    let lock = NSLock(); var head: String?; var failAfterAdvance = false; var missing = false
    func verify(expectedDigest: String?) throws {
        try lock.withLock { guard !missing, head == expectedDigest else { throw RaycastStoreDiskRegistry.Failure.anchor } }
    }
    func advance(previousDigest: String?, to nextDigest: String) throws {
        try lock.withLock {
            guard !missing, head == previousDigest else { throw RaycastStoreDiskRegistry.Failure.anchor }
            head = nextDigest
            if failAfterAdvance { failAfterAdvance = false; throw CocoaError(.fileWriteUnknown) }
        }
    }
}
private final class M1Trust: RaycastStoreArtifactTrust, @unchecked Sendable {
    let seal: RaycastStoreArtifactSeal
    var stopFails = false
    var stopped: [UInt64] = []
    let admission: MacOSExtensionRunAdmission?
    init(_ seal: RaycastStoreArtifactSeal, admission: MacOSExtensionRunAdmission? = nil) {
        self.seal = seal
        self.admission = admission
    }
    func quarantine(installationID: UUID, before generation: UInt64) throws {
        admission?.quarantine(installationID: installationID, before: generation)
    }
    func verify(bytes: Data, source: RaycastStoreSource, installationID: UUID) throws -> RaycastStoreTrustedDescription {
        try seal.verify(bytes: bytes, source: source, installationID: installationID)
    }
    func revoke(installationID: UUID, before generation: UInt64) async throws {
        await admission?.revoke(installationID: installationID, before: generation)
        if stopFails { throw CocoaError(.fileWriteUnknown) }; stopped.append(generation)
    }
}

private struct UUIDRefreshFixtureService: RaycastStoreInstallationService {
    let seal: RaycastStoreArtifactSeal
    let replacement: RaycastStoreInstallCoordinator.BuiltArtifact
    let buildTarget: RaycastStoreBuildDependencies.Target = .macOSArm64
    func qualifiedAPIVersions() async throws -> Set<String> { ["1.93.2"] }
    func verify(bytes: Data, source: RaycastStoreSource, installationID: UUID) throws -> RaycastStoreTrustedDescription {
        try seal.verify(bytes: bytes, source: source, installationID: installationID)
    }
    func build(project: RaycastStoreBuildProject, source: RaycastStoreSource, installationID: UUID) async throws
        -> RaycastStoreInstallCoordinator.BuiltArtifact { replacement }
    func readiness(_ context: RaycastStoreInstallCoordinator.RunContext) async throws -> RaycastStoreLaunchReadiness { .ready }
    func runCurrent(_ context: RaycastStoreInstallCoordinator.RunContext) async throws {}
    func revoke(installationID: UUID, before generation: UInt64) async throws {}
}

@MainActor final class MacOSStoreBuildTests: XCTestCase {
    func testCustomDiceSettingsLinkIsBoundToReviewedForegroundInvocation() throws {
        let id = UUID()
        let installation = StoreRuntimeBridge.Installation(id: id.uuidString, generation: 42)
        let entry = MacOSReviewedCustomDice.entry
        func link(_ command: String, _ grants: Set<String>, _ input: MacOSReviewedCommandLifecycle.Input = .init(),
                  _ target: StoreRuntimeBridge.Installation? = nil) -> MacOSNoViewCapabilities.FeedbackSettingsLink? {
            .reviewed(commandID: command, installation: target ?? installation, grants: grants, invocation: input)
        }

        let active = try XCTUnwrap(link(entry.commandID, entry.capabilities))
        XCTAssertEqual(active.installationID, id)
        XCTAssertEqual(active.generation, 42)
        XCTAssertEqual(active.commandID, entry.commandID)
        XCTAssertNil(link("extension:raycast:yonbergman/dice-and-coin/throw-dice", entry.capabilities))
        XCTAssertNil(link(entry.commandID, entry.capabilities.subtracting(["preferences.read"])))
        XCTAssertNil(link(entry.commandID, entry.capabilities, .init(type: .background)))
        XCTAssertNil(link(entry.commandID, entry.capabilities, .init(forwarded: true)))
        XCTAssertNil(link(entry.commandID, entry.capabilities, .init(), .init(id: "invalid", generation: 42)))

        var toast = RaycastStoreToastState()
        let forged = #"{"operation":"show","id":1,"title":"Oops","style":"FAILURE","settings":{"commandID":"other"}}"#
        XCTAssertThrowsError(try toast.apply(forged, from: id))
    }

    func testDesktopHUDIsDistinctAndCannotBeUpdatedAsToast() throws {
        let ticket = UUID()
        var state = RaycastStoreToastState()
        let hud = #"{"operation":"hud","id":2,"title":"Copied","style":"SUCCESS"}"#
        let toast = #"{"operation":"show","id":1,"title":"Preparing","style":"ANIMATED"}"#
        XCTAssertFalse(try state.apply(toast, from: ticket).isHUD)
        XCTAssertThrowsError(try state.apply(hud.replacingOccurrences(of: "SUCCESS", with: "FAILURE"), from: ticket))
        XCTAssertTrue(try state.apply(hud, from: ticket).isHUD)
        XCTAssertThrowsError(try state.apply(hud, from: ticket))
        XCTAssertThrowsError(try state.apply(hud.replacingOccurrences(of: "hud", with: "update"), from: ticket))
        XCTAssertFalse(state.finish(ticket))
    }

    let key = P256.Signing.PrivateKey()
    func testReviewedCommandCohortsBindRevisionVersionModeAndGrants() throws {
        typealias Group = (names: [String], mode: RaycastExtensionManifest.Mode, grants: Set<String>)
        typealias Cohort = (identity: String, revision: String, sdk: String, groups: [Group])
        let sharedRevision = "6fa104a181b1d68d1b012a363eb5c8f7cfa92409"
        let unixRevision = "e38232e713cc42a58cac81b8d3af9261fd1624e5"
        let batch18And19Revision = "a35d16d7452ec42feaa1a1b7a62ba0fbceaf8ed6"
        let uuidGrants: Set<String> = ["preferences.read", "feedback.toast", "clipboard.write"]
        let clipboardTransformGrants: Set<String> = ["clipboard.text.read", "clipboard.write", "feedback.toast"]
        let cohorts: [Cohort] = [
            ("jmaeso/uuid-generator", "886cbd73fe377ad1d8f0c17083e6cd4c96748a33", "1.93.2", [
                (["formatUuid", "parseTypeID", "packTypeID"], .noView, uuidGrants),
                (["generate", "generateV5", "generateV7", "generateUlid", "generateTypeID"], .noView,
                 uuidGrants.union(["storage.request"])),
                (["viewHistory"], .view, ["view.render", "clipboard.write", "storage.request"]),
            ]),
            ("peduarte/silent-mention", sharedRevision, "1.85.2", [
                (["copy-zero-width-space", "index"], .noView, ["feedback.toast", "clipboard.write"]),
            ]),
            ("AntonNiklasson/lorem-ipsum", sharedRevision, "2.12.1", [
                (["markdown", "html", "paragraphs", "sentences", "words"], .noView,
                 ["preferences.read", "feedback.toast", "clipboard.write", "navigation.close"]),
            ]),
            ("thomas/work-time-countdown", "72ab63313b0e2f0afbeb8eae9a6b48435583037e", "1.43.2", [
                (["index"], .menuBar, ["view.render", "preferences.read", "preferences.open", "command.metadata"]),
            ]),
            ("taha_harradi/chmod-lookup", "d1e3f6e498147698d981c6a1d5be848b80a6c744", "1.104.24", [
                (["chmod"], .view, ["view.render", "clipboard.write"]),
            ]),
            ("destiner/unix-timestamp", unixRevision, "1.104.25", [
                (["current-timestamp"], .noView, ["clipboard.write", "feedback.toast", "preferences.read"]),
                (["timestamp-to-date"], .view, ["view.render", "preferences.read"]),
                (["date-to-timestamp"], .view, ["view.render", "preferences.read", "clipboard.write"]),
            ]),
            ("yonbergman/dice-and-coin", batch18And19Revision, "1.104.25", [
                (["toss-coin", "throw-dice"], .noView, ["feedback.toast", "feedback.toast.live", "runtime.short-timers"]),
                (["throw-custom-dice"], .noView, ["preferences.read", "command.metadata", "feedback.toast",
                                                 "feedback.toast.live", "runtime.short-timers"]),
            ]),
            ("yasinozmeen/random-date-generator", batch18And19Revision, "1.104.25", [
                (["generate"], .view, ["view.render", "preferences.read", "clipboard.write", "preferences.open"]),
            ]),
            ("DanielSinclair/base64", batch18And19Revision, "1.104.25", [
                (["encode", "decode"], .noView, clipboardTransformGrants.union(["navigation.close"])),
            ]),
            ("unreadablename/slugify", batch18And19Revision, "1.104.25", [
                (["slugify"], .noView, clipboardTransformGrants),
            ]),
            ("erics118/change-case", batch18And19Revision, "1.104.25", [
                (["convert-alternating-case", "convert-camel-case", "convert-capital-case", "convert-constant-case",
                  "convert-dot-case", "convert-header-case", "convert-kebab-case", "convert-kebab-upper-case",
                  "convert-lower-case", "convert-lower-first", "convert-no-case", "convert-pascal-case",
                  "convert-pascal-snake-case", "convert-path-case", "convert-random-case", "convert-sentence-case",
                  "convert-snake-case", "convert-swap-case", "convert-title-case", "convert-upper-case",
                  "convert-upper-first"], .noView, clipboardTransformGrants.union(
                    ["desktop.selection.transform", "clipboard.paste", "preferences.read", "navigation.popToRoot"])),
            ]),
            ("skyline-123/markdown-to-plain-text", batch18And19Revision, "1.104.25", [
                (["index"], .noView, ["clipboard.text.read", "clipboard.paste", "feedback.toast"]),
            ]),
            ("destiner/json-format", "e38232e713cc42a58cac81b8d3af9261fd1624e5", "1.81.2", [
                (["formatToJsonValue"], .view, ["view.render", "storage.request", "clipboard.write"]),
                (["formatClipboard"], .noView, ["clipboard.text.read", "clipboard.write", "clipboard.paste",
                                                "preferences.read", "navigation.close", "feedback.toast"]),
                (["formatSelection"], .noView, ["desktop.selection.transform", "clipboard.write", "clipboard.paste",
                                                "preferences.read", "navigation.close", "feedback.toast"]),
                (["formatJsonLines", "index"], .view, ["view.render", "clipboard.write", "clipboard.paste", "preferences.read"]),
                (["formatSelectionAndShow"], .view, ["view.render", "desktop.selection.read", "clipboard.write", "preferences.read"]),
            ]),
        ]
        var allExpectedIDs = Set<String>()
        for cohort in cohorts {
            let slug = try XCTUnwrap(cohort.identity.split(separator: "/").last.map(String.init))
            let source = try RaycastStoreSource(slug: slug, catalog: .init(revision: cohort.revision, slugs: [slug]))
            let reviewed = try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: cohort.sdk)
            var expectedIDs = Set<String>()
            for group in cohort.groups {
                for name in group.names {
                    let id = "extension:raycast:\(cohort.identity)/\(name)"
                    XCTAssertTrue(expectedIDs.insert(id).inserted, id)
                    XCTAssertTrue(allExpectedIDs.insert(id).inserted, id)
                    let entry = try XCTUnwrap(reviewed.first { $0.commandID == id }, id)
                    XCTAssertEqual(entry.slug, slug, id)
                    XCTAssertEqual(entry.revision, cohort.revision, id)
                    XCTAssertEqual(entry.apiVersion, cohort.sdk, id)
                    XCTAssertEqual(entry.mode, group.mode, id)
                    XCTAssertEqual(entry.capabilities, group.grants, id)
                    if entry.mode == .noView {
                        XCTAssertTrue(entry.capabilities.isSubset(of: MacOSNoViewCapabilities.supported), id)
                    }
                }
            }
            XCTAssertEqual(reviewed.map(\.commandID).sorted(), expectedIDs.sorted(), slug)
            XCTAssertThrowsError(try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: "0.0.0"), slug)
            let differentRevision = try RaycastStoreSource(slug: slug,
                catalog: .init(revision: String(repeating: "0", count: 40), slugs: [slug]))
            XCTAssertThrowsError(try MacOSReviewedRaycastCommand.buildEntries(for: differentRevision, apiVersion: cohort.sdk), slug)
        }
        XCTAssertEqual(MacOSReviewedRaycastCommand.entries.map(\.commandID).sorted(), allExpectedIDs.sorted())
    }

    func testReviewedStoreToolsDoNotGrantOrdinaryCommandAdmission() throws {
        let tools = MacOSReviewedStoreTool.production
        XCTAssertEqual(tools.map(\.source.slug), ["duck-facts"])
        let tool = try XCTUnwrap(tools.first)
        XCTAssertEqual(tool.source.revision, "e38232e713cc42a58cac81b8d3af9261fd1624e5")
        XCTAssertEqual(tool.sdkVersion, "1.104.25")
        XCTAssertEqual(Set(tool.entries.keys), ["src/tools/generate-fact.ts"])
        XCTAssertTrue(MacOSReviewedRaycastCommand.commands(for: tool.source).isEmpty)
        XCTAssertThrowsError(try MacOSReviewedRaycastCommand.buildEntries(for: tool.source, apiVersion: "1.104.25"))
    }

    func testUUIDSameRevisionRefreshPreservesInstallationAndActivatesNewCommands() async throws {
        let (fixture, project, data) = try MacOSIdentifierGenerationFoundationTests.fixtureProject()
        let source = project.source
        let reviewed = MacOSReviewedRaycastCommand.entries.filter { $0.slug == source.slug }
        let manifest = try MacOSReviewedRaycastCommand.manifest(data: data, files: Set(project.files.map(\.path)),
            source: source, apiVersion: project.runtimeAPIVersion)
        XCTAssertEqual(manifest.commands.count, 9)
        let build = try MacOSExtensionBuild.Recipe(compilerSHA256: String(repeating: "1", count: 64),
                                                  helperSHA256: String(repeating: "2", count: 64))
        let runtime = String(repeating: "3", count: 64)
        let seal = try RaycastStoreArtifactSeal(publicKey: key.publicKey, recipe: .init(identifier: "refresh-fixture",
            runtimeDigest: runtime, qualifiedAPIVersions: ["1.93.2"], buildRecipe: build))
        for originalCount in [1, 3, 8] {
            let id = UUID()
            let oldIDs = Set(reviewed.prefix(originalCount).map(\.commandID))
            func issue(ids: Set<String>) throws -> RaycastStoreInstallCoordinator.BuiltArtifact {
                let paths = Set(manifest.commands.filter { ids.contains($0.id) }.map(\.entry))
                let selected = try manifest.selectingStoreEntries(paths)
                let grants = Dictionary(uniqueKeysWithValues: reviewed.filter { ids.contains($0.commandID) }.map { ($0.commandID, $0.capabilities) })
                let plan = try MacOSReviewedRaycastViewAdapter.installationPlan(project: project, manifest: selected, commandGrants: grants)
                let outputs = try selected.commands.map { command in
                    MacOSExtensionBuild.File(path: command.entry, body: try Data(contentsOf: fixture
                        .appendingPathComponent("bundles/" + URL(fileURLWithPath: command.entry).lastPathComponent + ".js")))
                }
                let req = try MacOSExtensionBuild.Request(recipe: build, plan: plan)
                let artifact = try MacOSExtensionBuild.Artifact(request: req, reply: .init(id: req.id,
                    recipeDigest: build.digest, projectDigest: plan.digest, commands: outputs))
                let digest = try StoreRuntimeBridge.projectDigest(entry: plan.entries[0],
                    files: project.files.map { .init(path: $0.path, body: $0.body) })
                let built = outputs.map { value in
                    StoreRuntimeBridge.BuiltCommand(receipt: .init(provenance: .init(installation: .init(id: id.uuidString, generation: 0),
                        entry: value.path, projectDigest: digest, runtimeDigest: runtime), artifactDigest: MacOSExtensionBuild.hash(value.body)),
                        artifact: value.body)
                }
                return try seal.issue(source: source, installationID: id, project: project, built: built,
                    capabilities: Set(grants.values.flatMap { $0 }), commandCapabilities: grants,
                    buildArtifact: artifact, sign: { try key.signature(for: $0) })
            }
            let old = try issue(ids: oldIDs)
            let replacement = try issue(ids: Set(reviewed.map(\.commandID)))
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let anchor = M1Anchor()
            let service = UUIDRefreshFixtureService(seal: seal, replacement: replacement)
            let registry = try RaycastStoreDiskRegistry(root: root, trust: service, anchor: anchor)
            let initial = try await registry.prepare(bytes: old.bytes, expectedDigest: old.digest, source: source,
                                                      grantedCapabilities: old.capabilities, installationID: id)
            let installed = try await registry.activate(initial)
            XCTAssertEqual(installed.manifest.commands.count, originalCount)
            func storageTicket(_ generation: UInt64, _ commandID: String) -> StoreGuestRunTicket {
                let installation = StoreRuntimeBridge.Installation(id: id.uuidString, generation: generation)
                return .init(id: UUID(), profileID: id, installation: installation,
                    receipt: .init(provenance: .init(installation: installation, entry: "fixture.js",
                        projectDigest: "", runtimeDigest: ""), artifactDigest: ""),
                    commandID: commandID, capabilities: ["storage.request"], launchContext: .init(),
                    macOSLease: .init(initialState: true), liveLease: { true })
            }
            let storageRoot = root.appendingPathComponent("storage-fixture", isDirectory: true)
            try FileManager.default.createDirectory(at: storageRoot, withIntermediateDirectories: false)
            let generator = try XCTUnwrap(reviewed.first { MacOSReviewedIdentifierGeneration.command($0.commandID) != nil })
            let history = #"[{"uuid":"2ed6657d-e927-568b-95e1-2665a8aea6a2","timestamp":"2026-12-05T00:00:00.000Z","type":"uuidV5"}]"#
            func hex(_ value: String) -> String { value.utf16.map { String(format: "%04x", $0) }.joined() }
            let snapshot = try JSONEncoder().encode([[hex(MacOSReviewedIdentifierGeneration.historyKey), "s" + hex(history)]])
            if originalCount == 8 {
                let storage = MacOSReviewedRaycastStorage(root: storageRoot)
                try storage.write(cache: nil, localStorage: snapshot, for: storageTicket(installed.generation, generator.commandID))
            }
            let pref = RaycastStorePreferenceKey(scope: .extensionWide, name: "upperCaseLetters")
            var preferences = RaycastStorePreferenceChanges()
            preferences.values[pref] = .set(.bool(true))
            try await registry.save(installationID: id, generation: installed.generation, changes: preferences)
            do {
                _ = try await registry.replaceUpdateCandidate(nil, replacing: installed, bytes: old.bytes,
                    expectedDigest: old.digest, source: source, grantedCapabilities: old.capabilities)
                XCTFail("A same-revision candidate that omits the reviewed commands must not replace the existing install")
            } catch RaycastStoreDiskRegistry.Failure.stale {}
            let backend = try RaycastStoreInstallCoordinator(root: root, service: service, anchor: anchor,
                                                              acquireProject: { _, _ in project })
            let installer = RaycastStoreInstaller(backend: backend)
            _ = try await installer.refreshInstalled()
            let same = try await installer.prepareAndInstall(source)
            XCTAssertEqual(same.generation, installed.generation)
            let updated = try await installer.prepareAndUpdate(source, replacing: same)
            XCTAssertEqual(updated.id, id)
            XCTAssertEqual(updated.source, source)
            XCTAssertEqual(updated.generation, installed.generation + 1)
            XCTAssertEqual(updated.manifest.commands.count, 9)
            let stored = try await registry.load(installationID: id, generation: updated.generation)
            XCTAssertEqual(stored.values[pref], .bool(true))
            let readAgain = try RaycastStoreDiskRegistry(root: root, trust: service, anchor: anchor)
            let reopened = try await readAgain.installations()
            XCTAssertEqual(reopened.first?.id, id)
            XCTAssertEqual(reopened.first?.generation, updated.generation)
            let historyTicket = storageTicket(updated.generation, MacOSReviewedIdentifierHistory.commandID)
            let reopenedStorage = MacOSReviewedRaycastStorage(root: storageRoot)
            let persisted = try reopenedStorage.read(for: historyTicket, cache: false, localStorage: true).localStorage
            XCTAssertEqual(persisted, originalCount == 8 ? String(decoding: snapshot, as: UTF8.self) : "[]")
            let trusted = try seal.verify(bytes: replacement.bytes, source: source, installationID: id)
            let typeID = try XCTUnwrap(updated.manifest.commands.first { $0.name == "generateTypeID" })
            let inputs = try MacOSExtensionRunAdmission.launchContext(commandID: typeID.id, trusted: trusted, snapshot: stored,
                                                                      arguments: ["prefix": "demo"])
            XCTAssertEqual(inputs.arguments, ["prefix": "demo", "numberOfUUIDsToGenerate": "1"])
            XCTAssertThrowsError(try MacOSExtensionRunAdmission.launchContext(commandID: typeID.id, trusted: trusted,
                                                                             snapshot: stored, arguments: [:]))
            for command in updated.manifest.commands {
                _ = try await registry.validate(installationID: id, generation: updated.generation, commandID: command.id, capabilities: [])
            }
            do {
                _ = try await registry.validate(installationID: id, generation: installed.generation, commandID: reviewed[0].commandID, capabilities: [])
                XCTFail("Superseded install generation is still accepted")
            } catch RaycastStoreDiskRegistry.Failure.stale {}
            let noOp = try await installer.prepareAndUpdate(source, replacing: updated)
            XCTAssertEqual(noOp.generation, updated.generation)
        }
    }

    func testReviewedCountdownBindsSingleCommandWithoutExpandingSDKQualifications() throws {
        let slug = "work-time-countdown"
        let revision = "72ab63313b0e2f0afbeb8eae9a6b48435583037e"
        let source = try RaycastStoreSource(slug: slug, catalog: .init(revision: revision, slugs: [slug]))
        let commands = try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: "1.43.2")
        let entry = try XCTUnwrap(commands.first)
        XCTAssertEqual(commands.count, 1)
        XCTAssertEqual(entry.commandID, "extension:raycast:thomas/work-time-countdown/index")
        XCTAssertEqual(entry.mode, .menuBar)
        XCTAssertTrue(entry.argumentNames.isEmpty)
        XCTAssertEqual(entry.capabilities, ["view.render", "preferences.read", "preferences.open", "command.metadata"])
        XCTAssertTrue(entry.networkHosts.isEmpty)
        XCTAssertEqual(MacOSBuildProfile.productionRuntimeSDKVersions, MacOSBuildProfile.sdkVersionsBeforeJSONFormat.union(["1.81.2"]))
        let differentRevision = try RaycastStoreSource(slug: slug,
            catalog: .init(revision: String(repeating: "0", count: 40), slugs: [slug]))
        XCTAssertThrowsError(try MacOSReviewedRaycastCommand.buildEntries(for: differentRevision, apiVersion: "1.43.2"))
        XCTAssertThrowsError(try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: "1.93.2"))
        let manifest = #"{"name":"work-time-countdown","title":"Work Time Countdown","author":"thomas","commands":[{"name":"index","title":"Countdown","mode":"menu-bar","interval":"1m"},{"name":"extra","title":"Extra","mode":"no-view"}]}"#
        func parse(_ input: String) throws -> RaycastExtensionManifest {
            try MacOSReviewedRaycastCommand.manifest(data: Data(input.utf8), files: ["src/index.tsx", "src/extra.ts"],
                                                    source: source, apiVersion: entry.apiVersion)
        }
        XCTAssertEqual(try parse(manifest).commands.map(\.id), [entry.commandID])
        XCTAssertThrowsError(try parse(manifest.replacingOccurrences(of: "menu-bar", with: "view")))
        XCTAssertThrowsError(try parse(manifest.replacingOccurrences(of: "thomas", with: "different")))
    }

    // Optional pinned public inputs, staged as inert bytes. CI needs no third-party
    // downloads to run the cohort, archive and prior-receipt tests.
    func testReviewedCountdownOfflineStoreBuildPlan() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let fixturePath = environment["KEYLANE_COUNTDOWN_FIXTURE_ROOT"],
              let reactPath = environment["KEYLANE_REACT_FIXTURE_ROOT"] else {
            throw XCTSkip("Provide the offline Countdown and pinned React fixtures")
        }
        let fixture = URL(fileURLWithPath: fixturePath, isDirectory: true)
        let react = URL(fileURLWithPath: reactPath, isDirectory: true)
        let entry = try XCTUnwrap(MacOSReviewedRaycastCommand.entry(forSlug: "work-time-countdown"))
        let source = try RaycastStoreSource(slug: entry.slug, catalog: .init(revision: entry.revision, slugs: [entry.slug]))
        let snapshot = try MacOSReviewedRaycastCommand.snapshot(for: source)
        let files = try Dictionary(uniqueKeysWithValues: snapshot.files.map {
            ($0.path, try Data(contentsOf: fixture.appendingPathComponent($0.path)))
        })
        let package = try RaycastStoreSourcePackage(snapshot: snapshot, files: files)
        let qualified = MacOSBuildProfile.qualifiedRuntimeSDKVersions
        let originalLock = try XCTUnwrap(files["package-lock.json"])
        XCTAssertThrowsError(try RaycastStoreDependencyPlan(lockJSON: originalLock))
        XCTAssertThrowsError(try RaycastStoreBuildDependencies(source: package, supportedRuntimeAPIVersions: qualified, target: .linuxArm64))
        let selection = try RaycastStoreBuildDependencies(source: package, supportedRuntimeAPIVersions: qualified, target: .macOSArm64)
        XCTAssertEqual(selection.runtimeAPIVersion, "1.43.2")
        XCTAssertEqual(selection.packages.map(\.name), ["date-fns"])
        let staging = try MacOSReviewedRaycastViewAdapter.stagingDependencies(for: source, target: .macOSArm64, selection: selection)
        let tarballs = try Dictionary(uniqueKeysWithValues: staging.archives.map { entry in
            let file = MacOSNodeWebURL.dependencies.contains(where: { $0.path == entry.path })
                ? try MacOSNodeWebURLArchiveTests.archiveURL(for: entry)
                : (entry.name == "date-fns" ? fixture : react).appendingPathComponent(entry.name + ".tgz")
            return (entry.path, try Data(contentsOf: file))
        })
        let node = try XCTUnwrap(staging.archives.first { $0.name == "date-fns" })
        let archive = try XCTUnwrap(tarballs[node.path])
        XCTAssertThrowsError(try RaycastStoreDependencyArchive(tarball: archive, node: node, target: .macOSArm64)) {
            XCTAssertEqual($0 as? RaycastStoreDependencyArchive.Failure, .limit)
        }
        XCTAssertThrowsError(try RaycastStoreDependencyArchive(tarball: archive + Data([0]), node: node,
                                                               target: .macOSArm64, reviewedSource: source)) {
            XCTAssertEqual($0 as? RaycastStoreDependencyArchive.Failure, .integrity)
        }
        let project = try RaycastStoreBuildProject(source: package, supportedRuntimeAPIVersions: qualified,
                                                  tarballs: tarballs, target: .macOSArm64)
        let paths = Set(project.files.map(\.path))
        XCTAssertTrue(paths.contains("node_modules/date-fns/esm/index.js"))
        XCTAssertTrue(paths.contains("node_modules/date-fns/LICENSE.md"))
        XCTAssertFalse(paths.contains("node_modules/date-fns/index.js"))
        let manifest = try MacOSReviewedRaycastCommand.manifest(data: XCTUnwrap(files["package.json"]), files: paths,
                                                               source: source, apiVersion: project.runtimeAPIVersion)
        XCTAssertEqual(manifest.commands.map(\.id), [entry.commandID])
        let command = try XCTUnwrap(manifest.commands.first)
        XCTAssertEqual(command.backgroundIntervalSeconds, 60)
        XCTAssertEqual(command.preferences.map(\.type), ["dropdown", "dropdown", "checkbox"])
        XCTAssertTrue(MacOSExtensionRunAdmission.supports(command: command, manifest: manifest, capabilities: entry.capabilities))
        XCTAssertFalse(MacOSExtensionRunAdmission.supports(command: command, manifest: manifest,
                                                           capabilities: entry.capabilities.subtracting(["preferences.read"])))
        let grants = [entry.commandID: entry.capabilities]
        let plan = try MacOSReviewedRaycastViewAdapter.installationPlan(project: project, manifest: manifest, commandGrants: grants)
        XCTAssertEqual(plan.entries, ["src/index.tsx"])
        XCTAssertEqual(plan.viewEntries, ["src/index.tsx"])
        if let stagePath = environment["KEYLANE_COUNTDOWN_OFFLINE_STAGE"] {
            let stage = URL(fileURLWithPath: stagePath, isDirectory: true)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
            for file in plan.files {
                let url = stage.appendingPathComponent(file.path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.body.write(to: url, options: .withoutOverwriting)
            }
        }
        if let bundlePath = environment["KEYLANE_COUNTDOWN_OFFLINE_BUNDLE"] {
            let bundle = try Data(contentsOf: URL(fileURLWithPath: bundlePath))
            let recipe = try MacOSExtensionBuild.Recipe(compilerSHA256: String(repeating: "1", count: 64),
                                                         helperSHA256: String(repeating: "2", count: 64))
            let runtime = String(repeating: "3", count: 64)
            let seal = try RaycastStoreArtifactSeal(publicKey: key.publicKey, recipe: .init(
                identifier: "countdown-offline", runtimeDigest: runtime, qualifiedAPIVersions: qualified, buildRecipe: recipe))
            let request = try MacOSExtensionBuild.Request(recipe: recipe, plan: plan)
            let artifact = try MacOSExtensionBuild.Artifact(request: request, reply: .init(id: request.id,
                recipeDigest: recipe.digest, projectDigest: plan.digest, commands: [.init(path: command.entry, body: bundle)]))
            let projectDigest = try StoreRuntimeBridge.projectDigest(entry: command.entry,
                files: project.files.map { .init(path: $0.path, body: $0.body) })
            let id = UUID()
            let built = StoreRuntimeBridge.BuiltCommand(receipt: .init(provenance: .init(
                installation: .init(id: id.uuidString, generation: 0), entry: command.entry,
                projectDigest: projectDigest, runtimeDigest: runtime), artifactDigest: MacOSExtensionBuild.hash(bundle)),
                artifact: bundle)
            let issued = try seal.issue(source: source, installationID: id, project: project, built: [built],
                capabilities: entry.capabilities, commandCapabilities: grants, buildArtifact: artifact,
                sign: { try self.key.signature(for: $0) })
            let trusted = try seal.verify(bytes: issued.bytes, source: source, installationID: id)
            XCTAssertEqual(trusted.manifest.commands.map(\.id), [entry.commandID])
            XCTAssertEqual(trusted.capabilities(for: entry.commandID), entry.capabilities)
            XCTAssertTrue(MacOSExtensionRunAdmission.supports(commandID: entry.commandID, trusted: trusted))
        }
    }

    func testCHMODViewArgumentsAreOptionalAndScopedToTheReviewedCommand() throws {
        let entry = try XCTUnwrap(MacOSReviewedRaycastCommand.entry(forSlug: "chmod-lookup"))
        let source = try RaycastStoreSource(slug: entry.slug, catalog: .init(revision: entry.revision, slugs: [entry.slug]))
        let json = #"{"name":"chmod-lookup","title":"CHMOD Lookup","author":"taha_harradi","commands":[{"name":"chmod","title":"Look up Chmod Mode","mode":"view","arguments":[{"name":"input","type":"text","required":false}]}]}"#
        func manifest(_ text: String, version: String? = nil) throws -> RaycastExtensionManifest {
            try MacOSReviewedRaycastCommand.manifest(data: Data(text.utf8), files: ["src/chmod.tsx"], source: source, apiVersion: version)
        }
        let declared = try manifest(json, version: entry.apiVersion)
        let command = try XCTUnwrap(declared.commands.first)
        let trusted = RaycastStoreTrustedDescription(extensionID: "fixture", manifest: declared, requiredCapabilities: entry.capabilities)
        XCTAssertTrue(MacOSExtensionRunAdmission.supports(commandID: command.id, trusted: trusted))
        for args in [[:], ["input": "755"], ["input": "rwxrwx---"]] {
            let launch = try MacOSExtensionRunAdmission.launchContext(commandID: command.id, trusted: trusted, snapshot: .init(), arguments: args)
            XCTAssertEqual(launch.arguments, args)
        }
        for args in [["wrong": "755"], ["input": "  "], ["input": String(repeating: "你", count: 86)], ["input": "755", "extra": "1"]] {
            XCTAssertThrowsError(try MacOSExtensionRunAdmission.launchContext(commandID: command.id, trusted: trusted, snapshot: .init(), arguments: args))
        }
        XCTAssertThrowsError(try manifest(json.replacingOccurrences(of: #""required":false"#, with: #""required":true"#), version: entry.apiVersion))
        let other = try manifest(json.replacingOccurrences(of: "taha_harradi", with: "fixture"))
        XCTAssertFalse(try MacOSExtensionRunAdmission.supports(command: XCTUnwrap(other.commands.first), manifest: other, capabilities: entry.capabilities))
    }

    func testCHMODOfflineBuildPlanUsesThePinnedManifestAndSource() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let fixturePath = environment["KEYLANE_CHMOD_FIXTURE_ROOT"],
              let reactPath = environment["KEYLANE_REACT_FIXTURE_ROOT"] else {
            throw XCTSkip("Provide the offline CHMOD and React fixtures")
        }
        let fixture = URL(fileURLWithPath: fixturePath, isDirectory: true)
        let react = URL(fileURLWithPath: reactPath, isDirectory: true)
        let entry = try XCTUnwrap(MacOSReviewedRaycastCommand.entry(forSlug: "chmod-lookup"))
        let source = try RaycastStoreSource(slug: entry.slug, catalog: .init(revision: entry.revision, slugs: [entry.slug]))
        let snapshot = try MacOSReviewedRaycastCommand.snapshot(for: source)
        let files = try Dictionary(uniqueKeysWithValues: snapshot.files.map {
            ($0.path, try Data(contentsOf: fixture.appendingPathComponent($0.path)))
        })
        let package = try RaycastStoreSourcePackage(snapshot: snapshot, files: files)
        let selection = try RaycastStoreBuildDependencies(source: package, supportedRuntimeAPIVersions: MacOSBuildProfile.qualifiedRuntimeSDKVersions, target: .macOSArm64)
        let staging = try MacOSReviewedRaycastViewAdapter.stagingDependencies(for: source, target: .macOSArm64, selection: selection)
        let tarballs = try Dictionary(uniqueKeysWithValues: staging.archives.map { entry in
            let file = MacOSNodeWebURL.dependencies.contains(where: { $0.path == entry.path })
                ? try MacOSNodeWebURLArchiveTests.archiveURL(for: entry) : react.appendingPathComponent(entry.name + ".tgz")
            return (entry.path, try Data(contentsOf: file))
        })
        let project = try RaycastStoreBuildProject(source: package, supportedRuntimeAPIVersions: MacOSBuildProfile.qualifiedRuntimeSDKVersions,
                                                  tarballs: tarballs, target: .macOSArm64)
        let manifest = try MacOSReviewedRaycastCommand.manifest(data: XCTUnwrap(files["package.json"]), files: Set(project.files.map(\.path)),
                                                               source: source, apiVersion: project.runtimeAPIVersion)
        let plan = try MacOSReviewedRaycastViewAdapter.installationPlan(project: project, manifest: manifest,
                                                                        commandGrants: [entry.commandID: entry.capabilities])
        XCTAssertEqual(plan.entries, ["src/chmod.tsx"])
        XCTAssertEqual(plan.viewEntries, ["src/chmod.tsx"])
        if let stagePath = environment["KEYLANE_CHMOD_OFFLINE_STAGE"] {
            let stage = URL(fileURLWithPath: stagePath, isDirectory: true)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
            for file in plan.files {
                let url = stage.appendingPathComponent(file.path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.body.write(to: url, options: .withoutOverwriting)
            }
        }
    }

    func testReviewedToolAIPacketsBoundResultsAndHideHostDetails() throws {
        let args: [String: AIToolValue] = ["duckType": .string("Mallard"), "length": .string("short")]
        XCTAssertEqual(try MacOSReviewedStoreTool.AIInvocation.probe.packet(args), ["mode": .string("probe"), "arguments": .object(args)])
        XCTAssertThrowsError(try MacOSReviewedStoreTool.AIInvocation.probe.validateResult("fake\nrecipient"))
        let completed = MacOSReviewedStoreTool.AIInvocation.complete(prompt: "Tell me about ducks", answer: "Ducks have webbed feet.")
        XCTAssertNoThrow(try completed.validateResult(#"{"fact":"Ducks have webbed feet."}"#))
        for invalid in [#"{"fact":"different"}"#, #"{"fact":"Ducks have webbed feet.","extra":"secret"}"#, "Ducks"] {
            XCTAssertThrowsError(try completed.validateResult(invalid))
        }
    }

    func testDuckFactsOfflineToolOnlyBuildAndAuthorization() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let fixturePath = environment["KEYLANE_DUCK_FIXTURE_ROOT"] else {
            throw XCTSkip("Provide the pinned offline Duck Facts fixture")
        }
        let fixture = URL(fileURLWithPath: fixturePath, isDirectory: true)
        let review = try XCTUnwrap(MacOSReviewedStoreTool.production.first)
        let source = review.source
        let path = "src/tools/generate-fact.ts"
        let snapshot = try XCTUnwrap(MacOSReviewedStoreTool.snapshot(for: source))
        let files = try Dictionary(uniqueKeysWithValues: snapshot.files.map {
            ($0.path, try Data(contentsOf: fixture.appendingPathComponent($0.path)))
        })
        let package = try RaycastStoreSourcePackage(snapshot: snapshot, files: files)
        let versions = MacOSBuildProfile.qualifiedRuntimeSDKVersions
        let project = try RaycastStoreBuildProject(source: package, supportedRuntimeAPIVersions: versions, tarballs: [:], target: .macOSArm64)
        XCTAssertFalse(project.files.contains { $0.path.hasPrefix(MacOSNodeWebURL.root + "/") })
        let runtime = String(repeating: "3", count: 64)
        let build = try MacOSExtensionBuild.Recipe(compilerSHA256: String(repeating: "1", count: 64),
                                                   helperSHA256: String(repeating: "2", count: 64))
        let seal = try RaycastStoreArtifactSeal(publicKey: key.publicKey,
            recipe: .init(identifier: "duck-offline", runtimeDigest: runtime, qualifiedAPIVersions: versions, buildRecipe: build))
        let entries = try seal.toolEntries(project: project)
        XCTAssertEqual(entries, [path])
        let manifest = try MacOSReviewedRaycastCommand.manifest(data: XCTUnwrap(files["package.json"]), files: Set(project.files.map(\.path)),
                                                               source: source, apiVersion: project.runtimeAPIVersion, allowsToolOnly: true)
        XCTAssertTrue(manifest.commands.isEmpty)
        let plan = try MacOSReviewedRaycastViewAdapter.installationPlan(project: project, manifest: manifest,
                                                                        commandGrants: [:], toolEntries: entries)
        XCTAssertEqual(plan.entries, [path])
        XCTAssertNil(plan.viewEntries)
        if let stagePath = environment["KEYLANE_DUCK_OFFLINE_STAGE"] {
            let stage = URL(fileURLWithPath: stagePath, isDirectory: true)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
            for file in plan.files {
                let url = stage.appendingPathComponent(file.path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.body.write(to: url, options: .withoutOverwriting)
            }
        }
        let useBundle = environment["KEYLANE_DUCK_OFFLINE_BUNDLE"]
        let bundle = try useBundle.map { try Data(contentsOf: URL(fileURLWithPath: $0)) } ?? Data("inert test artifact".utf8)
        let request = try MacOSExtensionBuild.Request(recipe: build, plan: plan)
        let artifact = try MacOSExtensionBuild.Artifact(request: request, reply: .init(id: request.id,
            recipeDigest: build.digest, projectDigest: plan.digest, commands: [.init(path: path, body: bundle)]))
        let id = UUID()
        let built = StoreRuntimeBridge.BuiltCommand(receipt: .init(provenance: .init(
            installation: .init(id: id.uuidString, generation: 0), entry: path,
            projectDigest: review.projectDigest, runtimeDigest: runtime), artifactDigest: MacOSExtensionBuild.hash(bundle)),
            artifact: bundle)
        let issued = try seal.issue(source: source, installationID: id, project: project, built: [built], capabilities: [],
                                     commandCapabilities: [:], buildArtifact: artifact, sign: { try self.key.signature(for: $0) })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = try RaycastStoreDiskRegistry(root: root, trust: M1Trust(seal), anchor: M1Anchor())
        let staged = try await registry.prepare(bytes: issued.bytes, expectedDigest: issued.digest, source: source,
                                                grantedCapabilities: [], installationID: id)
        let active = try await registry.activate(staged)
        XCTAssertTrue(active.manifest.commands.isEmpty)
        let tool = try XCTUnwrap(active.tools.first)
        XCTAssertEqual(tool.name, "generate-fact")
        XCTAssertNil(tool.authorization)
        XCTAssertTrue(tool.requiresReviewedAI)
        XCTAssertEqual(Set(tool.definition.parameters.map(\.name)), ["duckType", "aspect", "length", "includeScientific"])
        let (granted, _) = try await registry.setToolAuthorization(installationID: id, generation: active.generation,
                                                                   name: tool.name, granted: true)
        let token = try XCTUnwrap(granted.tools.first?.authorization)
        let (current, checked, signed) = try await registry.toolSnapshot(installationID: id, generation: active.generation,
                                                                         name: tool.name, authorization: token)
        XCTAssertEqual(try seal.openTool(signed, installation: current, tool: checked), bundle)
        _ = try await registry.setToolAuthorization(installationID: id, generation: active.generation, name: tool.name, granted: false)
        do {
            try await registry.validateToolAuthorization(installationID: id, generation: active.generation, name: tool.name, authorization: token)
            XCTFail("Revocation must invalidate a prepared Duck Facts request")
        } catch RaycastStoreDiskRegistry.Failure.capability {}
    }

    func testCatalogAdmissionRequiresExactReviewedCapabilitiesButDoesNotRepresentInstallation() throws {
        func source(_ slug: String, _ revision: String) throws -> RaycastStoreSource {
            try .init(slug: slug, catalog: .init(revision: revision, slugs: [slug]))
        }
        let chmod = try XCTUnwrap(MacOSReviewedRaycastCommand.entry(forSlug: "chmod-lookup"))
        let duck = try XCTUnwrap(MacOSReviewedStoreTool.productionSource(forSlug: "duck-facts"))
        XCTAssertEqual(RaycastStorePresentationState.catalogAdmission(source: try source(chmod.slug, chmod.revision), supportsMacOS: nil),
                       .reviewed(commands: 1, tools: 0))
        XCTAssertEqual(RaycastStorePresentationState.catalogAdmission(source: duck, supportsMacOS: true), .reviewed(commands: 0, tools: 1))
        XCTAssertEqual(RaycastStorePresentationState.catalogAdmission(source: duck, supportsMacOS: false), .unsupportedPlatform)
        XCTAssertEqual(RaycastStorePresentationState.catalogAdmission(source: try source(duck.slug, String(repeating: "f", count: 40)),
                                                                       supportsMacOS: true), .browseOnly)
    }

    #if KEYLANE_LOCAL_STORE_TEST
    func testLocalVerifiedAPICommandsUseOnlyRendererAndRejectForgedIdentity() throws {
        for version in [2, 3] { try checkLocalPackage(lockVersion: version) }
    }

    private func checkLocalPackage(lockVersion: Int) throws {
        let revision = String(repeating: "b", count: 40)
        let slug = "local-sample"
        let source = try RaycastStoreSource(slug: slug, catalog: .init(revision: revision, slugs: [slug]))
        let api = "1.104.24"
        let manifest = Data(#"""
        {"name":"local-sample","title":"Sample","author":"fixture","platforms":["macOS"],
         "dependencies":{"@raycast/api":"1.104.24"},"commands":[
         {"name":"show","title":"Show","mode":"view","capabilities":["clipboard.write"]},
         {"name":"quiet","title":"Quiet","mode":"no-view"},
         {"name":"disabled","title":"Disabled","mode":"no-view","disabledByDefault":true}]}
        """#.utf8)
        let lock = try JSONSerialization.data(withJSONObject: ["lockfileVersion": lockVersion, "packages": [
            "": ["dependencies": ["@raycast/api": api]],
            "node_modules/@raycast/api": ["version": api, "integrity": "sha512-" + Data(repeating: 7, count: 64).base64EncodedString(),
                "resolved": "https://registry.npmjs.org/@raycast/api/-/api-1.104.24.tgz"]]])
        let entry = Data("export default function main() {}".utf8)
        var files = ["package.json": manifest, "package-lock.json": lock, "src/show.tsx": entry,
                     "src/quiet.ts": entry, "src/disabled.ts": entry]
        let tree = files.map { path, bytes -> [String: Any] in
            let blob = Insecure.SHA1.hash(data: Data("blob \(bytes.count)\0".utf8) + bytes)
            return ["path": path, "sha": blob.map { String(format: "%02x", $0) }.joined(),
                    "size": bytes.count, "mode": "100644", "type": "blob"]
        } + [["path": "src", "sha": revision, "mode": "040000", "type": "tree"]]
        let snapshot = try RaycastStoreSnapshot(source: source, treeSHA: revision,
            recursiveTreeJSON: JSONSerialization.data(withJSONObject: ["sha": revision, "truncated": false, "tree": tree]))
        let package = try RaycastStoreSourcePackage(snapshot: snapshot, files: files)
        let selection = try RaycastStoreBuildDependencies(source: package, supportedRuntimeAPIVersions: [api], target: .macOSArm64)
        if lockVersion == 2 {
            XCTAssertThrowsError(try RaycastStoreDependencyPlan(lockJSON: lock))
            XCTAssertThrowsError(try RaycastStoreBuildDependencies(source: package, supportedRuntimeAPIVersions: [api], target: .linuxArm64))
        }
        XCTAssertEqual(MacOSNodeTimers.stagedFiles(for: selection.localEntries).count, 2)
        let modules = RaycastStoreBuildProject.virtualFileModules(for: selection.localEntries, selection: selection)
        XCTAssertEqual(modules.map(\.path), ["node_modules/@keylane/reviewed-assets/index.js",
                                            "node_modules/@keylane/reviewed-assets/promises.js"])
        XCTAssertEqual(modules.map(\.body), MacOSReviewedRaycastAssets.files.map(\.body))
        XCTAssertEqual(selection.localEntries.map(\.capabilities), [[MacOSReviewedViewSession.capability, "desktop.applications.read", "desktop.applications.launch", "navigation.close", "cache.write", "oauth.authorize", "storage.request", "files.assets.read", "runtime.short-timers", "command.launch", "feedback.toast", "clipboard.write", "clipboard.read", "clipboard.paste"], ["navigation.close", "files.support.write", "oauth.authorize", "storage.request", "files.assets.read", "runtime.short-timers", "command.launch", "feedback.toast", "clipboard.write", "clipboard.read", "clipboard.paste"]])
        XCTAssertEqual(selection.localEntries.map(\.mode), [.view, .noView])
        XCTAssertTrue(try MacOSReviewedRaycastViewAdapter.stagingDependencies(for: source, target: .macOSArm64,
                                                                             selection: selection).usesRenderer)
        XCTAssertThrowsError(try RaycastStoreBuildDependencies(source: package, supportedRuntimeAPIVersions: [], target: .macOSArm64))
        files["package.json"] = Data()
        XCTAssertThrowsError(try RaycastStoreSourcePackage(snapshot: snapshot, files: files))
        let known = MacOSReviewedRaycastCommand.entries[0]
        let other = try RaycastStoreSource(slug: known.slug, catalog: .init(revision: revision, slugs: [known.slug]))
        let forged = Data(String(decoding: manifest, as: UTF8.self).replacingOccurrences(of: slug, with: known.slug).utf8)
        XCTAssertThrowsError(try MacOSReviewedRaycastCommand.manifest(data: forged, files: Set(files.keys),
                                                                      source: other, apiVersion: api))
    }
    #endif

    func testLocalCatalogAttemptsNeverGrantRuntimeAPI() throws {
        let catalog = RaycastPublicCatalog.Index(revision: String(repeating: "a", count: 40), slugs: ["synthetic-local"])
        let source = try RaycastStoreSource(slug: "synthetic-local", catalog: catalog)
        typealias State = RaycastStorePresentationState
        let admission = State.catalogAdmission(source: source, supportsMacOS: true, catalog: catalog)
        #if KEYLANE_LOCAL_STORE_TEST
        XCTAssertEqual(admission, .testAttempt)
        XCTAssertTrue(admission.permitsAttempt)
        #else
        XCTAssertEqual(admission, .browseOnly)
        XCTAssertFalse(admission.permitsAttempt)
        #endif
        XCTAssertFalse(State.catalogAdmission(source: source, supportsMacOS: false, catalog: catalog).permitsAttempt)
        XCTAssertFalse(State.catalogAdmission(source: source, supportsMacOS: true,
                                              catalog: .init(revision: catalog.revision, slugs: [])).permitsAttempt)
        let newer = RaycastPublicCatalog.Index(revision: String(repeating: "b", count: 40), slugs: catalog.slugs)
        XCTAssertFalse(State.catalogAdmission(source: source, supportsMacOS: true, catalog: newer).permitsAttempt)
        let examples = MacOSReviewedDeveloperExamples.source
        XCTAssertFalse(State.catalogAdmission(source: examples, supportsMacOS: true,
                                              catalog: .init(revision: examples.revision, slugs: [examples.slug])).permitsAttempt)
        XCTAssertThrowsError(try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: "1.0.0"))
    }

    func testPreviouslySealedSingleCommandRemainsTheOnlyCommandOnReopen() throws {
        let entry = try XCTUnwrap(MacOSReviewedRaycastCommand.entry(forSlug: "lorem-ipsum"))
        let source = try RaycastStoreSource(slug: entry.slug, catalog: .init(revision: entry.revision, slugs: [entry.slug]))
        let data = try XCTUnwrap(MacOSReviewedRaycastCommand.cachedManifest(for: source))
        let files: Set<String> = ["src/markdown.tsx", "assets/icon.png"]
        let reopened = try MacOSReviewedRaycastCommand.manifest(
            data: data, files: files, source: source, apiVersion: entry.apiVersion, sealedEntries: ["src/markdown.tsx"]
        )
        XCTAssertEqual(reopened.commands.map(\.id), [entry.commandID])
    }

    func testUpgradeReadsOnlySignedArtifactsFromKnownToolchains() async throws {
        let id = UUID()
        let (source, old, artifact) = try await fixture("7", id: id, versioned: true)
        let runtime = try old.legacyRuntimeHint(artifact.bytes)
        let previous = try MacOSExtensionBuild.Recipe(compilerSHA256: String(repeating: "1", count: 64),
                                                     helperSHA256: String(repeating: "2", count: 64))
        let next = try MacOSExtensionBuild.Recipe(compilerSHA256: previous.compilerSHA256,
                                                 helperSHA256: String(repeating: "4", count: 64))
        let known = try MacOSBuildProfile.ToolchainHistory(build: previous, runtime: runtime, older: []).recipe(versions: [])
        let current = try MacOSBuildProfile.ToolchainHistory(build: next, runtime: String(repeating: "5", count: 64), older: []).recipe(versions: [])
        let strict = try RaycastStoreArtifactSeal(publicKey: key.publicKey, recipe: current)
        XCTAssertThrowsError(try strict.verify(bytes: artifact.bytes, source: source, installationID: id))
        let upgraded = try RaycastStoreArtifactSeal(publicKey: key.publicKey, recipe: current,
            toolReviews: [], priorToolchains: [known.toolchainID])
        _ = try upgraded.verify(bytes: artifact.bytes, source: source, installationID: id)
        XCTAssertThrowsError(try upgraded.verify(bytes: artifact.bytes, source: source, installationID: UUID()))
        let unrelated = try RaycastStoreArtifactSeal(publicKey: P256.Signing.PrivateKey().publicKey, recipe: known)
        XCTAssertThrowsError(try unrelated.legacyRuntimeHint(artifact.bytes))

        let storage = ProtectedReceiptFixtureStore(), profileID = UUID()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try RaycastStoreProtectedReceiptState(storage: storage, registryID: profileID,
            publicKey: key.publicKey, recipe: known)
        try before.initializeNewRegistry(observedRegistryDigest: nil)
        let registry = try RaycastStoreDiskRegistry(root: root, trust: M1Trust(old), anchor: before)
        let handle = try await registry.prepare(bytes: artifact.bytes, expectedDigest: artifact.digest,
            source: source, grantedCapabilities: [], installationID: id)
        let original = try await registry.activate(handle)
        let file = root.appendingPathComponent("registry.json")
        let data = try Data(contentsOf: file)
        let hint = try XCTUnwrap(RaycastStoreDiskRegistry.legacyArtifact(root: root))
        XCTAssertEqual(try old.legacyRuntimeHint(hint), runtime)
        let after = try RaycastStoreProtectedReceiptState(storage: storage, registryID: profileID,
            publicKey: key.publicKey, recipe: current, owner: nil, previousToolchain: known)
        let reopened = try RaycastStoreDiskRegistry(root: root, trust: M1Trust(upgraded), anchor: after)
        let migrated = try await reopened.migrateSDKQualifications()
        XCTAssertTrue(migrated)
        let again = try await reopened.migrateSDKQualifications()
        XCTAssertFalse(again)
        try await reopened.verifyExistingProtectedRegistry()
        let installations = try await reopened.installations()
        let restored = try XCTUnwrap(installations.first)
        XCTAssertEqual(restored.id, original.id)
        XCTAssertEqual(restored.generation, original.generation)
        XCTAssertEqual(try Data(contentsOf: file), data)
        let command = try XCTUnwrap(restored.manifest.commands.first)
        let opened = try upgraded.open(.init(source: source, digest: artifact.digest, bytes: artifact.bytes),
                                       installation: restored, commandID: command.id)
        XCTAssertEqual(opened.resources.map(\.path), ["LICENSE", "assets/icon.txt"])
    }

    func fixture(_ digit: String, id: UUID, versioned: Bool = false) async throws -> (RaycastStoreSource, RaycastStoreArtifactSeal, RaycastStoreInstallCoordinator.BuiltArtifact) {
        let source = try RaycastStoreSource(slug:"m1",catalog:.init(revision:String(repeating:digit,count:40),slugs:["m1"]))
        let files: [String:Data] = ["package.json":Data(#"{"name":"m1","title":"M1","author":"fixture","platforms":["macOS"],"commands":[{"name":"main","title":"Main","mode":"no-view"}]}"#.utf8),
                                 "src/main.ts":Data("globalThis.value=42;".utf8),"assets/icon.txt":Data(digit.utf8),"LICENSE":Data("First party fixture".utf8)]
        let tree = files.map { path,data -> [String:Any] in
            ["path":path,"sha":Insecure.SHA1.hash(data:Data("blob \(data.count)\0".utf8)+data).map { String(format:"%02x",$0) }.joined(),"size":data.count,"mode":"100644","type":"blob"]
        } + [["path":"src","sha":source.revision,"mode":"040000","type":"tree"],["path":"assets","sha":source.revision,"mode":"040000","type":"tree"]]
        let snapshot = try RaycastStoreSnapshot(source:source,treeSHA:source.revision,recursiveTreeJSON:JSONSerialization.data(withJSONObject:["sha":source.revision,"truncated":false,"tree":tree]))
        let project = try RaycastStoreBuildProject(source:.init(snapshot:snapshot,files:files),supportedRuntimeAPIVersions:[],tarballs:[:],target:.macOSArm64)
        let recipe = try MacOSExtensionBuild.Recipe(compilerSHA256:String(repeating:"1",count:64),helperSHA256:String(repeating:"2",count:64))
        let runtime = String(repeating:"3",count:64)
        let seal = try RaycastStoreArtifactSeal(publicKey:key.publicKey,recipe:.init(identifier:versioned ? "macos-build-v1-" + (try recipe.digest) : "m1-v2",runtimeDigest:runtime,qualifiedAPIVersions:[],buildRecipe:recipe))
        let plan = try MacOSExtensionBuild.Plan(files:project.files.map { .init(path:$0.path,body:$0.body) },entries:["src/main.ts"])
        let request = try MacOSExtensionBuild.Request(recipe:recipe,plan:plan)
        let commands = [MacOSExtensionBuild.File(path:"src/main.ts",body:Data("(()=>{globalThis.value=42})();".utf8))]
        let artifact = try MacOSExtensionBuild.Artifact(request:request,reply:.init(id:request.id,recipeDigest:recipe.digest,projectDigest:plan.digest,commands:commands))
        let digest = try StoreRuntimeBridge.projectDigest(entry:"src/main.ts",files:project.files.map { .init(path:$0.path,body:$0.body) })
        let built = commands.map { file in StoreRuntimeBridge.BuiltCommand(receipt:.init(provenance:.init(installation:.init(id:id.uuidString,generation:0),entry:file.path,projectDigest:digest,runtimeDigest:runtime),artifactDigest:MacOSExtensionBuild.hash(file.body)),artifact:file.body) }
        let sealed = try seal.issue(source:source,installationID:id,project:project,built:built,capabilities:[],buildArtifact:artifact,sign: { try self.key.signature(for:$0) })
        return (source,seal,sealed)
    }
    func testBufferedEffectsRejectRevocationAfterTicketConsumption() throws {
        let id = UUID()
        let installation = StoreRuntimeBridge.Installation(id: id.uuidString, generation: 1)
        let receipt = StoreRuntimeBridge.Receipt(
            provenance: .init(installation: installation, entry: "src/main.js", projectDigest: "", runtimeDigest: ""),
            artifactDigest: "")
        let lease = OSAllocatedUnfairLock(initialState: true)
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: id, installation: installation, receipt: receipt,
            commandID: "fixture", capabilities: [MacOSNoViewCapabilities.clipboard], launchContext: .init(),
            macOSLease: lease, liveLease: { lease.withLock { $0 } })
        XCTAssertTrue(ticket.consumeForStart())
        var writes = 0
        XCTAssertThrowsError(try ticket.commitMacOSEffects([MacOSNoViewCapabilities.toast]) { writes += 1 })
        try ticket.commitMacOSEffects([MacOSNoViewCapabilities.clipboard]) { writes += 1 }
        lease.withLock { $0 = false }
        XCTAssertThrowsError(try ticket.commitMacOSEffects([MacOSNoViewCapabilities.clipboard]) { writes += 1 })
        XCTAssertEqual(writes, 1)
    }

    func testBufferedToastLifecyclePublishesOnlyTheFinalActiveToast() throws {
        let id = UUID()
        let installation = StoreRuntimeBridge.Installation(id: id.uuidString, generation: 1)
        let receipt = StoreRuntimeBridge.Receipt(
            provenance: .init(installation: installation, entry: "src/main.js", projectDigest: "", runtimeDigest: ""),
            artifactDigest: "")
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: id, installation: installation, receipt: receipt,
            commandID: "fixture", capabilities: [MacOSNoViewCapabilities.toast], launchContext: .init(),
            macOSLease: .init(initialState: true), liveLease: { true })
        let show = #"{"operation":"show","id":1,"title":"Working","style":"ANIMATED"}"#
        let update = #"{"operation":"update","id":1,"title":"Ready","style":"SUCCESS"}"#
        let hide = #"{"operation":"hide","id":1}"#

        func validate(_ events: [String]) throws -> [MacOSNoViewCapabilities.Presentation] {
            let response = MacOSNoViewCapabilities.Response(effects: events.map { .init(kind: .toast, value: $0) }, cache: nil)
            return try MacOSNoViewCapabilities.validate(response, ticket: ticket).0
        }

        let presentations = try validate([show, update])
        XCTAssertEqual(presentations.count, 1)
        guard case .toast(let final) = presentations.first else { return XCTFail("Expected a toast") }
        XCTAssertEqual(final.title, "Ready")
        XCTAssertTrue(try validate([show, update, hide]).isEmpty)
        XCTAssertThrowsError(try validate([show, hide, update]))
        XCTAssertThrowsError(try validate([show, hide, show]))
        XCTAssertThrowsError(try validate([show, #"{"operation":"hide","id":2}"#]))
    }

    func testStoreOwnershipRejectsOverlappingRuntimeAndUnpinnedLock() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("owner.lock")
        let fd = Darwin.open(path.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(fd, 0)
        guard fd >= 0 else { return }
        close(fd)
        var info = stat()
        XCTAssertEqual(lstat(path.path, &info), 0)
        func acquire(exclusive: Bool, inode: UInt64? = nil) throws -> MacOSStoreOwnership {
            try .init(path: path, device: Int64(info.st_dev), inode: inode ?? info.st_ino, exclusive: exclusive)
        }
        XCTAssertThrowsError(try acquire(exclusive: true, inode: info.st_ino ^ 1))
        do {
            let first = try acquire(exclusive: false)
            let second = try acquire(exclusive: false)
            try withExtendedLifetime((first, second)) {
                XCTAssertThrowsError(try acquire(exclusive: true)) {
                    XCTAssertEqual($0 as? RaycastStoreDiskRegistry.Failure, .busy)
                }
            }
        }
        let runtime = try acquire(exclusive: true)
        try withExtendedLifetime(runtime) {
            XCTAssertThrowsError(try acquire(exclusive: false)) {
                XCTAssertEqual($0 as? RaycastStoreDiskRegistry.Failure, .busy)
            }
        }
    }

    func testNoViewAdmissionRetiresTicketBeforeDisableAndWaitsForDriverExit() async throws {
        struct Driver: MacOSExtensionNoViewDriver {
            let received: AsyncStream<StoreGuestRunTicket>.Continuation
            let stopped: AsyncStream<Void>
            func run(bytes: Data, ticket: StoreGuestRunTicket) async throws {
                guard !bytes.isEmpty, ticket.consumeForStart() else { throw MacOSExtensionRunAdmission.Failure.retired }
                received.yield(ticket)
                // Detached waiter models a process that takes time to stop even
                // after its parent task receives cancellation.
                await Task.detached { for await _ in stopped { break } }.value
            }
        }
        let receipts = AsyncStream<StoreGuestRunTicket>.makeStream()
        let stop = AsyncStream<Void>.makeStream()
        defer { stop.continuation.finish(); receipts.continuation.finish() }
        let id = UUID(), (source, seal, built) = try await fixture("a", id: id)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let admission = MacOSExtensionRunAdmission()
        let registry = try RaycastStoreDiskRegistry(root: root, trust: M1Trust(seal, admission: admission), anchor: M1Anchor())
        let staged = try await registry.prepare(bytes: built.bytes, expectedDigest: built.digest, source: source,
                                                grantedCapabilities: [], installationID: id)
        let installed = try await registry.activate(staged)
        let command = installed.manifest.commands[0].id
        let artifact = try await registry.validate(installationID: id, generation: 1, commandID: command, capabilities: [])
        let context = RaycastStoreInstallCoordinator.RunContext(installation: installed, commandID: command, artifact: artifact, registry: registry)
        let driver = Driver(received: receipts.continuation, stopped: stop.stream)
        let running = Task {
            defer { receipts.continuation.finish() }
            try await admission.start(context, profileID: UUID(), seal: seal, driver: driver)
        }
        var iterator = receipts.stream.makeAsyncIterator()
        let first = await iterator.next()
        let ticket = try XCTUnwrap(first)
        XCTAssertFalse(ticket.consumeForStart())
        do {
            try await admission.start(context, profileID: UUID(), seal: seal, driver: driver)
            XCTFail("admitted a second process")
        } catch { XCTAssertEqual(error as? MacOSExtensionRunAdmission.Failure, .busy) }
        let disabling = Task { try await registry.setEnabled(installationID: id, expectedGeneration: 1, enabled: false) }
        let deadline = ContinuousClock.now + .seconds(2)
        while ticket.isCurrent(), ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertFalse(ticket.isCurrent())
        do {
            _ = try await registry.installations()
            XCTFail("disable should still hold the registry lock until exit")
        } catch { XCTAssertEqual(error as? RaycastStoreDiskRegistry.Failure, .busy) }
        stop.continuation.finish()
        let disabled = try await disabling.value
        XCTAssertFalse(disabled.enabled)
        do { try await running.value; XCTFail("revoked invocation reported success") } catch is CancellationError {}
        _ = try await registry.setEnabled(installationID: id, expectedGeneration: 2, enabled: true)
        do {
            try await admission.start(context, profileID: UUID(), seal: seal, driver: driver)
            XCTFail("old generation admitted after re-enable")
        } catch { XCTAssertEqual(error as? RaycastStoreDiskRegistry.Failure, .stale) }
        XCTAssertFalse(ticket.isCurrent())
    }

    func testV2ResourcesBoundAndLegacyEnvelopeCannotDowngrade() async throws {
        let id = UUID(), (source,seal,artifact) = try await fixture("a",id:id)
        _ = try seal.verify(bytes:artifact.bytes,source:source,installationID:id)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let registry = try RaycastStoreDiskRegistry(root:root,trust:M1Trust(seal),anchor:M1Anchor())
        let handle = try await registry.prepare(bytes:artifact.bytes,expectedDigest:artifact.digest,source:source,grantedCapabilities:[],installationID:id)
        let installed = try await registry.activate(handle)
        let opened = try seal.open(.init(source:source,digest:artifact.digest,bytes:artifact.bytes),installation:installed,commandID:installed.manifest.commands[0].id)
        XCTAssertEqual(opened.resources.map(\.path),["LICENSE","assets/icon.txt"])
        for change in ["body","path","inventory","schema"] {
            var envelope = try JSONSerialization.jsonObject(with:artifact.bytes) as! [String:Any]
            var payload = try JSONSerialization.jsonObject(with:Data(base64Encoded:envelope["payload"] as! String)!) as! [String:Any]
            if change == "schema" { envelope["schema"] = 1 }
            else {
                var build = payload["build"] as! [String:Any]
                if change == "inventory" {
                    var inventory = build["inventory"] as! [String:Any]; inventory["recipeDigest"] = String(repeating:"0",count:64); build["inventory"] = inventory
                } else {
                    var resources = build["resources"] as! [[String:Any]]
                    resources[0][change == "path" ? "path" : "body"] = change == "path" ? "../escape" : Data("changed".utf8).base64EncodedString()
                    build["resources"] = resources
                }
                payload["build"] = build
                let body = try JSONSerialization.data(withJSONObject:payload,options:[.sortedKeys])
                envelope["payload"] = body.base64EncodedString()
                envelope["signature"] = try key.signature(for:body).rawRepresentation.base64EncodedString()
            }
            // Even with a valid test signer, the independent schema/resource
            // policy must reject malformed content. Production keys stay native.
            XCTAssertThrowsError(try seal.verify(bytes:JSONSerialization.data(withJSONObject:envelope),source:source,installationID:id))
        }
    }
    func testCandidateSurvivesRestartAndStaleUpdateCannotOverrideDisable() async throws {
        let id = UUID(), (a,seal,one) = try await fixture("a",id:id), (b,_,two) = try await fixture("b",id:id)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let anchor = M1Anchor(), trust = M1Trust(seal)
        let registry = try RaycastStoreDiskRegistry(root:root,trust:trust,anchor:anchor)
        let h = try await registry.prepare(bytes:one.bytes,expectedDigest:one.digest,source:a,grantedCapabilities:[],installationID:id)
        _ = try await registry.activate(h)
        let candidate = try await registry.prepare(bytes:two.bytes,expectedDigest:two.digest,source:b,grantedCapabilities:[],installationID:id)
        let reopened = try RaycastStoreDiskRegistry(root:root,trust:trust,anchor:anchor)
        let restored = try await reopened.stagedArtifact(for:b)
        XCTAssertEqual(restored?.contentDigest,candidate.contentDigest)
        let during = try await reopened.installations(); XCTAssertEqual(during[0].source,a)
        _ = try await registry.setEnabled(installationID:id,expectedGeneration:1,enabled:false)
        do { _ = try await reopened.activate(candidate); XCTFail("stale update undid disable") } catch { XCTAssertEqual(error as? RaycastStoreDiskRegistry.Failure,.stale) }
        let invalidated = try await reopened.stagedArtifact(for:b)
        XCTAssertNil(invalidated)
        let fresh = try await registry.prepare(bytes:two.bytes,expectedDigest:two.digest,source:b,grantedCapabilities:[],installationID:id)
        let result = try await registry.activate(fresh)
        XCTAssertEqual(result.generation,3); XCTAssertFalse(result.enabled); XCTAssertEqual(result.id,id)
    }
    func testLifecycleChangeAllowsAnotherRevisionWithoutUninstallOrDiscard() async throws {
        let id = UUID(), (a,seal,one) = try await fixture("a",id:id), (b,_,two) = try await fixture("b",id:id), (c,_,three) = try await fixture("c",id:id)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let anchor = M1Anchor(), trust = M1Trust(seal)
        let registry = try RaycastStoreDiskRegistry(root:root,trust:trust,anchor:anchor)
        let initial = try await registry.prepare(bytes:one.bytes,expectedDigest:one.digest,source:a,grantedCapabilities:[],installationID:id)
        _ = try await registry.activate(initial)
        _ = try await registry.prepare(bytes:two.bytes,expectedDigest:two.digest,source:b,grantedCapabilities:[],installationID:id)
        _ = try await registry.setEnabled(installationID:id,expectedGeneration:1,enabled:false)
        let reopened = try RaycastStoreDiskRegistry(root:root,trust:trust,anchor:anchor)
        let stale = try await reopened.stagedArtifact(for:b); XCTAssertNil(stale)
        let replacement = try await reopened.prepare(bytes:three.bytes,expectedDigest:three.digest,source:c,grantedCapabilities:[],installationID:id)
        _ = try await reopened.setEnabled(installationID:id,expectedGeneration:2,enabled:true)
        let invalidated = try await reopened.stagedArtifact(for:c); XCTAssertNil(invalidated)
        let fresh = try await reopened.prepare(bytes:two.bytes,expectedDigest:two.digest,source:b,grantedCapabilities:[],installationID:id)
        do { _ = try await reopened.activate(replacement); XCTFail("outdated confirmation applied") } catch {}
        let result = try await reopened.activate(fresh)
        XCTAssertEqual(result.generation,4); XCTAssertTrue(result.enabled); XCTAssertEqual(result.source,b)
    }
    func testFailedRevocationLeavesDurableQuarantineAndExactRetryFinishes() async throws {
        let id = UUID(), (a,seal,one) = try await fixture("a",id:id), (b,_,two) = try await fixture("b",id:id)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let anchor = M1Anchor(), trust = M1Trust(seal)
        let registry = try RaycastStoreDiskRegistry(root:root,trust:trust,anchor:anchor)
        let initial = try await registry.prepare(bytes:one.bytes,expectedDigest:one.digest,source:a,grantedCapabilities:[],installationID:id)
        _ = try await registry.activate(initial)
        let candidate = try await registry.prepare(bytes:two.bytes,expectedDigest:two.digest,source:b,grantedCapabilities:[],installationID:id)
        trust.stopFails = true
        do { _ = try await registry.activate(candidate); XCTFail() } catch {}
        let pending = try await registry.installations(); XCTAssertFalse(pending[0].enabled); XCTAssertEqual(pending[0].generation,2)
        let reopened = try RaycastStoreDiskRegistry(root:root,trust:trust,anchor:anchor)
        trust.stopFails = false
        let result = try await reopened.activate(candidate); XCTAssertEqual(result.generation,2); XCTAssertEqual(result.source,b)
    }
    func testInterruptedProtectedCommitCompletesOnlyFromIndependentHead() async throws {
        let id = UUID(), (source,seal,artifact) = try await fixture("a",id:id)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let anchor = M1Anchor();anchor.failAfterAdvance = true
        let registry = try RaycastStoreDiskRegistry(root:root,trust:M1Trust(seal),anchor:anchor)
        do { _ = try await registry.prepare(bytes:artifact.bytes,expectedDigest:artifact.digest,source:source,grantedCapabilities:[],installationID:id); XCTFail() } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath:root.appendingPathComponent("registry.pending").path))
        anchor.missing = true
        do { _ = try await registry.recoverPendingPublication(); XCTFail("missing authority adopted disk") } catch {}
        anchor.missing = false
        let recovered = try await registry.recoverPendingPublication(); XCTAssertEqual(recovered,.completed)
        let staged = try await registry.stagedArtifact(for:source); XCTAssertEqual(staged?.id,id)
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("registry.pending").path))
    }
    func testMissingPreviewRecoveryOnlyWhenOpeningLegacyStorage() {
        let preview = "legacy-login-keychain-preview-v1"
        let recover = MacOSBuildProfile.canReplaceMissingPreview
        typealias Failure = MacOSBuildProfile.Failure
        XCTAssertTrue(recover(Failure.missing, preview, false))
        XCTAssertFalse(recover(Failure.missing, preview, true))
        XCTAssertFalse(recover(Failure.missing, "data-protection-keychain-v2", false))
        XCTAssertFalse(recover(Failure.missing, nil, false))
        for failure: Failure in [.store(-25308), .identity, .signature, .pending, .unsafeRoot] {
            XCTAssertFalse(recover(failure, preview, false))
        }
    }

    func testNoImplicitSetupApproval() { XCTAssertThrowsError(try MacOSBuildProfile.Approval(userConfirmed:false)) }
    func testProtectedStorageRequiresExactSignedApplicationIdentity() throws {
        let team = "TESTTEAM01", identifier = "org.keylane.synthetic"
        let group = team + "." + identifier
        let rights: [String:Any] = ["com.apple.application-identifier":group,
                                   "com.apple.developer.team-identifier":team,"keychain-access-groups":[group]]
        XCTAssertEqual(try MacOSBuildProfile.protectedAccessGroup(entitlements:rights,identifier:identifier,team:team),group)
        var implicit = rights; implicit.removeValue(forKey:"keychain-access-groups")
        XCTAssertEqual(try MacOSBuildProfile.protectedAccessGroup(entitlements:implicit,identifier:identifier,team:team),group)
        XCTAssertThrowsError(try MacOSBuildProfile.protectedAccessGroup(entitlements:[:],identifier:identifier,team:team))
        for (key,value) in [("com.apple.application-identifier","TESTTEAM01.org.keylane.foreign" as Any),
                            ("com.apple.developer.team-identifier","OTHERTEAM1" as Any),
                            ("keychain-access-groups",[group,"TESTTEAM01.shared"] as Any),
                            ("keychain-access-groups",["TESTTEAM01.foreign"] as Any),
                            ("keychain-access-groups",group as Any)] {
            var changed = rights; changed[key] = value
            XCTAssertThrowsError(try MacOSBuildProfile.protectedAccessGroup(entitlements:changed,identifier:identifier,team:team))
        }
        XCTAssertThrowsError(try MacOSBuildProfile.protectedAccessGroup(entitlements:rights,identifier:identifier,team:"*"))
    }
    func testUninstallRemovesStagedReplacementWithoutCorruptingRegistry() async throws {
        let id = UUID(), (a,seal,one) = try await fixture("a",id:id), (b,_,two) = try await fixture("b",id:id)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let registry = try RaycastStoreDiskRegistry(root:root,trust:M1Trust(seal),anchor:M1Anchor())
        let first = try await registry.prepare(bytes:one.bytes,expectedDigest:one.digest,source:a,grantedCapabilities:[],installationID:id)
        _ = try await registry.activate(first)
        _ = try await registry.prepare(bytes:two.bytes,expectedDigest:two.digest,source:b,grantedCapabilities:[],installationID:id)
        try await registry.uninstall(installationID:id,expectedGeneration:1)
        let list = try await registry.installations(); XCTAssertTrue(list.isEmpty)
        let staged = try await registry.stagedArtifact(for:b); XCTAssertNil(staged)
    }
}

extension MacOSStoreBuildTests {
    func testBatch18StoreAdmitsOnlyPinnedDiceAndDateCommands() throws {
        for (slug, names) in [(MacOSReviewedBatch18.dice, Set(["toss-coin", "throw-dice", "throw-custom-dice"])),
                              (MacOSReviewedBatch18.dates, Set(["generate"]))] {
            let revision = MacOSReviewedBatch18.revision
            let source = try RaycastStoreSource(slug: slug, catalog: .init(revision: revision, slugs: [slug]))
            let snapshot = try MacOSReviewedRaycastCommand.snapshot(for: source)
            let entries = try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: "1.104.25")
            XCTAssertEqual(Set(entries.compactMap { $0.commandID.split(separator: "/").last.map(String.init) }), names)
            XCTAssertTrue(names.allSatisfy { name in snapshot.files.contains { $0.path == "src/\(name).tsx" } })
            XCTAssertEqual(RaycastStorePresentationState.catalogAdmission(source: source, supportsMacOS: true),
                           .reviewed(commands: names.count, tools: 0))
            XCTAssertThrowsError(try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: "1.104.24"))
            let other = try RaycastStoreSource(slug: slug, catalog: .init(revision: String(repeating: "f", count: 40), slugs: [slug]))
            XCTAssertEqual(RaycastStorePresentationState.catalogAdmission(source: other, supportsMacOS: true), .browseOnly)
            XCTAssertThrowsError(try MacOSReviewedRaycastCommand.snapshot(for: other))
        }
    }
}
