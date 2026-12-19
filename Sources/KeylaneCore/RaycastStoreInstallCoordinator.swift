import Foundation

/// Implemented only by the app-owned signed guest and broker composition.
/// The same authority verifies persisted artifacts, admits a fresh run, and
/// revokes previous generations. Catalogue or app UI data cannot select it.
public protocol RaycastStoreInstallationService: RaycastStoreArtifactTrust {
    var buildTarget: RaycastStoreBuildDependencies.Target { get }
    func qualifiedAPIVersions() async throws -> Set<String>
    func build(project: RaycastStoreBuildProject, source: RaycastStoreSource, installationID: UUID) async throws
        -> RaycastStoreInstallCoordinator.BuiltArtifact
    func readiness(_ context: RaycastStoreInstallCoordinator.RunContext) async throws -> RaycastStoreLaunchReadiness
    /// Atomically admit with the live broker's generation and preference/capability
    /// authority, before starting the guest. A prior readiness call is not authority.
    /// A revocation completed before this call must forbid this generation even
    /// when the VM has not yet started; later revocation stops its active session.
    func runCurrent(_ context: RaycastStoreInstallCoordinator.RunContext) async throws
}
extension RaycastStoreInstallationService {
    public var buildTarget: RaycastStoreBuildDependencies.Target { .linuxArm64 }
}

/// Store publication always uses the injected service. Trial source preparation
/// can invoke the explicitly selected package manager before publication.
public actor RaycastStoreInstallCoordinator: RaycastStoreBackend, RaycastStorePreferencePersistence {
    public struct BuiltArtifact: Sendable {
        public let bytes: Data
        public let digest: String
        public let capabilities: Set<String>

        public init(bytes: Data, digest: String, capabilities: Set<String>) {
            self.bytes = bytes
            self.digest = digest
            self.capabilities = capabilities
        }
    }

    struct LaunchRequest: Sendable {
        let installation: RaycastStoreInstallation
        let commandID: String
        let registry: RaycastStoreDiskRegistry
        let arguments: [String: String]
        let input: MacOSReviewedCommandLifecycle.Input
        let expected: RaycastStoreDiskRegistry.LaunchArtifact?
    }

    public struct RunContext: Sendable {
        var request: LaunchRequest {
            .init(installation: installation, commandID: commandID, registry: registry,
                  arguments: arguments, input: input, expected: artifact)
        }
        public let installation: RaycastStoreInstallation
        public let commandID: String
        public let artifact: RaycastStoreDiskRegistry.LaunchArtifact
        let registry: RaycastStoreDiskRegistry
        let arguments: [String: String]
        let input: MacOSReviewedCommandLifecycle.Input

        init(installation: RaycastStoreInstallation, commandID: String, artifact: RaycastStoreDiskRegistry.LaunchArtifact,
             registry: RaycastStoreDiskRegistry, arguments: [String: String] = [:], input: MacOSReviewedCommandLifecycle.Input = .init()) {
            self.installation = installation
            self.commandID = commandID
            self.artifact = artifact
            self.registry = registry
            self.arguments = arguments
            self.input = input
        }
    }

    private let registry: RaycastStoreDiskRegistry
    private let service: any RaycastStoreInstallationService
    private let acquireProject: @Sendable (RaycastStoreSource, Set<String>) async throws -> RaycastStoreBuildProject
    private let validateSource: @Sendable (RaycastStoreSource) throws -> Void
    private var building: Set<String> = []
    private var runtimeRetired = false

    /// Stop execution without changing receipts, permissions or profile ownership.
    package func retireRuntimeAndWait() async {
        runtimeRetired = true
        await (service as? MacOSStoreBuildInstallationService)?.retireRuntimeAndWait()
    }

    public init(root: URL, service: any RaycastStoreInstallationService, anchor: any RaycastStoreRegistryAnchor) throws {
        try self.init(root: root, service: service, anchor: anchor, requiresExistingRoot: false)
    }

    package init(root: URL, service: any RaycastStoreInstallationService, anchor: any RaycastStoreRegistryAnchor,
                 requiresExistingRoot: Bool, preferenceVault: MacOSReviewedPreferenceVault? = nil) throws {
        self.service = service
        registry = try RaycastStoreDiskRegistry(root: root, trust: service, anchor: anchor,
                                              requiresExistingRoot: requiresExistingRoot, preferenceVault: preferenceVault)
        validateSource = { _ in }
        acquireProject = { source, versions in
            let catalog = RaycastPublicCatalog()
            if source == MacOSReviewedDeveloperExamples.source {
                guard service is MacOSStoreBuildInstallationService else { throw RaycastStoreInstaller.Failure.noRunnableCommands }
                return try await catalog.prepareDeveloperExamples(supportedRuntimeAPIVersions: versions)
            }
            let allowsToolOnly = (service as? MacOSStoreBuildInstallationService)?.allowsToolOnlySource(source) == true
            let package: RaycastStoreSourcePackage
            #if KEYLANE_LOCAL_STORE_TEST
            if let alternative = StoreInstallPreparation.current?.alternative {
                guard service.buildTarget == .macOSArm64, !allowsToolOnly else { throw RaycastStoreInstaller.Failure.unsupportedBuild }
                package = try await TrialPackageInstaller.acquire(source, via: alternative, catalog: catalog)
            } else {
                package = try await catalog.prepareSource(source, allowsToolOnly: allowsToolOnly)
            }
            #else
            package = try await catalog.prepareSource(source, allowsToolOnly: allowsToolOnly)
            #endif
            let policy = (service as? any MacOSRendererInstallPolicyProviding)?.rendererInstallPolicy ?? .legacy
            return try await catalog.prepareBuildProject(package, supportedRuntimeAPIVersions: versions, target: service.buildTarget,
                                                         rendererProfile: policy.profile(for: source))
        }
    }

    package init(root: URL, service: any RaycastStoreInstallationService,
         anchor: (any RaycastStoreRegistryAnchor)? = nil, requiresExistingRoot: Bool = false,
         validateSource: @escaping @Sendable (RaycastStoreSource) throws -> Void = { _ in },
         acquireProject: @escaping @Sendable (RaycastStoreSource, Set<String>) async throws -> RaycastStoreBuildProject) throws {
        self.service = service
        registry = try RaycastStoreDiskRegistry(root: root, trust: service, anchor: anchor,
                                              requiresExistingRoot: requiresExistingRoot)
        self.validateSource = validateSource
        self.acquireProject = acquireProject
    }

    package func migrateSDKQualifications() async throws {
        _ = try await registry.migrateSDKQualifications()
    }
    package func verifyExistingProtectedRegistry() async throws {
        try await registry.verifyExistingProtectedRegistry()
    }
    public func recoverPendingPublication() async throws -> RaycastStoreDiskRegistry.PublicationRecovery {
        try await registry.recoverPendingPublication()
    }
    public func recoverInterruptedMutation() async throws { _ = try await registry.recoverPendingPublication() }

    public func prepare(_ source: RaycastStoreSource) async throws -> RaycastStorePreparedArtifact {
        try await prepare(source, replacing: nil)
    }
    package func pendingUpdateSource(replacing expected: RaycastStoreInstallation) async throws -> RaycastStoreSource? {
        guard let source = try await registry.pendingUpdateSource(replacing: expected) else { return nil }
        try validateSource(source)
        return source
    }

    public func prepareUpdate(_ source: RaycastStoreSource, replacing expected: RaycastStoreInstallation) async throws -> RaycastStorePreparedArtifact {
        try await prepare(source, replacing: expected)
    }
    private func prepare(_ source: RaycastStoreSource, replacing expected: RaycastStoreInstallation?) async throws -> RaycastStorePreparedArtifact {
        try validateSource(source)
        let key = source.slug.lowercased()
        guard building.insert(key).inserted else { throw RaycastStoreInstaller.Failure.busy }
        defer { building.remove(key) }
        let before = try await registry.installations().first { $0.source.slug == source.slug }
        let policy = (service as? any MacOSRendererInstallPolicyProviding)?.rendererInstallPolicy ?? .legacy
        // No automatic profile migration or resumption of an old prepared receipt.
        if policy.identity(for: source) != nil {
            guard before == nil, expected == nil, try await registry.initialStage(for: source.slug) == nil else {
                throw RaycastStoreInstaller.Failure.invalidArtifact
            }
        }
        if let expected {
            guard expected.source.slug == source.slug, Self.sameInstallation(before, expected) else { throw RaycastStoreDiskRegistry.Failure.stale }
        } else if before != nil { throw RaycastStoreInstaller.Failure.existingDifferentRevision }
        let versions = try await service.qualifiedAPIVersions()
        let previousStage: RaycastStorePreparedArtifact?
        let previousCandidate: RaycastStorePreparedArtifact?
        if let expected {
            previousStage = nil
            if let recovered = try await registry.recoverUpdateCandidate(for: source, replacing: expected) { return recovered }
            previousCandidate = try await registry.updateCandidate(replacing: expected)
        } else {
            previousCandidate = nil
            previousStage = try await registry.initialStage(for: source.slug)
            if let previousStage, previousStage.source == source {
                #if KEYLANE_LOCAL_STORE_TEST
                if StoreInstallPreparation.current?.alternative == nil { return previousStage }
                #else
                return previousStage
                #endif
            }
        }
        try Task.checkCancellation()
        let project = try await acquireProject(source, versions)
        if let api = project.runtimeAPIVersion, !versions.contains(api) { throw RaycastStoreInstaller.Failure.invalidArtifact }
        try Task.checkCancellation()
        let existing = try await registry.installations().first { $0.source.slug == source.slug }
        guard Self.sameInstallation(before, existing) else { throw RaycastStoreDiskRegistry.Failure.stale }
        let id = existing?.id ?? UUID()
        let built = try await service.build(project: project, source: source, installationID: id)
        try Task.checkCancellation()
        try validateSource(source)
        let current = try await registry.installations().first { $0.source.slug == source.slug }
        guard Self.sameInstallation(before, current) else { throw RaycastStoreDiskRegistry.Failure.stale }
        if let expected {
            return try await registry.replaceUpdateCandidate(previousCandidate, replacing: expected,
                bytes: built.bytes, expectedDigest: built.digest, source: source, grantedCapabilities: built.capabilities)
        }
        // Staging may replace an earlier receipt. Do not abandon a durable write.
        try StoreInstallPreparation.current?.beginPublication()
        if let previousStage {
            return try await registry.replaceInitialStage(previousStage, bytes: built.bytes, expectedDigest: built.digest,
                source: source, grantedCapabilities: built.capabilities, installationID: id)
        }
        return try await registry.prepare(bytes: built.bytes, expectedDigest: built.digest, source: source,
                                          grantedCapabilities: built.capabilities, installationID: id)
    }
    private static func sameInstallation(_ lhs: RaycastStoreInstallation?, _ rhs: RaycastStoreInstallation?) -> Bool {
        switch (lhs,rhs) {
        case (nil,nil): return true
        case (.some(let a), .some(let b)): return a.id == b.id && a.source == b.source && a.generation == b.generation && a.enabled == b.enabled && a.pendingOperation == b.pendingOperation
        default: return false
        }
    }

    public func install(_ artifact: RaycastStorePreparedArtifact) async throws -> RaycastStoreInstallation {
        try Task.checkCancellation()
        return try await registry.activate(artifact)
    }

    public func installations() async throws -> [RaycastStoreInstallation] {
        try await registry.installations()
    }

    public func installation(for slug: String) async throws -> RaycastStoreInstallation? {
        try await installations().first { $0.source.slug == slug }
    }

    /// Implements the UI persistence seam with the same registry authority.
    public func load(installationID: UUID, generation: UInt64) async throws -> RaycastStorePreferenceSnapshot {
        try await registry.load(installationID: installationID, generation: generation)
    }

    public func save(installationID: UUID, generation: UInt64, changes: RaycastStorePreferenceChanges) async throws {
        try await registry.save(installationID: installationID, generation: generation, changes: changes)
    }

    package func setAIRequestAuthorization(_ installation: RaycastStoreInstallation, commandID: String,
                                           connectionID: UUID?, modelSelector: String? = nil) async throws -> RaycastStoreInstallation {
        guard service is MacOSStoreBuildInstallationService else { throw RaycastStoreInstaller.Failure.unavailable }
        return try await registry.setAIRequestAuthorization(installation: installation, commandID: commandID,
                                                            connectionID: connectionID, modelSelector: modelSelector)
    }

    package func isAIRequestCurrent(_ installation: RaycastStoreInstallation, commandID: String,
                                    authorization: RaycastStoreInstallation.AIRequestAuthorization) async -> Bool {
        guard !runtimeRetired else { return false }
        let valid = (try? await registry.validateAIRequestAuthorization(installation: installation, commandID: commandID,
                                                             authorization: authorization)) != nil
        return valid && !runtimeRetired
    }

    package func setToolAuthorization(_ installation: RaycastStoreInstallation, name: String,
                                     granted: Bool) async throws -> RaycastStoreInstallation {
        guard let service = service as? MacOSStoreBuildInstallationService else { throw RaycastStoreInstaller.Failure.unavailable }
        let (receipt, revoked) = try await registry.setToolAuthorization(installationID: installation.id, generation: installation.generation,
                                                                     name: name, granted: granted)
        if let revoked { await service.revokeTool(installationID: installation.id, authorization: revoked) }
        return receipt
    }

    package func isToolCurrent(_ installation: RaycastStoreInstallation, tool: RaycastStoreInstallation.Tool) async -> Bool {
        guard !runtimeRetired, let authorization = tool.authorization else { return false }
        let valid = (try? await registry.validateToolAuthorization(installationID: installation.id, generation: installation.generation,
                                                              name: tool.name, authorization: authorization)) != nil
        return valid && !runtimeRetired
    }

    package func runTool(_ installation: RaycastStoreInstallation, tool: RaycastStoreInstallation.Tool,
                         call: AIToolCall, approvedPrompt: String? = nil,
                         generate: (@Sendable () async throws -> String)? = nil) async throws -> AIToolResult {
        guard !runtimeRetired, let service = service as? MacOSStoreBuildInstallationService else { throw AIToolContractError.unavailable }
        return try await service.runTool(installation, tool: tool, call: call, registry: registry, approvedPrompt: approvedPrompt, generate: generate)
    }

    package func prepareToolAI(_ installation: RaycastStoreInstallation, tool: RaycastStoreInstallation.Tool,
                               call: AIToolCall) async throws -> String {
        guard !runtimeRetired, let service = service as? MacOSStoreBuildInstallationService else { throw AIToolContractError.unavailable }
        return try await service.prepareToolAI(installation, tool: tool, call: call, registry: registry)
    }

    package func toolConfirmation(_ installation: RaycastStoreInstallation, tool: RaycastStoreInstallation.Tool,
                                  call: AIToolCall) async throws -> String? {
        guard !runtimeRetired, let service = service as? MacOSStoreBuildInstallationService else { throw AIToolContractError.unavailable }
        return try await service.toolConfirmation(installation, tool: tool, call: call, registry: registry)
    }

    public func setEnabled(installationID: UUID, enabled: Bool) async throws -> RaycastStoreInstallation {
        let receipt = try await installation(id: installationID)
        return try await registry.setEnabled(installationID: installationID, expectedGeneration: receipt.generation, enabled: enabled)
    }

    func setDefaultOffCommand(_ installation: RaycastStoreInstallation, commandID: String, enabled: Bool) async throws
        -> RaycastStoreInstallation {
        try await registry.setDefaultOffCommand(installation, commandID: commandID, enabled: enabled)
    }

    public func uninstall(installationID: UUID) async throws {
        let receipt = try await installation(id: installationID)
        try await registry.uninstall(installationID: installationID, expectedGeneration: receipt.generation)
    }

    package func isFeedbackSettingsCurrent(_ link: MacOSNoViewCapabilities.FeedbackSettingsLink) async -> Bool {
        guard !runtimeRetired else { return false }
        let valid = await link.isCurrent(in: registry)
        return valid && !runtimeRetired
    }

    public func launchReadiness(installationID: UUID, commandID: String) async throws -> RaycastStoreLaunchReadiness {
        guard !runtimeRetired else { return .runtimeUnavailable }
        do {
            let context = try await runContext(installationID: installationID, commandID: commandID)
            let readiness = try await service.readiness(context)
            return runtimeRetired ? .runtimeUnavailable : readiness
        } catch RaycastStoreDiskRegistry.Failure.inactive {
            return .runtimeUnavailable
        }
    }

    public func launch(installationID: UUID, commandID: String) async throws {
        guard !runtimeRetired else { throw MacOSExtensionRunAdmission.Failure.retired }
        let context = try await runContext(installationID: installationID, commandID: commandID)
        try Task.checkCancellation()
        guard !runtimeRetired else { throw MacOSExtensionRunAdmission.Failure.retired }
        try await service.runCurrent(context)
    }

    /// Invoke the generation represented by the Launcher declaration. An update
    /// must never turn a shortcut for an old declaration into a different run.
    package func launch(_ installation: RaycastStoreInstallation, commandID: String, arguments: [String: String] = [:],
                        input: MacOSReviewedCommandLifecycle.Input = .init()) async throws {
        guard !runtimeRetired else { throw MacOSExtensionRunAdmission.Failure.retired }
        // The native runner can select the signed bytes and admit the lease in
        // one anchored transaction. Other services still receive a validated artifact.
        if let native = service as? MacOSStoreBuildInstallationService {
            try Task.checkCancellation()
            return try await native.runRequest(.init(installation: installation, commandID: commandID,
                registry: registry, arguments: arguments, input: input, expected: nil))
        }
        let artifact = try await registry.validate(installationID: installation.id, generation: installation.generation,
                                                   commandID: commandID, capabilities: [])
        try Task.checkCancellation()
        guard !runtimeRetired else { throw MacOSExtensionRunAdmission.Failure.retired }
        try await service.runCurrent(.init(installation: installation, commandID: commandID, artifact: artifact, registry: registry, arguments: arguments, input: input))
    }

    private func installation(id: UUID) async throws -> RaycastStoreInstallation {
        guard let value = try await installations().first(where: { $0.id == id }) else {
            throw RaycastStoreDiskRegistry.Failure.missing
        }
        return value
    }

    private func runContext(installationID: UUID, commandID: String) async throws -> RunContext {
        let receipt = try await installation(id: installationID)
        // This verifies the artifact and command; the actual capability lease is
        // minted only in runCurrent by the same authority that handles revoke.
        let artifact = try await registry.validate(installationID: installationID, generation: receipt.generation,
                                                   commandID: commandID, capabilities: [])
        return .init(installation: receipt, commandID: commandID, artifact: artifact, registry: registry)
    }
}

#if KEYLANE_LOCAL_STORE_TEST
extension RaycastStoreInstallCoordinator {
    package func preparePrebuilt(_ source: URL) async throws -> RaycastPrebuiltSession {
        guard !runtimeRetired, let service = service as? MacOSStoreBuildInstallationService else {
            throw RaycastStoreInstaller.Failure.unavailable
        }
        let session = try await service.preparePrebuilt(source)
        guard !runtimeRetired else { session.revoke(); throw MacOSExtensionRunAdmission.Failure.retired }
        return session
    }

    package func runPrebuilt(_ session: RaycastPrebuiltSession, command: String) async throws -> String? {
        guard !runtimeRetired, let service = service as? MacOSStoreBuildInstallationService else {
            throw RaycastStoreInstaller.Failure.unavailable
        }
        let message = try await service.runPrebuilt(session, command: command)
        guard !runtimeRetired else { throw MacOSExtensionRunAdmission.Failure.retired }
        return message
    }
}
#endif
