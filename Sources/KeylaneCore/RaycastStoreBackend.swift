import Foundation

/// Production integration boundary. Catalogue membership does not authorize a host
/// process or imply that an extension can run. Implementations must use the sealed
/// isolated builder/runtime and the shared installation-generation owner.
public protocol RaycastStoreBackend: Sendable {
    /// Acquire exactly the pinned source, resolve dependencies without host lifecycle
    /// scripts, build inside the isolated guest, and validate the resulting package.
    /// Return a handle only after signature/integrity/manifest validation succeeds.
    func prepare(_ source: RaycastStoreSource) async throws -> RaycastStorePreparedArtifact
    func prepareUpdate(_ source: RaycastStoreSource, replacing expected: RaycastStoreInstallation) async throws -> RaycastStorePreparedArtifact

    /// Consume a backend-owned immutable artifact handle. Recheck its integrity and
    /// generation at commit, then atomically persist the installation receipt. Never
    /// accept a caller path, self-reported digest or handle from another backend.
    func install(_ artifact: RaycastStorePreparedArtifact) async throws -> RaycastStoreInstallation

    /// Resolve the installed manifest, required preferences and granted capabilities,
    /// reject disabled/stale installations, then run only through the isolated helper.
    /// Must check persisted required preferences, current capabilities, runtime
    /// availability and installation generation. UI readiness is not authority:
    /// launch must repeat the checks atomically at dispatch.
    func launchReadiness(installationID: UUID, commandID: String) async throws -> RaycastStoreLaunchReadiness
    func launch(installationID: UUID, commandID: String) async throws
    func setEnabled(installationID: UUID, enabled: Bool) async throws -> RaycastStoreInstallation
    /// Read the authoritative persisted receipt after restart or an ambiguous mutation.
    func installations() async throws -> [RaycastStoreInstallation]
    func installation(for slug: String) async throws -> RaycastStoreInstallation?
    func recoverInterruptedMutation() async throws
    /// Revoke sessions first; confirm helper termination before removing owned files.
    func uninstall(installationID: UUID) async throws
}

/// An opaque backend receipt, not a path supplied by a catalogue entry. The production
/// verified-artifact factory belongs in KeylaneCore alongside its signature verifier;
/// UI/catalogue code cannot manufacture one from an arbitrary download.
public struct RaycastStorePreparedArtifact: Sendable {
    public let id: UUID
    public let source: RaycastStoreSource
    public let contentDigest: String
    init(id: UUID, source: RaycastStoreSource, contentDigest: String) {
        self.id = id
        self.source = source
        self.contentDigest = contentDigest
    }
}

public struct RaycastStoreInstallation: Sendable {
    package struct Tool: Sendable {
        package let name: String
        package let title: String
        package let definition: AIToolDefinition
        package let authorization: UUID?
        package let hasConfirmation: Bool
        package let requiresReviewedAI: Bool
    }
    package struct AIRequestAuthorization: Codable, Equatable, Sendable {
        package let connectionID: UUID
        let revision: UUID
        // Absent in existing receipts. Never infer an alias from provider IDs.
        package let modelSelector: String?

        init(connectionID: UUID, revision: UUID, modelSelector: String? = nil) {
            self.connectionID = connectionID
            self.revision = revision
            self.modelSelector = modelSelector
        }
    }
    public let id: UUID
    public let source: RaycastStoreSource
    public let generation: UInt64
    public let manifest: RaycastExtensionManifest
    public let enabled: Bool
    public let pendingOperation: Bool
    package let tools: [Tool]
    package let enabledDefaultOffCommands: Set<String>

    package func allowsCommand(_ command: RaycastExtensionManifest.Command) -> Bool {
        enabled && (!command.disabledByDefault ||
            (MacOSReviewedDefaultOffCommand.permitsOptIn(command, source: source) && enabledDefaultOffCommands.contains(command.id)))
    }

    package func canOptIn(_ command: RaycastExtensionManifest.Command) -> Bool {
        MacOSReviewedDefaultOffCommand.permitsOptIn(command, source: source)
    }
    private let localArguments: [String: MacOSReviewedRaycastCommand.Entry]
    package func argumentEntry(_ id: String) -> MacOSReviewedRaycastCommand.Entry? {
        if let reviewed = MacOSReviewedRaycastCommand.entry(forCommandID: id) { return reviewed }
        guard let entry = localArguments[id], entry.promptsForLocalText, entry.slug == source.slug, entry.revision == source.revision else { return nil }
        return entry
    }
    package let reviewedAICommands: Set<String>
    package let aiRequestAuthorizations: [String: AIRequestAuthorization]
    init(id: UUID, source: RaycastStoreSource, generation: UInt64,
         manifest: RaycastExtensionManifest, enabled: Bool, pendingOperation: Bool = false, tools: [Tool] = [],
         localArguments: [String: MacOSReviewedRaycastCommand.Entry] = [:],
         reviewedAICommands: Set<String> = [], aiRequestAuthorizations: [String: AIRequestAuthorization] = [:],
         enabledDefaultOffCommands: Set<String> = []) {
        self.id = id
        self.source = source
        self.generation = generation
        self.manifest = manifest
        self.enabled = enabled
        self.pendingOperation = pendingOperation
        self.tools = tools
        self.enabledDefaultOffCommands = enabledDefaultOffCommands
        self.localArguments = localArguments
        self.reviewedAICommands = reviewedAICommands
        self.aiRequestAuthorizations = aiRequestAuthorizations
    }
}

/// This build deliberately does not turn the preview's bundled sample copier into a
/// production installer. Keeping this explicit prevents successful browsing from
/// being reported as installation or an unknown extension from being called incompatible.
public enum RaycastStoreBackendAvailability: Equatable, Sendable {
    case unavailable(reason: String)
    case ready

    public static let current: Self = .unavailable(
        reason: "安装服务尚未接入：目录可浏览，扩展兼容性尚未验证。")
}

public enum RaycastStoreLaunchReadiness: Equatable, Sendable {
    case ready, preferencesRequired, capabilityDenied, runtimeUnavailable
}

extension RaycastStoreBackend {
    public func recoverInterruptedMutation() async throws {}
    public func prepareUpdate(_ source: RaycastStoreSource, replacing expected: RaycastStoreInstallation) async throws -> RaycastStorePreparedArtifact {
        throw RaycastStoreInstaller.Failure.unavailable
    }
    /// Fail closed until a production backend implements the required gates.
    public func launchReadiness(installationID: UUID, commandID: String) async throws -> RaycastStoreLaunchReadiness {
        .runtimeUnavailable
    }
    public func installations() async throws -> [RaycastStoreInstallation] {
        throw RaycastStoreInstaller.Failure.unavailable
    }
}
