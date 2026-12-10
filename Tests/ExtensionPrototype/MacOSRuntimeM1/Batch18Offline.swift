import CryptoKit
import Foundation
@testable import KeylaneCore

/// Binds actual compiler output to temporary P-256 receipts, then opens it
/// through the production registry. Does not access a system signing identity.
@main enum Batch18Offline {
    struct Trust: RaycastStoreArtifactTrust {
        let seal: RaycastStoreArtifactSeal
        func verify(bytes: Data, source: RaycastStoreSource, installationID: UUID) throws -> RaycastStoreTrustedDescription {
            try seal.verify(bytes: bytes, source: source, installationID: installationID)
        }
        func revoke(installationID: UUID, before generation: UInt64) async throws {}
    }

    final class Anchor: RaycastStoreRegistryAnchor, @unchecked Sendable {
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

    final class ProtectedAnchorFixture: RaycastStoreProtectedReceiptStorage, @unchecked Sendable {
        private let lock = NSLock()
        private var value: Data?

        func read() throws -> Data? { lock.withLock { value } }

        func compareAndSwap(expected: Data?, replacement: Data) throws -> Bool {
            lock.withLock {
                guard value == expected else { return false }
                value = replacement
                return true
            }
        }
    }

    static func main() async throws {
        let args = CommandLine.arguments
        let slug = args[1]
        let root = URL(fileURLWithPath: args[2], isDirectory: true)
        let tools = URL(fileURLWithPath: args[3], isDirectory: true)
        let output = URL(fileURLWithPath: args[4], isDirectory: true)
        let read: (URL) throws -> Data = { try Data(contentsOf: $0) }
        let developer = slug == MacOSReviewedDeveloperExamples.slug
        let revision = developer ? MacOSReviewedDeveloperExamples.revision :
            (slug == MacOSReviewedJSONFormat.slug ? MacOSReviewedJSONFormat.revision : MacOSReviewedBatch18.revision)
        let source = try RaycastStoreSource(slug: slug, catalog: .init(revision: revision, slugs: [slug]))
        let package: RaycastStoreSourcePackage
        if developer {
            var reviewedFiles = try Dictionary(uniqueKeysWithValues: MacOSReviewedDeveloperExamples.assets.map {
                ($0.path, try read(root.appendingPathComponent(slug).appendingPathComponent($0.path)))
            })
            package = try MacOSReviewedDeveloperExamples.package(reviewedFiles)
            reviewedFiles["src/markdown.tsx"]?.append(0)
            do {
                _ = try MacOSReviewedDeveloperExamples.package(reviewedFiles)
                fatalError("Modified developer fixture was accepted")
            } catch RaycastStoreSourcePackage.Failure.integrityFailure("src/markdown.tsx") {}
        } else {
            let snapshot = try MacOSReviewedRaycastCommand.snapshot(for: source)
            let files = try Dictionary(uniqueKeysWithValues: snapshot.files.map {
                ($0.path, try read(root.appendingPathComponent(slug).appendingPathComponent($0.path)))
            })
            package = try RaycastStoreSourcePackage(snapshot: snapshot, files: files)
        }
        let files = package.files
        let versions = MacOSBuildProfile.qualifiedRuntimeSDKVersions
        let selection = try RaycastStoreBuildDependencies(source: package, supportedRuntimeAPIVersions: versions, target: .macOSArm64)
        let staging = try MacOSReviewedRaycastViewAdapter.stagingDependencies(for: source, target: .macOSArm64, selection: selection)
        let archives = try Dictionary(uniqueKeysWithValues: staging.archives.map {
            ($0.path, try read(root.appendingPathComponent("archives/\($0.name).tgz")))
        })
        let project = try RaycastStoreBuildProject(source: package, supportedRuntimeAPIVersions: versions, tarballs: archives, target: .macOSArm64)
        let manifestData = files["package.json"]!
        let manifest = try MacOSReviewedRaycastCommand.manifest(data: manifestData, files: Set(project.files.map(\.path)),
            source: source, apiVersion: project.runtimeAPIVersion)
        let grants = Dictionary(uniqueKeysWithValues: MacOSReviewedRaycastCommand.commands(for: source).map { ($0.commandID, $0.capabilities) })
        let expected: Set<String>
        switch slug {
        case MacOSReviewedDeveloperExamples.slug:
            expected = ["markdown", "state", "navigation", "form", "javascript"]
            precondition(Set(staging.archives.map(\.name)) == ["react", "react-reconciler", "scheduler"])
            precondition(Set(grants.values.flatMap { $0 }) == ["view.render", "feedback.toast"])
        case MacOSReviewedBatch18.dice: expected = ["toss-coin", "throw-dice", "throw-custom-dice"]
        case MacOSReviewedBatch19.base64:
            expected = ["encode", "decode"]
            precondition(staging.archives.map(\.name) == ["js-base64"])
            let unprojected = try RaycastStoreBuildDependencies(plan: .init(lockJSON: files["package-lock.json"]!),
                dependencies: package.metadata.dependencies ?? [:], supportedRuntimeAPIVersions: versions, target: .macOSArm64)
            precondition(unprojected.packages.contains { $0.name == "@raycast/utils" })
        case MacOSReviewedBatch19.slugify: expected = ["slugify"]
        case MacOSReviewedChangeCase.slug:
            expected = Set(MacOSReviewedChangeCase.entries.compactMap { $0.commandID.split(separator: "/").last.map(String.init) })
            precondition(expected.count == 21 && !expected.contains("change-case"))
            precondition(manifest.commands.allSatisfy(\.disabledByDefault))
            precondition(Set(staging.archives.map(\.name)) == ["change-case", "swap-case", "title-case"])
        case MacOSReviewedMarkdownPlainText.slug:
            expected = ["index"]
            precondition(Set(staging.archives.map(\.name)) ==
                ["argparse", "entities", "linkify-it", "markdown-it", "markdown-it-plain-text", "mdurl", "punycode.js", "uc.micro"])
            let unrelated = try RaycastStoreSource(slug: "base64", catalog: .init(revision: revision, slugs: ["base64"]))
            let otherRevision = try RaycastStoreSource(slug: slug, catalog: .init(revision: String(repeating: "0", count: 40), slugs: [slug]))
            for node in staging.archives where ["markdown-it", "linkify-it", "mdurl", "uc.micro"].contains(node.name) {
                for other in [unrelated, otherRevision] {
                    do {
                        _ = try RaycastStoreDependencyArchive(tarball: archives[node.path]!, node: node, target: .macOSArm64, reviewedSource: other)
                        fatalError("Unreviewed wildcard accepted")
                    } catch RaycastStoreDependencyArchive.Failure.runtimeEntry {}
                }
            }
        case MacOSReviewedJSONFormat.slug:
            expected = ["formatToJsonValue", "formatClipboard", "formatSelection", "formatJsonLines", "index", "formatSelectionAndShow"]
            precondition(selection.runtimeAPIVersion == "1.81.2" && selection.packages.map(\.name) == ["js-beautify"])
            precondition(Set(staging.archives.map(\.name)) == ["react", "react-reconciler", "scheduler", "js-beautify"])
            precondition(manifest.preferences.isEmpty)
            let view = manifest.commands.first { $0.name == "formatToJsonValue" }!
            let lines = manifest.commands.first { $0.name == "formatJsonLines" }!
            precondition(Set(lines.preferences.map(\.name)) == ["autopaste"])
            let formatter = manifest.commands.first { $0.name == "index" }!
            precondition(Set(formatter.preferences.map(\.name)) == ["indent", "autopaste"])
            precondition(grants[formatter.id] == ["view.render", "clipboard.write", "clipboard.paste", "preferences.read"])
            let selectionPreview = manifest.commands.first { $0.name == "formatSelectionAndShow" }!
            precondition(Set(selectionPreview.preferences.map(\.name)) == ["indent"])
            precondition(grants[selectionPreview.id] == ["view.render", "clipboard.write", "desktop.selection.read", "preferences.read"])
            precondition(grants[lines.id] == ["view.render", "clipboard.write", "clipboard.paste", "preferences.read"])
            let clipboard = manifest.commands.first { $0.name == "formatClipboard" }!
            let selected = manifest.commands.first { $0.name == "formatSelection" }!
            precondition(view.preferences.isEmpty && Set(clipboard.preferences.map(\.name)) == ["indent", "autopaste"])
            precondition(Set(selected.preferences.map(\.name)) == ["indent", "autopaste"])
            precondition(grants[selected.id]?.contains("desktop.selection.transform") == true)
            precondition(grants[selected.id]?.contains("clipboard.text.read") == false)
            precondition(grants[clipboard.id]?.contains("desktop.selection.transform") == false)
            let staged = Set(project.files.map(\.path).filter { $0.hasPrefix("node_modules/js-beautify/") })
            precondition(staged == ["node_modules/js-beautify/js/lib/beautify.js", "node_modules/js-beautify/LICENSE"])
            do {
                _ = try RaycastStoreBuildDependencies(source: package,
                    supportedRuntimeAPIVersions: MacOSBuildProfile.sdkVersionsBeforeJSONFormat, target: .macOSArm64)
                fatalError("Previous SDK set unexpectedly accepted JSON Format")
            } catch RaycastStoreBuildDependencies.Failure.unsupportedRuntimeAPI("1.81.2") {}
            let siblingRevision = try RaycastStoreSource(slug: slug,
                catalog: .init(revision: MacOSReviewedBatch18.revision, slugs: [slug]))
            let tree = try read(root.appendingPathComponent(slug + ".json"))
            guard let description = try JSONSerialization.jsonObject(with: tree) as? [String: Any],
                  let sha = description["sha"] as? String else { fatalError("Missing fixture tree digest") }
            let elsewhere = try RaycastStoreSnapshot(source: siblingRevision, treeSHA: sha, recursiveTreeJSON: tree)
            let differentRevision = try RaycastStoreSourcePackage(snapshot: elsewhere, files: files)
            precondition(!MacOSReviewedJSONFormat.matches(differentRevision))
            precondition(!MacOSReviewedJSONFormat.usesBrowserBeautifier(selection.packages[0],
                source: siblingRevision, target: .macOSArm64))
            precondition(!MacOSReviewedJSONFormat.usesBrowserBeautifier(selection.packages[0],
                source: source, target: .linuxArm64))
        default: expected = ["generate"]
        }
        precondition(Set(manifest.commands.map(\.name)) == expected)
        precondition(manifest.commands.allSatisfy { MacOSExtensionRunAdmission.supports(command: $0, manifest: manifest, capabilities: grants[$0.id] ?? []) })
        precondition(RaycastStorePresentationState.catalogAdmission(source: source, supportsMacOS: true) ==
            (developer ? .browseOnly : .reviewed(commands: expected.count, tools: 0)))
        let unreviewed = try RaycastStoreSource(slug: slug, catalog: .init(revision: String(repeating: "f", count: 40), slugs: [slug]))
        precondition(RaycastStorePresentationState.catalogAdmission(source: unreviewed, supportsMacOS: true) == .browseOnly)
        let builder = tools.appendingPathComponent("keylane-extension-build")
        let recipe = try MacOSExtensionBuild.Recipe(
            compilerSHA256: MacOSExtensionBuild.hash(read(tools.appendingPathComponent("esbuild"))),
            helperSHA256: MacOSExtensionBuild.hash(read(builder)))
        func build(_ manifest: RaycastExtensionManifest) throws -> MacOSExtensionBuild.Artifact {
            let plan = try MacOSReviewedRaycastViewAdapter.installationPlan(project: project, manifest: manifest, commandGrants: grants)
            let request = try MacOSExtensionBuild.Request(recipe: recipe, plan: plan)
            let reply = try MacOSOwnedHelperProcess().run(helper: builder, input: MacOSExtensionBuild.encode(request),
                timeout: .seconds(15), outputLimit: 16 * 1024 * 1024)
            return try MacOSExtensionBuild.Artifact(request: request,
                reply: JSONDecoder().decode(MacOSExtensionBuild.Reply.self, from: reply))
        }
        let artifact = try build(manifest)
        let runtime = MacOSExtensionBuild.hash(try read(tools.appendingPathComponent("keylane-extension-run")))
        let id = UUID()
        let digest = try StoreRuntimeBridge.projectDigest(entry: manifest.commands[0].entry,
            files: project.files.map { .init(path: $0.path, body: $0.body) })
        func units(_ artifact: MacOSExtensionBuild.Artifact) -> [StoreRuntimeBridge.BuiltCommand] {
            artifact.commands.map {
                StoreRuntimeBridge.BuiltCommand(receipt: .init(provenance: .init(installation: .init(id: id.uuidString, generation: 0),
                    entry: $0.path, projectDigest: digest, runtimeDigest: runtime), artifactDigest: MacOSExtensionBuild.hash($0.body)), artifact: $0.body)
            }
        }
        let key = P256.Signing.PrivateKey()
        let oldBase64Recipe = slug == MacOSReviewedBatch19.base64
        let issuedRecipe = RaycastStoreArtifactSeal.Recipe(identifier: "batch-18-offline", runtimeDigest: runtime,
            qualifiedAPIVersions: oldBase64Recipe ? MacOSBuildProfile.sdkVersionsBeforeJSONFormat : versions, buildRecipe: recipe)
        let seal = try RaycastStoreArtifactSeal(publicKey: key.publicKey, recipe: issuedRecipe)
        let capabilities = Set(grants.values.flatMap { $0 })
        let sealed = try seal.issue(source: source, installationID: id, project: project, built: units(artifact),
            capabilities: capabilities, commandCapabilities: grants, buildArtifact: artifact, sign: { try key.signature(for: $0) })
        let trusted = try seal.verify(bytes: sealed.bytes, source: source, installationID: id)
        precondition(grants.allSatisfy { trusted.capabilities(for: $0.key) == $0.value })
        if slug == MacOSReviewedBatch19.slugify {
            for args in [[:], ["strict": "0"], ["strict": "1"]] {
                let context = try MacOSExtensionRunAdmission.launchContext(commandID: MacOSReviewedBatch19.slugifyCommandID,
                    trusted: trusted, snapshot: .init(), arguments: args)
                precondition(context.arguments == args)
            }
            do {
                _ = try MacOSExtensionRunAdmission.launchContext(commandID: MacOSReviewedBatch19.slugifyCommandID,
                    trusted: trusted, snapshot: .init(), arguments: ["strict": "2"])
                fatalError("An unknown choice reached the guest")
            } catch MacOSExtensionRunAdmission.Failure.unsupportedCommand {}
        }

        do {
            _ = try seal.verify(bytes: sealed.bytes, source: unreviewed, installationID: id)
            fatalError("Wrong revision accepted")
        } catch {}
        var tampered = sealed.bytes
        tampered[tampered.startIndex] ^= 1
        do {
            _ = try seal.verify(bytes: tampered, source: source, installationID: id)
            fatalError("Tampered receipt accepted")
        } catch {}
        let registryRoot = output.appendingPathComponent("registry")
        let anchor = slug == MacOSReviewedChangeCase.slug ? Anchor() : nil
        let protected = oldBase64Recipe ? ProtectedAnchorFixture() : nil
        let registryID = UUID()
        let registryAnchor: (any RaycastStoreRegistryAnchor)?
        if let protected {
            let predecessor = try RaycastStoreProtectedReceiptState(storage: protected, registryID: registryID,
                publicKey: key.publicKey, recipe: issuedRecipe)
            try predecessor.initializeNewRegistry(observedRegistryDigest: nil)
            registryAnchor = predecessor
        } else {
            registryAnchor = anchor ?? ([MacOSReviewedJSONFormat.slug, MacOSReviewedBatch18.dice, MacOSReviewedDeveloperExamples.slug].contains(slug) ? Anchor() : nil)
        }
        let registry = try RaycastStoreDiskRegistry(root: registryRoot, trust: Trust(seal: seal), anchor: registryAnchor)
        let installed: RaycastStoreInstallation
        if slug == MacOSReviewedJSONFormat.slug {
            let form = manifest.commands.first { $0.name == "formatToJsonValue" }!
            let environment = ProcessInfo.processInfo.environment
            let previousHadFormatter = environment["KEYLANE_JSON_PREVIOUS_FORMATTER"] == "1"
            let previousHadLines = previousHadFormatter || environment["KEYLANE_JSON_PREVIOUS_LINES"] == "1"
            let previousHadSelection = previousHadLines || environment["KEYLANE_JSON_PREVIOUS_SELECTION"] == "1"
            let previousHadClipboard = previousHadSelection || environment["KEYLANE_JSON_PREVIOUS_CLIPBOARD"] == "1"
            let clipboard = manifest.commands.first { $0.name == "formatClipboard" }!
            let selected = manifest.commands.first { $0.name == "formatSelection" }!
            let lines = manifest.commands.first { $0.name == "formatJsonLines" }!
            var previousCommands = previousHadClipboard ? [form, clipboard] : [form]
            if previousHadSelection { previousCommands.append(selected) }
            if previousHadLines { previousCommands.append(lines) }
            let formatter = manifest.commands.first { $0.name == "index" }!
            let selectionPreview = manifest.commands.first { $0.name == "formatSelectionAndShow" }!
            if previousHadFormatter { previousCommands.append(formatter) }
            let oldManifest = try manifest.selectingStoreEntries(Set(previousCommands.map(\.entry)))
            let oldArtifact = try build(oldManifest)
            let previousGrants = grants.filter { id, _ in previousCommands.contains { $0.id == id } }
            let oldGrants = Set(previousGrants.values.flatMap { $0 })
            let old = try seal.issue(source: source, installationID: id, project: project, built: units(oldArtifact),
                capabilities: oldGrants, commandCapabilities: previousGrants, buildArtifact: oldArtifact,
                sign: { try key.signature(for: $0) })
            let original = try await registry.activate(registry.prepare(bytes: old.bytes, expectedDigest: old.digest,
                source: source, grantedCapabilities: oldGrants, installationID: id))
            precondition(Set(original.manifest.commands.map(\.id)) == Set(previousCommands.map(\.id)))
            let priorIDs = Set(previousCommands.map(\.id))
            precondition(MacOSReviewedStoreUpdates.additions(original) ==
                [clipboard.id, selected.id, lines.id, formatter.id, selectionPreview.id].filter { !priorIDs.contains($0) })
            let clipboardIndent = RaycastStorePreferenceKey(scope: .command(clipboard.id), name: "indent")
            let clipboardPaste = RaycastStorePreferenceKey(scope: .command(clipboard.id), name: "autopaste")
            let selectionPaste = RaycastStorePreferenceKey(scope: .command(selected.id), name: "autopaste")
            let selectionIndent = RaycastStorePreferenceKey(scope: .command(selected.id), name: "indent")
            let linesPaste = RaycastStorePreferenceKey(scope: .command(lines.id), name: "autopaste")
            let formatterPaste = RaycastStorePreferenceKey(scope: .command(formatter.id), name: "autopaste")
            let formatterIndent = RaycastStorePreferenceKey(scope: .command(formatter.id), name: "indent")
            let previewIndent = RaycastStorePreferenceKey(scope: .command(selectionPreview.id), name: "indent")
            if previousHadClipboard {
                var changes = RaycastStorePreferenceChanges()
                changes.values[clipboardIndent] = .set(.string("8"))
                changes.values[clipboardPaste] = .set(.bool(true))
                if previousHadSelection {
                    changes.values[selectionIndent] = .set(.string("2"))
                    changes.values[selectionPaste] = .set(.bool(true))
                }
                if previousHadLines { changes.values[linesPaste] = .set(.bool(true)) }
                if previousHadFormatter {
                    changes.values[formatterPaste] = .set(.bool(true))
                    changes.values[formatterIndent] = .set(.string("4"))
                }
                try await registry.save(installationID: id, generation: original.generation, changes: changes)
            }
            func storageTicket(_ generation: UInt64) -> StoreGuestRunTicket {
                let owner = StoreRuntimeBridge.Installation(id: id.uuidString, generation: generation)
                return .init(id: UUID(), profileID: id, installation: owner,
                    receipt: .init(provenance: .init(installation: owner, entry: form.entry, projectDigest: digest,
                        runtimeDigest: runtime), artifactDigest: ""), commandID: form.id, capabilities: grants[form.id]!,
                    launchContext: .init(), macOSLease: .init(initialState: true), liveLease: { true })
            }
            let storage = MacOSReviewedRaycastStorage(root: registryRoot)
            func hex(_ text: String) -> String { text.utf16.map { String(format: "%04x", $0) }.joined() }
            let snapshot = try JSONEncoder().encode([[hex("json-format/format-to-json-value"), "s" + hex(#"{"value":"kept"}"#)]])
            try storage.write(cache: nil, localStorage: snapshot, for: storageTicket(original.generation))
            let updated = try await registry.replaceUpdateCandidate(nil, replacing: original, bytes: sealed.bytes,
                expectedDigest: sealed.digest, source: source, grantedCapabilities: capabilities)
            installed = try await registry.activate(updated)
            let kept = try storage.read(for: storageTicket(installed.generation), cache: false, localStorage: true).localStorage
            precondition(kept == String(decoding: snapshot, as: UTF8.self))
            let restoredPreferences = try await registry.load(installationID: id, generation: installed.generation)
            precondition(restoredPreferences.values[linesPaste] == (previousHadLines ? .bool(true) : nil))
            precondition(restoredPreferences.values[formatterPaste] == (previousHadFormatter ? .bool(true) : nil))
            precondition(restoredPreferences.values[formatterIndent] == (previousHadFormatter ? .string("4") : nil))
            precondition(restoredPreferences.values[previewIndent] == nil)
            precondition(restoredPreferences.values[selectionPaste] == (previousHadSelection ? .bool(true) : nil))
            precondition(restoredPreferences.values[selectionIndent] == (previousHadSelection ? .string("2") : nil))
            if previousHadClipboard {
                precondition(restoredPreferences.values[clipboardIndent] == .string("8"))
                precondition(restoredPreferences.values[clipboardPaste] == .bool(true))
            }
            precondition(installed.id == original.id && installed.generation > original.generation &&
                Set(installed.manifest.commands.map(\.name)) == expected)
            do {
                try await registry.validate(installationID: original.id, generation: original.generation, commandID: form.id, capabilities: [])
                fatalError("Old JSON command generation ran")
            } catch RaycastStoreDiskRegistry.Failure.stale {}
            print("PASS JSON Format same-version update from \(previousCommands.count) commands preserves storage and preferences")
        } else if slug == MacOSReviewedBatch18.dice {
            let custom = manifest.commands.first { $0.id == MacOSReviewedCustomDice.commandID }!
            let oldCommands = manifest.commands.filter { $0.id != custom.id }
            let oldArtifact = try build(manifest.selectingStoreEntries(Set(oldCommands.map(\.entry))))
            let oldGrants = grants.filter { $0.key != custom.id }
            let old = try seal.issue(source: source, installationID: id, project: project, built: units(oldArtifact),
                capabilities: Set(oldGrants.values.flatMap { $0 }), commandCapabilities: oldGrants, buildArtifact: oldArtifact,
                sign: { try key.signature(for: $0) })
            let original = try await registry.activate(registry.prepare(bytes: old.bytes, expectedDigest: old.digest,
                source: source, grantedCapabilities: old.capabilities, installationID: id))
            precondition(MacOSReviewedStoreUpdates.additions(original) == [custom.id])
            let candidate = try await registry.replaceUpdateCandidate(nil, replacing: original, bytes: sealed.bytes,
                expectedDigest: sealed.digest, source: source, grantedCapabilities: capabilities)
            let upgraded = try await registry.activate(candidate)
            precondition(upgraded.id == original.id && upgraded.generation > original.generation)
            precondition(upgraded.canOptIn(custom) && !upgraded.allowsCommand(custom))
            precondition(oldCommands.allSatisfy { upgraded.allowsCommand($0) })
            do {
                try await registry.validate(installationID: id, generation: upgraded.generation, commandID: custom.id, capabilities: [])
                fatalError("Default-off dice command ran")
            } catch RaycastStoreDiskRegistry.Failure.inactive {}
            func settingsLink(_ receipt: RaycastStoreInstallation) -> MacOSNoViewCapabilities.FeedbackSettingsLink {
                .reviewed(commandID: custom.id, installation: .init(id: id.uuidString, generation: receipt.generation),
                          grants: grants[custom.id]!, invocation: .init())!
            }
            let wasDisabled = await settingsLink(upgraded).isCurrent(in: registry)
            precondition(!wasDisabled)
            let enabled = try await registry.setDefaultOffCommand(upgraded, commandID: custom.id, enabled: true)
            precondition(enabled.allowsCommand(custom))
            let offered = settingsLink(enabled)
            let canOpen = await offered.isCurrent(in: registry)
            precondition(canOpen)
            let minKey = RaycastStorePreferenceKey(scope: .command(custom.id), name: "min")
            let maxKey = RaycastStorePreferenceKey(scope: .command(custom.id), name: "max")
            let before = try await registry.load(installationID: id, generation: enabled.generation)
            let defaults = try MacOSExtensionRunAdmission.launchContext(commandID: custom.id, trusted: trusted, snapshot: before)
            let defaultValues = defaults.ordinaryPreferences.compactMapValues {
                if case .text(let value) = $0 { return value }
                return nil
            } as [String: String]
            precondition(defaultValues == ["min": "1", "max": "6"])
            var changes = RaycastStorePreferenceChanges()
            changes.values[minKey] = .set(.string("-3"))
            changes.values[maxKey] = .set(.string("9"))
            try await registry.save(installationID: id, generation: enabled.generation, changes: changes)
            let reopened = try RaycastStoreDiskRegistry(root: registryRoot, trust: Trust(seal: seal), anchor: registryAnchor)
            let restored = try await reopened.installations()[0]
            let preferences = try await reopened.load(installationID: id, generation: restored.generation)
            let context = try MacOSExtensionRunAdmission.launchContext(commandID: custom.id, trusted: trusted, snapshot: preferences)
            let savedValues = context.ordinaryPreferences.compactMapValues {
                if case .text(let value) = $0 { return value }
                return nil
            } as [String: String]
            precondition(restored.allowsCommand(custom) && savedValues == ["min": "-3", "max": "9"])
            let launch = try await reopened.validate(installationID: id, generation: restored.generation,
                commandID: custom.id, capabilities: grants[custom.id]!)
            let opened = try seal.open(launch, installation: restored, commandID: custom.id)
            try opened.bytes.write(to: output.appendingPathComponent(custom.name + ".js"))
            let disabled = try await reopened.setDefaultOffCommand(restored, commandID: custom.id, enabled: false)
            precondition(!disabled.allowsCommand(custom) && oldCommands.allSatisfy { disabled.allowsCommand($0) })
            let oldLinkAfterDisable = await offered.isCurrent(in: reopened)
            precondition(!oldLinkAfterDisable)
            do {
                try await reopened.validate(installationID: id, generation: restored.generation, commandID: custom.id, capabilities: [])
                fatalError("Old custom dice generation ran after disable")
            } catch RaycastStoreDiskRegistry.Failure.stale {}
            let reenabled = try await reopened.setDefaultOffCommand(disabled, commandID: custom.id, enabled: true)
            let oldLinkAfterReenable = await offered.isCurrent(in: reopened)
            let newOffer = settingsLink(reenabled)
            let newLinkAfterReenable = await newOffer.isCurrent(in: reopened)
            precondition(!oldLinkAfterReenable && newLinkAfterReenable)
            installed = try await reopened.setDefaultOffCommand(reenabled, commandID: custom.id, enabled: false)
            print("PASS Dice & Coin: 2→3 same-version update, default off, preferences, reopen, and feedback link generation")
        } else {
            let candidate = try await registry.prepare(bytes: sealed.bytes, expectedDigest: sealed.digest, source: source,
                grantedCapabilities: capabilities, installationID: id)
            installed = try await registry.activate(candidate)
        }
        if let anchor {
            let command = installed.manifest.commands.first { $0.name == "convert-upper-case" }!
            let sibling = installed.manifest.commands.first { $0.name == "convert-camel-case" }!
            precondition(installed.manifest.commands.allSatisfy { !installed.allowsCommand($0) })
            for id in [command.id, sibling.id] {
                do {
                    try await registry.validate(installationID: installed.id, generation: installed.generation, commandID: id, capabilities: [])
                    fatalError("Default-off command ran")
                } catch RaycastStoreDiskRegistry.Failure.inactive {}
            }
            let enabled = try await registry.setDefaultOffCommand(installed, commandID: command.id, enabled: true)
            precondition(enabled.generation > installed.generation && enabled.allowsCommand(command) && !enabled.allowsCommand(sibling))
            let reopened = try RaycastStoreDiskRegistry(root: registryRoot, trust: Trust(seal: seal), anchor: anchor)
            let receipts = try await reopened.installations()
            let restored = receipts[0]
            precondition(restored.id == enabled.id && restored.allowsCommand(command) && !restored.allowsCommand(sibling))
            let launch = try await reopened.validate(installationID: restored.id, generation: restored.generation,
                commandID: command.id, capabilities: grants[command.id]!)
            let launched = try seal.open(launch, installation: restored, commandID: command.id)
            precondition(launched.bytes == artifact.commands.first { $0.path == command.entry }?.body)
            // A rejected update should not revoke the live receipt or remove another opt-in.
            do {
                _ = try await reopened.setDefaultOffCommand(installed, commandID: sibling.id, enabled: true)
                fatalError("Stale toggle accepted")
            } catch RaycastStoreDiskRegistry.Failure.stale {}
            let disabled = try await reopened.setDefaultOffCommand(restored, commandID: command.id, enabled: false)
            do {
                try await reopened.validate(installationID: restored.id, generation: restored.generation, commandID: command.id, capabilities: [])
                fatalError("Old enabled generation ran")
            } catch RaycastStoreDiskRegistry.Failure.stale {}
            do {
                try await reopened.validate(installationID: disabled.id, generation: disabled.generation, commandID: command.id, capabilities: [])
                fatalError("Disabled command ran")
            } catch RaycastStoreDiskRegistry.Failure.inactive {}
            let restarted = try RaycastStoreDiskRegistry(root: registryRoot, trust: Trust(seal: seal), anchor: anchor)
            let afterDisable = try await restarted.installations()[0]
            precondition(afterDisable.enabled && !afterDisable.allowsCommand(command) && !afterDisable.allowsCommand(sibling))
            try await restarted.uninstall(installationID: afterDisable.id, expectedGeneration: afterDisable.generation)
            let remaining = try await restarted.installations()
            precondition(remaining.isEmpty)
            // The disposable runtime harness tests built bundles, not native UI events.
            for command in installed.manifest.commands {
                let built = artifact.commands.first { $0.path == command.entry }!
                try built.body.write(to: output.appendingPathComponent(command.name + ".js"))
            }
            print("PASS Change Case: 21 built/sealed commands, default off, one opt-in, reopen, stale generation, disable and uninstall")
            return
        }
        let activeRegistry: RaycastStoreDiskRegistry
        let activeSeal: RaycastStoreArtifactSeal
        if let protected {
            let currentRecipe = RaycastStoreArtifactSeal.Recipe(identifier: issuedRecipe.identifier, runtimeDigest: runtime,
                qualifiedAPIVersions: versions, buildRecipe: recipe)
            let currentAnchor = try RaycastStoreProtectedReceiptState(storage: protected, registryID: registryID,
                publicKey: key.publicKey, recipe: currentRecipe, owner: nil,
                previousQualifiedAPIVersions: MacOSBuildProfile.previousQualifiedRuntimeSDKVersions)
            activeSeal = try RaycastStoreArtifactSeal(publicKey: key.publicKey, recipe: currentRecipe)
            activeRegistry = try RaycastStoreDiskRegistry(root: registryRoot, trust: Trust(seal: activeSeal), anchor: currentAnchor)
            let file = registryRoot.appendingPathComponent("registry.json")
            let before = try read(file)
            let migrated = try await activeRegistry.migrateSDKQualifications()
            precondition(migrated)
            let after = try read(file)
            precondition(before == after)
            let restored = try await activeRegistry.installations()
            precondition(restored.count == 1 && restored[0].id == installed.id &&
                restored[0].generation == installed.generation && restored[0].enabled)
            print("PASS existing Base64 1.104.25 signed receipt after adding SDK 1.81.2")
        } else {
            activeRegistry = registry
            activeSeal = seal
        }
        for command in installed.manifest.commands where installed.allowsCommand(command) {
            let launch = try await activeRegistry.validate(installationID: installed.id, generation: installed.generation,
                commandID: command.id, capabilities: grants[command.id]!)
            let opened = try activeSeal.open(launch, installation: installed, commandID: command.id)
            let url = output.appendingPathComponent(command.name + ".js")
            try opened.bytes.write(to: url)
        }
        let disabled = try await activeRegistry.setEnabled(installationID: installed.id, expectedGeneration: installed.generation, enabled: false)
        if developer {
            let reopened = try RaycastStoreDiskRegistry(root: registryRoot, trust: Trust(seal: activeSeal), anchor: registryAnchor)
            let recovered = try await reopened.installations()
            precondition(recovered.count == 1 && recovered[0].id == installed.id && !recovered[0].enabled)
            let on = try await reopened.setEnabled(installationID: installed.id, expectedGeneration: disabled.generation, enabled: true)
            precondition(on.enabled && on.generation > installed.generation)
            try await reopened.uninstall(installationID: installed.id, expectedGeneration: on.generation)
            let remaining = try await reopened.installations()
            precondition(remaining.isEmpty)
        }
        do {
            _ = try await activeRegistry.validate(installationID: installed.id, generation: installed.generation,
                commandID: installed.manifest.commands[0].id, capabilities: [])
            fatalError("Disabled receipt accepted")
        } catch {}
        print("PASS \(slug) with \(expected.count) built, sealed, registered and verified commands")
    }
}
