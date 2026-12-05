import CryptoKit
import Foundation
import KeylaneCore

enum Batch10StoreFixture {
    private enum Failure: Error { case fixture(String) }

    @MainActor static func run(profile: MacOSBuildProfile, toolOnly: Bool) async throws -> [String: Bool] {
        let first = try project("a", toolOnly: toolOnly), second = try project("b", toolOnly: toolOnly)
        let ignored = try project("c", toolOnly: false), unreviewedOnly = try project("d", toolOnly: true)
        let toolPath = "src/greet.ts"
        let reviews = try [first, second].map { project in
            MacOSReviewedStoreTool.Review(source: project.source,
                projectDigest: try StoreRuntimeBridge.projectDigest(entry: toolPath, files: project.files.map {
                    .init(path: $0.path, body: $0.body)
                }), entries: [toolPath: [.init("value", description: "Synthetic input", kind: .string(maximumLength: 32))]],
                confirmationEntries: project.source == second.source ? [toolPath] : [])
        }
        let service = try MacOSStoreBuildInstallationService(profile: profile, toolReviews: reviews)
        let backend = try RaycastStoreInstallCoordinator(root: profile.root, service: service, anchor: profile.anchor,
            requiresExistingRoot: true, acquireProject: { source, _ in
                guard let match = [first, second, ignored, unreviewedOnly].first(where: { $0.source == source }) else { throw Failure.fixture("source") }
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

        if toolOnly {
            guard var body = try JSONSerialization.jsonObject(with: Data(payload.dropLast())) as? [String: Any] else {
                throw Failure.fixture("tool-only payload")
            }
            body.removeValue(forKey: "tools")
            let modifiedBody = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
            // This signs with the temporary fixture's protected key. A valid
            // signature does not make an empty, internally inconsistent receipt valid.
            let signature = try profile.sign(Data("keylane-store-command-grants-v3\0".utf8) + modifiedBody)
            envelope["payload"] = modifiedBody.base64EncodedString()
            envelope["signature"] = signature.rawRepresentation.base64EncodedString()
            results["signedEmptyReceiptRejected"] = (try? service.verify(bytes: JSONSerialization.data(withJSONObject: envelope),
                                                                        source: first.source, installationID: sampleID)) == nil
            results["unreviewedToolOnlyRejected"] = (try? await installer.prepareAndInstall(unreviewedOnly.source)) == nil
            let afterRejection = try await backend.installations()
            results["unreviewedToolOnlyRejected"] = results["unreviewedToolOnlyRejected"] == true && afterRejection.isEmpty
        }

        let installed = try await installer.prepareAndInstall(first.source)
        let initial = try tool(installed)
        func catalog(_ snapshot: RaycastStoreInstallation) -> [AIToolRegistration] {
            AIReviewedExtensionTool.installedRegistrations([snapshot], backend: backend) { _, _ in true }
        }
        results["defaultOffAndNotALauncherCommand"] = catalog(installed).isEmpty && initial.authorization == nil &&
            installed.manifest.commands.map(\.name) == (toolOnly ? [] : ["main"])
        let on = try await backend.setToolAuthorization(installed, name: initial.name, granted: true)
        let grant = try tool(on)
        let refreshed = try await backend.installations().first(where: { $0.id == on.id })
        results["userGrantStoredAndDiscoverable"] = grant.authorization != nil && refreshed.flatMap { try? tool($0).authorization } == grant.authorization &&
            refreshed.map { catalog($0).count == 1 } == true

        guard let definition = catalog(on).first?.definition else { throw Failure.fixture("catalog") }
        let call = try AIToolCall(id: "fixture-call", name: definition.name, arguments: ["value": .string("test")])
        if toolOnly {
            let ready = try? await backend.launchReadiness(installationID: on.id, commandID: definition.name)
            let launched: Void? = try? await backend.launch(installationID: on.id, commandID: definition.name)
            results["toolIsNotAProductLauncherCommand"] = on.manifest.commands.isEmpty &&
                catalog(on).map(\.definition.name) == [definition.name] && ready == nil && launched == nil
        }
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
            updatedTool.authorization == nil && catalog(updated).isEmpty && !oldStillCurrent &&
            (!toolOnly || updated.manifest.commands.isEmpty)
        let updateGrant = try await backend.setToolAuthorization(updated, name: updatedTool.name, granted: true)
        let live = try tool(updateGrant)
        var previewSeen = false
        let asyncRun = try AIToolRun(registrations: catalog(updateGrant), recipient: recipient, isCurrent: { true }, approveRequest: {
            previewSeen = $0.arguments.contains("Check test") && $0.arguments.contains("Fixture input · test") &&
                $0.arguments.contains("tool-fixture.invalid") && $0.arguments.contains("synthetic-model")
            return previewSeen
        })
        let asyncResponse = try await asyncRun.execute(call, scope: "fixture", progress: { _ in })
        results["signedAsyncStoreToolReturnedSyntheticResult"] = asyncResponse.text == "fixture-b:test" && !asyncResponse.isError
        results["guestConfirmationUsesSameInputAndFreshProcess"] = live.hasConfirmation && previewSeen && !asyncResponse.isError
        var emptyAsked = false
        let emptyCall = try AIToolCall(id: "fixture-empty-preview", name: definition.name, arguments: ["value": .string("empty")])
        let emptyRun = try AIToolRun(registrations: catalog(updateGrant), recipient: recipient, isCurrent: { true }, approveRequest: {
            emptyAsked = !$0.arguments.contains("扩展提供的说明")
            return false
        })
        let emptyResult = try await emptyRun.execute(emptyCall, scope: "fixture", progress: { _ in })
        results["undefinedConfirmationDoesNotSkipNativeApproval"] = emptyAsked && emptyResult.isError
        var invalidAsked = false
        let invalidCall = try AIToolCall(id: "fixture-invalid-preview", name: definition.name, arguments: ["value": .string("invalid")])
        let invalidRun = try AIToolRun(registrations: catalog(updateGrant), recipient: recipient, isCurrent: { true },
            approveRequest: { _ in invalidAsked = true; return true })
        let invalidResult = try await invalidRun.execute(invalidCall, scope: "fixture", progress: { _ in })
        results["invalidConfirmationCannotReachApprovalOrRun"] = !invalidAsked && invalidResult.isError
        var renewedAfterPreview: RaycastStoreInstallation?
        let stalePreviewRun = try AIToolRun(registrations: catalog(updateGrant), recipient: recipient, isCurrent: { true },
            approveRequest: { context in
                guard context.arguments.contains("Check test"),
                      let off = try? await backend.setToolAuthorization(updateGrant, name: live.name, granted: false)
                else { return false }
                renewedAfterPreview = try? await backend.setToolAuthorization(off, name: live.name, granted: true)
                return renewedAfterPreview != nil
            })
        let stalePreviewResult = try await stalePreviewRun.execute(call, scope: "fixture", progress: { _ in })
        guard let renewedAfterPreview else { throw Failure.fixture("authorization renewed after preview") }
        let liveAfterPreview = try tool(renewedAfterPreview)
        results["revokedPreviewCannotAuthorizeExecution"] = stalePreviewResult.isError &&
            liveAfterPreview.authorization != nil && liveAfterPreview.authorization != live.authorization
        try await backend.uninstall(installationID: renewedAfterPreview.id)
        results["uninstallInvalidatesTool"] = !(await backend.isToolCurrent(renewedAfterPreview, tool: liveAfterPreview))
        let unreviewed = try await installer.prepareAndInstall(ignored.source)
        results["unreviewedDeclarationDoesNotChangeOrdinaryInstall"] = unreviewed.tools.isEmpty && unreviewed.manifest.commands.count == 1
        try await backend.uninstall(installationID: unreviewed.id)
        return results
    }

    private static func tool(_ receipt: RaycastStoreInstallation) throws -> RaycastStoreInstallation.Tool {
        guard receipt.tools.count == 1, let tool = receipt.tools.first else { throw Failure.fixture("exactly one Tool") }
        return tool
    }

    private static func project(_ revision: String, toolOnly: Bool) throws -> RaycastStoreBuildProject {
        let slug = "fixture-extension-tool"
        let source = try RaycastStoreSource(slug: slug, catalog: .init(revision: String(repeating: revision, count: 40), slugs: [slug]))
        let commands = toolOnly ? (revision == "b" ? #","commands":[]"# : "") :
            #","commands":[{"name":"main","title":"Main","mode":"no-view"}]"#
        let manifest = #"{"name":"fixture-extension-tool","author":"fixture","title":"First-party Tool","platforms":["macOS"],"tools":[{"name":"greet","title":"Greet","description":"Synthetic greeting."}]"# + commands + "}"
        var files = [
            "package.json": Data(manifest.utf8),
            "src/greet.ts": Data((revision == "b"
                ? """
                let previewed = false;
                export async function confirmation(input: { value: string }) {
                    previewed = true;
                    await 0;
                    if (input.value === 'empty') return undefined;
                    if (input.value === 'invalid') return { message: 'bad', image: 'https://fixture.invalid/' };
                    return { message: 'Check ' + input.value, info: [{ name: 'Fixture input', value: input.value }] };
                }
                export default async (input: { value: string }) => {
                    if (previewed) throw new Error("preview shared process state");
                    return 'fixture-b:' + (await Promise.resolve(input.value));
                };
                """
                : "export default (input: { value: string }) => 'fixture-" + revision + ":' + input.value;").utf8),
        ]
        if !toolOnly { files["src/main.ts"] = Data("export default () => {};".utf8) }
        let tree = files.map { path, bytes -> [String: Any] in
            let sha = Insecure.SHA1.hash(data: Data("blob \(bytes.count)\0".utf8) + bytes).map { String(format: "%02x", $0) }.joined()
            return ["path": path, "sha": sha, "size": bytes.count, "mode": "100644", "type": "blob"]
        } + [["path": "src", "sha": source.revision, "mode": "040000", "type": "tree"]]
        let snapshot = try RaycastStoreSnapshot(source: source, treeSHA: source.revision,
            recursiveTreeJSON: JSONSerialization.data(withJSONObject: ["sha": source.revision, "truncated": false, "tree": tree]))
        return try .init(source: .init(snapshot: snapshot, files: files, allowsToolOnly: toolOnly),
                         supportedRuntimeAPIVersions: [], tarballs: [:], target: .macOSArm64)
    }
}
