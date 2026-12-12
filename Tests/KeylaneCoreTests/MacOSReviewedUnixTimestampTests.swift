import CryptoKit
import XCTest
@testable import KeylaneCore

final class MacOSReviewedUnixTimestampTests: XCTestCase {
    typealias Review = MacOSReviewedUnixTimestamp

    func testExactReviewedRevisionAndGrantsOnly() throws {
        let source = try makeSource(revision: Review.revision)
        let entries = try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: Review.sdk)
        XCTAssertEqual(entries.map(\.commandID), [Review.current, Review.decode, Review.encode].map(Review.commandID))
        XCTAssertEqual(entries.map(\.mode), [.noView, .view, .view])
        XCTAssertEqual(entries.map(\.capabilities), [
            ["clipboard.write", "feedback.toast", "preferences.read"], ["view.render", "preferences.read"],
            ["view.render", "preferences.read", "clipboard.write"]
        ])
        XCTAssertThrowsError(try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: "1.104.24"))
        XCTAssertFalse(MacOSReviewedRaycastCommand.supports(try makeSource(revision: String(repeating: "0", count: 40))))
        let currentID = Review.commandID(Review.current)
        XCTAssertEqual(try MacOSRestrictedNoViewDriver.desktopGrants(commandID: currentID,
            capabilities: entries[0].capabilities, foreground: true), ["clipboard.write"])
        XCTAssertThrowsError(try MacOSRestrictedNoViewDriver.desktopGrants(commandID: currentID,
            capabilities: entries[0].capabilities, foreground: false))
        XCTAssertThrowsError(try MacOSRestrictedNoViewDriver.desktopGrants(commandID: currentID,
            capabilities: entries[0].capabilities.union(["clipboard.read"]), foreground: true))
        XCTAssertEqual(try MacOSRestrictedNoViewDriver.desktopGrants(commandID: MacOSReviewedRaycastCommand.commandID,
            capabilities: entries[0].capabilities, foreground: true), [])
        for (slug, revision) in [("base64", Review.revision), ("json-format", MacOSReviewedBatch18.revision)] {
            let unreviewed = try RaycastStoreSource(slug: slug, catalog: .init(revision: revision, slugs: [slug]))
            XCTAssertFalse(MacOSReviewedRaycastCommand.supports(unreviewed))
        }
    }

    func testVerifiedOfflineProjectAndFormAdmission() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["KEYLANE_TIMESTAMP_OFFLINE_FIXTURE"],
              let react = env["KEYLANE_REACT_FIXTURE_ROOT"] else { throw XCTSkip("Pinned offline fixture not supplied") }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let source = try makeSource(revision: Review.revision)
        let snapshot = try MacOSReviewedRaycastCommand.snapshot(for: source)
        let sourceFiles = try Dictionary(uniqueKeysWithValues: snapshot.files.map {
            ($0.path, try Data(contentsOf: directory.appendingPathComponent("source/" + $0.path)))
        })
        let package = try RaycastStoreSourcePackage(snapshot: snapshot, files: sourceFiles)
        let versions = MacOSBuildProfile.qualifiedRuntimeSDKVersions
        let selection = try RaycastStoreBuildDependencies(source: package, supportedRuntimeAPIVersions: versions, target: .macOSArm64)
        XCTAssertEqual(selection.runtimeAPIVersion, Review.sdk)
        XCTAssertTrue(selection.packages.isEmpty)
        let renderer = try MacOSReviewedRaycastViewAdapter.stagingDependencies(for: source, target: .macOSArm64, selection: selection)
        XCTAssertEqual(renderer.archives.map(\.name), ["react", "react-reconciler", "scheduler", "whatwg-url", "tr46", "punycode", "webidl-conversions"])
        let archives = try Dictionary(uniqueKeysWithValues: renderer.archives.map { entry in
            let file = MacOSNodeWebURL.dependencies.contains(where: { node in node.path == entry.path }) ? try MacOSNodeWebURLArchiveTests.archiveURL(for: entry) : URL(fileURLWithPath: react).appendingPathComponent(entry.name + ".tgz")
            return (entry.path, try Data(contentsOf: file))
        })
        let project = try RaycastStoreBuildProject(source: package, supportedRuntimeAPIVersions: versions, tarballs: archives, target: .macOSArm64)
        XCTAssertTrue(project.files.contains { $0.path == MacOSNodeUtil.file.path && $0.body == MacOSNodeUtil.file.body })
        XCTAssertTrue(project.files.contains { $0.path == MacOSNodeAssert.file.path && $0.body == MacOSNodeAssert.file.body })
        XCTAssertTrue(project.files.contains { $0.path == MacOSNodeZlib.file.path && $0.body == MacOSNodeZlib.file.body })
        XCTAssertFalse(project.files.contains { $0.path.hasPrefix("node_modules/@keylane/node-bounded-transform/") })
        for file in [MacOSNodeStream.indexFile, MacOSNodeStream.promisesFile, MacOSNodeReadableStream.file, MacOSNodeWritableStream.file, MacOSNodeHTTPHeaders.file] + MacOSNodeHTTPClient.files + MacOSAsyncReact.files {
            XCTAssertTrue(project.files.contains { $0.path == file.path && $0.body == file.body })
            XCTAssertTrue(MacOSReviewedRaycastViewAdapter.isReservedNodeAdapterPath(file.path))
        }
        XCTAssertTrue(project.files.contains { $0.path == MacOSNodeStringDecoder.file.path && $0.body == MacOSNodeStringDecoder.file.body })
        XCTAssertTrue(project.files.contains { $0.path == MacOSNodeQueryString.file.path && $0.body == MacOSNodeQueryString.file.body })
        XCTAssertTrue(project.files.contains { $0.path == MacOSNodeLegacyURL.file.path && $0.body == MacOSNodeLegacyURL.file.body })
        let punycodeNotice = try XCTUnwrap(project.files.first { $0.path == MacOSNodeWebURL.root + "/node_modules/punycode/LICENSE-MIT.txt" })
        let punycode = try MacOSNodePunycode.file(retainingLicense: punycodeNotice.body)
        XCTAssertTrue(project.files.contains { $0.path == punycode.path && $0.body == punycode.body })
        XCTAssertTrue(MacOSNodeProcess.files.allSatisfy { target in project.files.contains { $0.path == target.path && $0.body == target.body } })
        XCTAssertTrue(project.files.contains { $0.path == MacOSNodeOS.file.path && $0.body == MacOSNodeOS.file.body })
        XCTAssertTrue(project.files.contains { $0.path == MacOSNodeAsyncHooks.file.path && $0.body == MacOSNodeAsyncHooks.file.body })
        XCTAssertTrue(MacOSReviewedRaycastViewAdapter.isReservedNodeAdapterPath(MacOSNodeAsyncHooks.file.path.uppercased()))
        XCTAssertFalse(MacOSReviewedRaycastViewAdapter.isReservedNodeAdapterPath(MacOSNodeAsyncHooks.root + "-other/index.js"))
        let grants = Dictionary(uniqueKeysWithValues: Review.entries.map { ($0.commandID, $0.capabilities) })
        let manifest = try MacOSReviewedRaycastCommand.manifest(data: XCTUnwrap(sourceFiles["package.json"]), files: Set(project.files.map(\.path)),
            source: source, apiVersion: project.runtimeAPIVersion)
        for command in manifest.commands {
            XCTAssertTrue(MacOSExtensionRunAdmission.supports(command: command, manifest: manifest, capabilities: grants[command.id] ?? []))
            if command.mode == .view {
                XCTAssertFalse(MacOSExtensionRunAdmission.supports(command: command, manifest: manifest, capabilities: ["view.render"]))
            }
        }
        let plan = try MacOSReviewedRaycastViewAdapter.installationPlan(project: project, manifest: manifest, commandGrants: grants)
        XCTAssertFalse(plan.files.contains { $0.path.hasPrefix(MacOSNodeTimers.root + "/") })
        XCTAssertEqual(plan.viewEntries, ["src/date-to-timestamp.tsx", "src/timestamp-to-date.tsx"])
        XCTAssertEqual(Set(plan.entries), Set(["src/current-timestamp.tsx", "src/date-to-timestamp.tsx", "src/timestamp-to-date.tsx"]))
        let currentPath = "src/current-timestamp.tsx"
        XCTAssertThrowsError(try Review.buildFiles([.init(path: currentPath, body: Data("Clipboard.copy(timestamp.toString());".utf8))],
            entries: [currentPath], source: source))
        if let location = env["KEYLANE_TIMESTAMP_OFFLINE_STAGE"] {
            let stage = URL(fileURLWithPath: location, isDirectory: true)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
            for file in plan.files {
                let url = stage.appendingPathComponent(file.path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.body.write(to: url, options: .withoutOverwriting)
            }
        }
        if let bundles = env["KEYLANE_TIMESTAMP_OFFLINE_BUNDLES"] {
            let installation = UUID()
            let runtime = String(repeating: "3", count: 64)
            let recipe = try MacOSExtensionBuild.Recipe(compilerSHA256: String(repeating: "1", count: 64),
                helperSHA256: String(repeating: "2", count: 64))
            let signingKey = P256.Signing.PrivateKey()
            let seal = try RaycastStoreArtifactSeal(publicKey: signingKey.publicKey, recipe: .init(identifier: "timestamp-offline",
                runtimeDigest: runtime, qualifiedAPIVersions: versions, buildRecipe: recipe))
            let digest = try StoreRuntimeBridge.projectDigest(entry: try XCTUnwrap(manifest.commands.first?.entry),
                files: project.files.map { .init(path: $0.path, body: $0.body) })
            let outputs = try plan.entries.map { entry in
                let url = URL(fileURLWithPath: bundles).appendingPathComponent(URL(fileURLWithPath: entry).lastPathComponent + ".js")
                return MacOSExtensionBuild.File(path: entry, body: try Data(contentsOf: url))
            }
            let request = try MacOSExtensionBuild.Request(recipe: recipe, plan: plan)
            let artifact = try MacOSExtensionBuild.Artifact(request: request, reply: .init(id: request.id,
                recipeDigest: recipe.digest, projectDigest: plan.digest, commands: outputs))
            let built = outputs.map {
                StoreRuntimeBridge.BuiltCommand(receipt: .init(provenance: .init(installation: .init(id: installation.uuidString, generation: 0),
                    entry: $0.path, projectDigest: digest, runtimeDigest: runtime), artifactDigest: MacOSExtensionBuild.hash($0.body)),
                    artifact: $0.body)
            }
            let issued = try seal.issue(source: source, installationID: installation, project: project, built: built,
                capabilities: Set(grants.values.flatMap { $0 }), commandCapabilities: grants, buildArtifact: artifact,
                sign: { try signingKey.signature(for: $0) })
            let trusted = try seal.verify(bytes: issued.bytes, source: source, installationID: installation)
            XCTAssertEqual(Set(trusted.manifest.commands.map(\.id)), Set(grants.keys))
            for (id, expected) in grants { XCTAssertEqual(trusted.capabilities(for: id), expected) }
        }
    }

    private func makeSource(revision: String) throws -> RaycastStoreSource {
        try .init(slug: Review.slug, catalog: .init(revision: revision, slugs: [Review.slug]))
    }
}
