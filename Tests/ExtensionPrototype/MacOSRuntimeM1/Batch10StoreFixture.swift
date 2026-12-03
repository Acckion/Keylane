import CryptoKit
import Foundation
import KeylaneCore

enum Batch10StoreFixture {
    private enum Failure: Error { case fixture(String) }

    @MainActor static func run(profile: MacOSBuildProfile) async throws -> [String: Bool] {
        let first = try project("a"), second = try project("b"), ignored = try project("c")
        let toolPath = "src/greet.ts"
        let reviews = try [first, second].map { project in
            MacOSReviewedStoreTool.Review(source: project.source,
                projectDigest: try StoreRuntimeBridge.projectDigest(entry: toolPath, files: project.files.map {
                    .init(path: $0.path, body: $0.body)
                }), entries: [toolPath: [.init("value", description: "Synthetic input", kind: .string(maximumLength: 32))]])
        }
        let service = try MacOSStoreBuildInstallationService(profile: profile, toolReviews: reviews)
        let backend = try RaycastStoreInstallCoordinator(root: profile.root, service: service, anchor: profile.anchor,
            requiresExistingRoot: true, acquireProject: { source, _ in
                guard let match = [first, second, ignored].first(where: { $0.source == source }) else { throw Failure.fixture("source") }
                return match
            })
        let installer = RaycastStoreInstaller(backend: backend)

        let sampleID = UUID()
        let artifact = try await service.build(project: first, source: first.source, installationID: sampleID)
        _ = try service.verify(bytes: artifact.bytes, source: first.source, installationID: sampleID)
        let wrongID = (try? service.verify(bytes: artifact.bytes, source: first.source, installationID: UUID())) == nil
        let wrongRevision = (try? service.verify(bytes: artifact.bytes, source: second.source, installationID: sampleID)) == nil
        let noReview = try RaycastStoreArtifactSeal(publicKey: profile.publicKey, recipe: profile.sealRecipe, toolReviews: [])
        let noReviewRejected = (try? noReview.verify(bytes: artifact.bytes, source: first.source, installationID: sampleID)) == nil
        var envelope = try JSONSerialization.jsonObject(with: artifact.bytes) as? [String: Any] ?? [:]
        guard let encoded = envelope["payload"] as? String, var payload = Data(base64Encoded: encoded) else { throw Failure.fixture("envelope") }
        payload.append(0x20)
        envelope["payload"] = payload.base64EncodedString()
        let tamperRejected = (try? service.verify(bytes: JSONSerialization.data(withJSONObject: envelope), source: first.source,
                                                   installationID: sampleID)) == nil
        var results = ["receiptMismatchRejected": wrongID && wrongRevision && noReviewRejected && tamperRejected]

        let installed = try await installer.prepareAndInstall(first.source)
        let initial = try tool(installed)
        func catalog(_ snapshot: RaycastStoreInstallation) -> [AIToolRegistration] {
            AIReviewedExtensionTool.installedRegistrations([snapshot], backend: backend) { _, _ in true }
        }
        results["defaultOffAndNotALauncherCommand"] = catalog(installed).isEmpty && initial.authorization == nil &&
            installed.manifest.commands.map(\.name) == ["main"]
        let on = try await backend.setToolAuthorization(installed, name: initial.name, granted: true)
        let grant = try tool(on)
        let refreshed = try await backend.installations().first(where: { $0.id == on.id })
        results["userGrantStoredAndDiscoverable"] = grant.authorization != nil && refreshed.flatMap { try? tool($0).authorization } == grant.authorization &&
            refreshed.map { catalog($0).count == 1 } == true

        guard let definition = catalog(on).first?.definition else { throw Failure.fixture("catalog") }
        let call = try AIToolCall(id: "fixture-call", name: definition.name, arguments: ["value": .string("test")])
        let recipient = AIToolRecipient(destination: "tool-fixture.invalid", model: "synthetic-model")
        let denied = try AIToolRun(registrations: catalog(on), recipient: recipient, isCurrent: { true }, approveRequest: { _ in false })
        results["perCallDenial"] = try await denied.execute(call, scope: "fixture", progress: { _ in }).isError

        let actual = try AIToolRun(registrations: catalog(on), recipient: recipient, isCurrent: { true }, approveRequest: {
            $0.arguments.contains("tool-fixture.invalid") && $0.arguments.contains("synthetic-model") &&
                $0.arguments.contains("First-party Tool") && $0.arguments.contains("test")
        })
        try await actual.nextRound()
        let response = try await actual.execute(call, scope: "fixture", progress: { _ in })
        results["signedStoreToolReturnedSyntheticResult"] = response.text == "fixture-a:test" && !response.isError

        let off = try await backend.setToolAuthorization(on, name: initial.name, granted: false)
        let reenabled = try await backend.setToolAuthorization(off, name: initial.name, granted: true)
        let renewed = try tool(reenabled)
        var publicationRejected = false
        do { try await actual.validateCurrent() } catch is CancellationError { publicationRejected = true }
        var advertisementRejected = false
        do { try await denied.nextRound() } catch is CancellationError { advertisementRejected = true }
        let oldRejected = (try? await backend.runTool(on, tool: grant, call: call)) == nil
        results["revocationInvalidatesOldInvocationAndResult"] = catalog(off).isEmpty && publicationRejected && advertisementRejected && oldRejected &&
            renewed.authorization != nil && renewed.authorization != grant.authorization

        let updated = try await installer.prepareAndUpdate(second.source, replacing: reenabled)
        let updatedTool = try tool(updated)
        let oldStillCurrent = await backend.isToolCurrent(reenabled, tool: renewed)
        results["updateHasNoInheritedToolAuthority"] = updated.generation > reenabled.generation &&
            updatedTool.authorization == nil && catalog(updated).isEmpty && !oldStillCurrent
        let updateGrant = try await backend.setToolAuthorization(updated, name: updatedTool.name, granted: true)
        let live = try tool(updateGrant)
        let asyncRun = try AIToolRun(registrations: catalog(updateGrant), recipient: recipient, isCurrent: { true },
            approveRequest: { $0.arguments.contains("tool-fixture.invalid") })
        let asyncResponse = try await asyncRun.execute(call, scope: "fixture", progress: { _ in })
        results["signedAsyncStoreToolReturnedSyntheticResult"] = asyncResponse.text == "fixture-b:test" && !asyncResponse.isError
        try await backend.uninstall(installationID: updateGrant.id)
        results["uninstallInvalidatesTool"] = !(await backend.isToolCurrent(updateGrant, tool: live))
        let unreviewed = try await installer.prepareAndInstall(ignored.source)
        results["unreviewedDeclarationDoesNotChangeOrdinaryInstall"] = unreviewed.tools.isEmpty && unreviewed.manifest.commands.count == 1
        try await backend.uninstall(installationID: unreviewed.id)
        return results
    }

    private static func tool(_ receipt: RaycastStoreInstallation) throws -> RaycastStoreInstallation.Tool {
        guard receipt.tools.count == 1, let tool = receipt.tools.first else { throw Failure.fixture("exactly one Tool") }
        return tool
    }

    private static func project(_ revision: String) throws -> RaycastStoreBuildProject {
        let slug = "fixture-extension-tool"
        let source = try RaycastStoreSource(slug: slug, catalog: .init(revision: String(repeating: revision, count: 40), slugs: [slug]))
        let files = [
            "package.json": Data(#"{"name":"fixture-extension-tool","author":"fixture","title":"First-party Tool","platforms":["macOS"],"commands":[{"name":"main","title":"Main","mode":"no-view"}],"tools":[{"name":"greet","title":"Greet","description":"Synthetic greeting."}]}"#.utf8),
            "src/main.ts": Data("export default () => {};".utf8),
            "src/greet.ts": Data((revision == "b"
                ? "export default async (input: { value: string }) => 'fixture-b:' + (await Promise.resolve(input.value));"
                : "export default (input: { value: string }) => 'fixture-" + revision + ":' + input.value;").utf8),
        ]
        let tree = files.map { path, bytes -> [String: Any] in
            let sha = Insecure.SHA1.hash(data: Data("blob \(bytes.count)\0".utf8) + bytes).map { String(format: "%02x", $0) }.joined()
            return ["path": path, "sha": sha, "size": bytes.count, "mode": "100644", "type": "blob"]
        } + [["path": "src", "sha": source.revision, "mode": "040000", "type": "tree"]]
        let snapshot = try RaycastStoreSnapshot(source: source, treeSHA: source.revision,
            recursiveTreeJSON: JSONSerialization.data(withJSONObject: ["sha": source.revision, "truncated": false, "tree": tree]))
        return try .init(source: .init(snapshot: snapshot, files: files), supportedRuntimeAPIVersions: [], tarballs: [:], target: .macOSArm64)
    }
}
