import Foundation

/// Composes the fixed builder, protected registry and optional signed command runtime.
package final class MacOSStoreBuildInstallationService: RaycastStoreInstallationService, RegistryArtifactVerifier, MacOSRendererInstallPolicyProviding, @unchecked Sendable {
    package var buildTarget: RaycastStoreBuildDependencies.Target { .macOSArm64 }
    private let profile: MacOSBuildProfile
    private let coordinator: MacOSExtensionBuild.Coordinator
    private let ownership: MacOSStoreOwnership
    private let admission = MacOSExtensionRunAdmission()
    private let runtimeSlot = MacOSStoreRuntimeSlot()
    #if KEYLANE_LOCAL_STORE_TEST
    private let trialOwner = UUID()
    #endif
    private let driver: MacOSRestrictedNoViewDriver?
    private let seal: RaycastStoreArtifactSeal
    package let rendererInstallPolicy: MacOSRendererInstallPolicy
    private let policyToolReviews: [MacOSReviewedStoreTool.Review]
    private let manifestIdentity: MacOSReviewedManifestIdentity?
    package init(profile: MacOSBuildProfile, deliver: MacOSNoViewCapabilities.Presenter? = nil,
                 toolReviews: [MacOSReviewedStoreTool.Review] = MacOSReviewedStoreTool.production,
                 rendererInstallPolicy: MacOSRendererInstallPolicy = .legacy,
                 manifestIdentity: MacOSReviewedManifestIdentity? = nil) throws {
        self.profile = profile
        self.rendererInstallPolicy = rendererInstallPolicy
        self.manifestIdentity = manifestIdentity
        let ownership = try profile.acquireStoreOwnership()
        self.ownership = ownership
        let driver = profile.runDriver(ownership: ownership, deliver: deliver)
        self.driver = driver
        self.policyToolReviews = driver == nil ? [] : toolReviews
        let builder = try MacOSSignedBuildService(profile: profile)
        coordinator = try .init(expected: profile.configuration.recipe, service: builder)
        seal = try .init(publicKey: profile.publicKey, recipe: profile.sealRecipe, toolReviews: driver == nil ? [] : toolReviews, priorToolchains: profile.priorToolchains)
    }
    private func seal(for source: RaycastStoreSource) throws -> RaycastStoreArtifactSeal {
        let identity = rendererInstallPolicy.identity(for: source)
        let manifestBinding = manifestIdentity?.source.slug == source.slug ? manifestIdentity : nil
        guard identity != nil || manifestBinding != nil else { return seal }
        let legacy = try profile.sealRecipe
        if identity != nil { guard legacy.buildRecipe != nil else { throw RaycastStoreArtifactSeal.Failure.recipe } }
        let policy = RaycastStoreArtifactSeal.Recipe(identifier: legacy.identifier, runtimeDigest: legacy.runtimeDigest,
            qualifiedAPIVersions: legacy.qualifiedAPIVersions, buildRecipe: legacy.buildRecipe,
            rendererIdentity: identity, manifestIdentity: manifestBinding)
        return try .init(publicKey: profile.publicKey, recipe: policy, toolReviews: policyToolReviews, priorToolchains: profile.priorToolchains)
    }
    package static func acceptsManifestIdentity(source: RaycastStoreSource, manifest: RaycastExtensionManifest,
                                                bytes: Data, binding: MacOSReviewedManifestIdentity?) -> Bool {
        MacOSReviewedManifestIdentity.accepts(source: source, manifest: manifest, bytes: bytes, binding: binding)
    }
    package func qualifiedAPIVersions() async throws -> Set<String> { try profile.verify(); return try profile.sealRecipe.qualifiedAPIVersions }
    func allowsToolOnlySource(_ source: RaycastStoreSource) -> Bool { seal.hasToolReview(for: source) }
    package func build(project: RaycastStoreBuildProject, source: RaycastStoreSource, installationID: UUID) async throws -> RaycastStoreInstallCoordinator.BuiltArtifact {
        try profile.verify()
        let seal = try seal(for: source)
        guard project.rendererIdentity == rendererInstallPolicy.identity(for: source) else { throw RaycastStoreArtifactSeal.Failure.recipe }
        let sealAPIVersions = try profile.sealRecipe.qualifiedAPIVersions
        guard project.source == source, project.target == .macOSArm64,
              project.runtimeAPIVersion.map(sealAPIVersions.contains) ?? true,
              let manifestBytes = project.files.first(where: { $0.path == "package.json" })?.body else { throw MacOSExtensionBuild.Failure.project }
        let toolEntries = try seal.toolEntries(project: project)
        let allowsToolOnly = !toolEntries.isEmpty && (project.runtimeAPIVersion == nil || MacOSReviewedStoreTool.reviewedSDK(for: source) == project.runtimeAPIVersion)
        let declared = try MacOSReviewedRaycastCommand.manifest(
            data: manifestBytes, files: Set(project.files.map(\.path)), source: source, apiVersion: project.runtimeAPIVersion,
            allowsToolOnly: allowsToolOnly)
        guard Self.acceptsManifestIdentity(source: source, manifest: declared, bytes: manifestBytes,
                                           binding: manifestIdentity?.source.slug == source.slug ? manifestIdentity : nil)
        else { throw MacOSExtensionBuild.Failure.project }
        let reviewed = try (allowsToolOnly ? nil : project.runtimeAPIVersion).map {
            try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: $0, manifest: declared, manifestBytes: manifestBytes)
        } ?? []
        let policy = Dictionary(uniqueKeysWithValues: reviewed.map { ($0.commandID, $0.capabilities) })
        let eligible = declared.commands.filter { command in
            let grants = policy[command.id] ?? []
            guard !grants.contains(MacOSNoViewCapabilities.secretPreferences) || profile.preferenceVault != nil else { return false }
            return profile.configuration.runHelperSHA256 == nil ||
                MacOSExtensionRunAdmission.supports(command: command, manifest: declared, capabilities: grants,
                    localEntry: reviewed.first { $0.commandID == command.id && $0.requiresLocalContract })
        }
        guard !eligible.isEmpty || (allowsToolOnly && declared.commands.isEmpty) else { throw RaycastStoreInstaller.Failure.noRunnableCommands }
        let manifest = try declared.selectingStoreEntries(Set(eligible.map(\.entry)), allowsToolOnly: allowsToolOnly)
        let commandGrants = Dictionary(uniqueKeysWithValues: manifest.commands.map { ($0.id, policy[$0.id] ?? []) })
        let capabilities = Set(commandGrants.values.flatMap { $0 })
        let plan = try MacOSReviewedRaycastViewAdapter.installationPlan(project: project, manifest: manifest, commandGrants: commandGrants,
                                                                       toolEntries: toolEntries)
        let artifact: MacOSExtensionBuild.Artifact
        do {
            artifact = try await coordinator.build(plan) { [profile] in try profile.verify(); return true }
        } catch MacOSOwnedHelperProcess.Failure.failed {
            throw RaycastStoreInstaller.Failure.buildFailed
        } catch MacOSExtensionBuild.Failure.response {
            throw RaycastStoreInstaller.Failure.buildFailed
        }
        try Task.checkCancellation()
        let recipe = try profile.sealRecipe
        guard let primaryEntry = manifest.commands.first?.entry ?? toolEntries.first else { throw MacOSExtensionBuild.Failure.project }
        let projectDigest = try StoreRuntimeBridge.projectDigest(entry: primaryEntry,
            files: project.files.map { .init(path: $0.path, body: $0.body) })
        let built: [StoreRuntimeBridge.BuiltCommand] = artifact.commands.map { file in
            .init(receipt: .init(provenance: .init(installation: .init(id: installationID.uuidString, generation: 0),
                entry: file.path, projectDigest: projectDigest, runtimeDigest: recipe.runtimeDigest), artifactDigest: MacOSExtensionBuild.hash(file.body)), artifact: file.body)
        }
        return try seal.issue(source: source, installationID: installationID, project: project, built: built,
                                    capabilities: capabilities, commandCapabilities: commandGrants, buildArtifact: artifact, sign: { [profile] in try profile.sign($0) })
    }
    package func verify(bytes: Data, source: RaycastStoreSource, installationID: UUID) throws -> RaycastStoreTrustedDescription {
        try profile.verify()
        return try verifyArtifact(bytes: bytes, source: source, installationID: installationID)
    }
    func verifyArtifact(bytes: Data, source: RaycastStoreSource, installationID: UUID) throws -> RaycastStoreTrustedDescription {
        try seal(for: source).verify(bytes: bytes, source: source, installationID: installationID)
    }
    package func verifyRegistryAccess() throws { try profile.verify() }
    package func quarantine(installationID: UUID, before generation: UInt64) throws {
        try profile.verify()
        admission.quarantine(installationID: installationID, before: generation)
    }

    package func revoke(installationID: UUID, before generation: UInt64) async throws {
        await runtimeSlot.revokeTool(installation: installationID, before: generation)
        await admission.revoke(installationID: installationID, before: generation)
        try profile.verify()
    }

    func retireRuntimeAndWait() async {
        await runtimeSlot.retireAndWait()
    }

    func revokeTool(installationID: UUID, authorization: UUID) async {
        await runtimeSlot.revokeTool(installation: installationID, authorization: authorization)
    }

    func runTool(_ installation: RaycastStoreInstallation, tool: RaycastStoreInstallation.Tool,
                 call: AIToolCall, registry: RaycastStoreDiskRegistry,
                 approvedPrompt: String? = nil, generate: (@Sendable () async throws -> String)? = nil) async throws -> AIToolResult {
        try await .init(text: runToolPhase(installation, tool: tool, call: call, registry: registry, confirmation: false,
                                          approvedPrompt: approvedPrompt, generate: generate))
    }

    func prepareToolAI(_ installation: RaycastStoreInstallation, tool: RaycastStoreInstallation.Tool,
                       call: AIToolCall, registry: RaycastStoreDiskRegistry) async throws -> String {
        try await runToolPhase(installation, tool: tool, call: call, registry: registry, confirmation: false, probeAI: true)
    }

    func toolConfirmation(_ installation: RaycastStoreInstallation, tool: RaycastStoreInstallation.Tool,
                          call: AIToolCall, registry: RaycastStoreDiskRegistry) async throws -> String? {
        let json = try await runToolPhase(installation, tool: tool, call: call, registry: registry, confirmation: true)
        return try MacOSReviewedStoreTool.confirmationText(json)
    }

    private func runToolPhase(_ installation: RaycastStoreInstallation, tool: RaycastStoreInstallation.Tool,
                              call: AIToolCall, registry: RaycastStoreDiskRegistry, confirmation: Bool,
                              probeAI: Bool = false, approvedPrompt: String? = nil,
                              generate: (@Sendable () async throws -> String)? = nil) async throws -> String {
        guard let driver, let authorization = tool.authorization else { throw AIToolContractError.unavailable }
        let seal = try seal(for: installation.source)
        let text = try await runtimeSlot.run(installation: installation.id, generation: installation.generation, authorization: authorization) { [seal] in
            let (current, reviewed, artifact) = try await registry.toolSnapshot(installationID: installation.id,
                generation: installation.generation, name: tool.name, authorization: authorization)
            try Task.checkCancellation()
            guard let currentTool = current.tools.first(where: { $0.name == tool.name }),
                  currentTool.definition.name == call.name else { throw AIToolContractError.unavailable }
            try currentTool.definition.validate(call.arguments)
            let bytes = try seal.openTool(artifact, installation: current, tool: reviewed)
            let entry = MacOSReviewedExtensionAITools.Entry(installation: current.id, generation: current.generation,
                name: reviewed.declaration.name, artifactDigest: reviewed.digest)
            let generating = approvedPrompt != nil && generate != nil
            guard !confirmation || reviewed.hasConfirmation, reviewed.requiresReviewedAI == (probeAI || generating),
                  (approvedPrompt == nil) == (generate == nil), !probeAI || !generating,
                  !reviewed.requiresReviewedAI || !confirmation else { throw AIToolContractError.unavailable }
            let ai: MacOSReviewedStoreTool.AIInvocation?
            if let approvedPrompt, let generate {
                let answer = try await generate()
                try Task.checkCancellation()
                try await registry.validateToolAuthorization(installationID: current.id, generation: current.generation,
                                                             name: tool.name, authorization: authorization)
                ai = .complete(prompt: approvedPrompt, answer: answer)
            } else { ai = probeAI ? .probe : nil }
            let arguments = try ai?.packet(call.arguments) ?? call.arguments
            let phase: MacOSRestrictedNoViewDriver.ToolPhase? = confirmation ? .confirmation :
                (reviewed.hasConfirmation ? .approvedExecution : nil)
            try Task.checkCancellation()
            let text = try await driver.runToolPhase(bytes: bytes, entry: entry, arguments: arguments, phase: phase)
            try ai?.validateResult(text)
            try Task.checkCancellation()
            try await registry.validateToolAuthorization(installationID: current.id, generation: current.generation,
                                                         name: tool.name, authorization: authorization)
            return text
        }
        try Task.checkCancellation()
        return text
    }

    package func readiness(_ context: RaycastStoreInstallCoordinator.RunContext) async throws -> RaycastStoreLaunchReadiness {
        guard let driver else { return .runtimeUnavailable }
        return try await context.registry.withCurrentRun(context) { _, trusted, snapshot in
            guard MacOSExtensionRunAdmission.supports(commandID: context.commandID, trusted: trusted) else {
                return .capabilityDenied
            }
            do {
                _ = try MacOSExtensionRunAdmission.launchContext(commandID: context.commandID, trusted: trusted, snapshot: snapshot)
            } catch MacOSExtensionRunAdmission.Failure.preferencesRequired {
                return .preferencesRequired
            } catch MacOSExtensionRunAdmission.Failure.unsupportedCommand {
                return .capabilityDenied
            }
            guard driver.canDeliver(capabilities: trusted.capabilities(for: context.commandID)) else { return .capabilityDenied }
            _ = try driver.verifiedHelper()
            return .ready
        }
    }

    package func runCurrent(_ context: RaycastStoreInstallCoordinator.RunContext) async throws {
        try await runRequest(context.request)
    }

    func runRequest(_ context: RaycastStoreInstallCoordinator.LaunchRequest) async throws {
        guard let driver else { throw RaycastStoreInstaller.Failure.launchBlocked }
        let seal = try seal(for: context.installation.source)
        try await runtimeSlot.run(installation: context.installation.id, generation: context.installation.generation) { [admission, profile, seal] in
            try await admission.startRequest(context, profileID: profile.id, seal: seal, driver: driver)
        }
    }

    // Bind the install and verification paths to the same host-owned selection.
    static func storePolicy() throws -> (renderer: MacOSRendererInstallPolicy, manifest: MacOSReviewedManifestIdentity?) {
        #if KEYLANE_LOCAL_STORE_TEST
        let source = MacOSLocalTrialSource.vscode
        let binding = MacOSLocalTrialSource.manifestIdentity
        guard binding.source == source else { throw RaycastStoreArtifactSeal.Failure.identity }
        return (try .react1931(for: source), binding)
        #else
        return (.legacy, nil)
        #endif
    }

    package static func open(id: UUID, application: Bundle, hostIdentifier: String = "org.keylane.launcher",
                             deliver: MacOSNoViewCapabilities.Presenter? = nil,
                             requiresRuntime: Bool = false) async throws -> RaycastStoreInstallCoordinator {
        let profile = try MacOSBuildProfile.open(id: id, application: application, hostIdentifier: hostIdentifier)
        if requiresRuntime, profile.configuration.runHelperSHA256 == nil { throw MacOSBuildProfile.Failure.unavailable }
        let policy = try storePolicy()
        let service = try Self(profile: profile, deliver: deliver, rendererInstallPolicy: policy.renderer,
                               manifestIdentity: policy.manifest)
        let backend = try RaycastStoreInstallCoordinator(root: profile.root, service: service, anchor: profile.anchor,
                                                        requiresExistingRoot: true, preferenceVault: profile.preferenceVault)
        try await backend.migrateSDKQualifications()
        _ = try await backend.recoverPendingPublication()
        try await backend.verifyExistingProtectedRegistry()
        try profile.rememberVerifiedToolchain()
        return backend
    }
}

#if KEYLANE_LOCAL_STORE_TEST
extension MacOSStoreBuildInstallationService {
    func preparePrebuilt(_ source: URL) async throws -> RaycastPrebuiltSession {
        guard let driver else { throw RaycastStoreInstaller.Failure.unavailable }
        return try await RaycastPrebuiltSession.build(source, owner: trialOwner, using: coordinator) { [profile] in
            try profile.verify()
            _ = try driver.verifiedHelper()
        }
    }

    func runPrebuilt(_ session: RaycastPrebuiltSession, command: String) async throws -> String? {
        guard let driver else { throw RaycastStoreInstaller.Failure.unavailable }
        return try await runtimeSlot.run(installation: session.id, generation: 1) { [profile, trialOwner] in
            try profile.verify()
            let source = try session.program(for: command, owner: trialOwner)
            let result = try await driver.runPrebuilt(source: source)
            try session.checkCurrent()
            return result
        }
    }
}
#endif
