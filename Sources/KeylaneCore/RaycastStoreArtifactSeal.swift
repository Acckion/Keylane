import CryptoKit
import Foundation
import KeylaneBootstrapWire

/// Durable artifact provenance. The registry can contain receipts and signatures
/// but never signing credentials. The trust anchor must be app-owned and loaded
/// separately; neither disk metadata nor guest output may name a trusted key.
public struct RaycastStoreArtifactSeal: Sendable {
    public struct Recipe: Equatable, Sendable {
        var toolchainID: String {
            MacOSExtensionBuild.hash(Data((identifier + "/" + runtimeDigest).utf8))
        }
        public let identifier: String
        public let runtimeDigest: String
        public let qualifiedAPIVersions: Set<String>
        public let buildRecipe: MacOSExtensionBuild.Recipe?
        package let rendererIdentity: RendererReceiptIdentity?
        package let manifestIdentity: MacOSReviewedManifestIdentity?

        public init(identifier: String, runtimeDigest: String, qualifiedAPIVersions: Set<String>, buildRecipe: MacOSExtensionBuild.Recipe? = nil) {
            self.identifier = identifier
            self.runtimeDigest = runtimeDigest
            self.qualifiedAPIVersions = qualifiedAPIVersions
            self.buildRecipe = buildRecipe
            self.rendererIdentity = nil
            self.manifestIdentity = nil
        }

        package init(identifier: String, runtimeDigest: String, qualifiedAPIVersions: Set<String>,
                     buildRecipe: MacOSExtensionBuild.Recipe, rendererIdentity: RendererReceiptIdentity) {
            self.identifier = identifier
            self.runtimeDigest = runtimeDigest
            self.qualifiedAPIVersions = qualifiedAPIVersions
            self.buildRecipe = buildRecipe
            self.rendererIdentity = rendererIdentity
            self.manifestIdentity = nil
        }

        package init(identifier: String, runtimeDigest: String, qualifiedAPIVersions: Set<String>,
                     buildRecipe: MacOSExtensionBuild.Recipe?, rendererIdentity: RendererReceiptIdentity?,
                     manifestIdentity: MacOSReviewedManifestIdentity?) {
            self.identifier = identifier; self.runtimeDigest = runtimeDigest
            self.qualifiedAPIVersions = qualifiedAPIVersions; self.buildRecipe = buildRecipe
            self.rendererIdentity = rendererIdentity; self.manifestIdentity = manifestIdentity
        }
    }
    public struct RunArtifact: Sendable {
        public let receipt: StoreRuntimeBridge.Receipt
        public let bytes: Data
        public let resources: [MacOSExtensionBuild.File]
    }
    public enum Failure: Error, Equatable {
        case limit, malformed, untrusted, identity, recipe, command, integrity, generation
    }

    private struct Envelope: Codable {
        let schema: Int
        let payload: Data
        let signature: Data
    }
    private struct Payload: Codable {
        let slug: String
        let revision: String
        let installationID: UUID
        let recipeID: String
        let runtimeDigest: String
        let apiVersion: String?
        let manifest: Data
        let manifestFiles: [String]
        let capabilities: [String]
        let commandCapabilities: [String: [String]]?
        let commands: [Unit]
        let tools: [Unit]?
        let build: BuildContent?
        let rendererIdentity: RendererReceiptIdentity?
    }
    private struct BuildContent: Codable {
        let inventory: MacOSExtensionBuild.Inventory
        let resources: [MacOSExtensionBuild.File]
    }
    private struct Unit: Codable {
        let receipt: StoreRuntimeBridge.Receipt
        let bytes: Data
    }

    private static let limit = 32 * 1024 * 1024
    private static let scopedSignatureDomain = Data("keylane-store-command-grants-v3\0".utf8)
    private static let rendererSignatureDomain = Data("keylane-store-renderer-profile-v4\0".utf8)
    private let publicKey: P256.Signing.PublicKey
    private let recipe: Recipe
    private let priorToolchains: Set<String>
    private let toolReviews: [MacOSReviewedStoreTool.Review]

    public init(publicKey: P256.Signing.PublicKey, recipe: Recipe) throws {
        try self.init(publicKey: publicKey, recipe: recipe, toolReviews: MacOSReviewedStoreTool.production)
    }

    package init(publicKey: P256.Signing.PublicKey, recipe: Recipe, toolReviews: [MacOSReviewedStoreTool.Review],
                 priorToolchains: Set<String> = []) throws {
        self.priorToolchains = priorToolchains
        guard Self.safeToken(recipe.identifier), Self.digestFormat(recipe.runtimeDigest),
              recipe.qualifiedAPIVersions.count <= 128,
              Set(toolReviews.map { $0.source.slug + "/" + $0.source.revision }).count == toolReviews.count,
              recipe.qualifiedAPIVersions.allSatisfy(Self.safeToken) else { throw Failure.recipe }
        self.publicKey = publicKey
        self.recipe = recipe
        self.toolReviews = toolReviews
        guard recipe.rendererIdentity.map(\.isSupported) ?? true,
              recipe.rendererIdentity == nil || recipe.buildRecipe != nil else { throw Failure.recipe }
        try recipe.buildRecipe?.validate()
    }

    func hasToolReview(for source: RaycastStoreSource) -> Bool { toolReviews.contains { $0.source == source } }

    func toolEntries(project: RaycastStoreBuildProject) throws -> [String] {
        guard let review = toolReviews.first(where: { $0.source == project.source }) else { return [] }
        guard recipe.buildRecipe != nil, project.target == .macOSArm64, project.runtimeAPIVersion == review.sdkVersion,
              let manifest = project.files.first(where: { $0.path == "package.json" })?.body,
              let entry = review.entries.keys.sorted().first,
              try StoreRuntimeBridge.projectDigest(entry: entry, files: project.files.map {
                  .init(path: $0.path, body: $0.body)
              }) == review.projectDigest else { throw Failure.integrity }
        return try MacOSReviewedStoreTool.declared(manifest: manifest, files: Set(project.files.map(\.path)), review: review).map { $0.1 }
    }

    /// The verified resources, actual project and bridge receipts are joined here;
    /// raw guest bytes cannot self-attest source, recipe or required capabilities.
    public func issue(source: RaycastStoreSource, installationID: UUID, project: RaycastStoreBuildProject,
               built: [StoreRuntimeBridge.BuiltCommand], capabilities: Set<String>,
               commandCapabilities: [String: Set<String>]? = nil,
               buildArtifact: MacOSExtensionBuild.Artifact? = nil,
               sign: (Data) throws -> P256.Signing.ECDSASignature) throws -> RaycastStoreInstallCoordinator.BuiltArtifact {
        guard project.source == source else { throw Failure.identity }
        guard project.rendererIdentity == recipe.rendererIdentity,
              recipe.rendererIdentity == nil || commandCapabilities != nil else { throw Failure.recipe }
        let files = project.files.map { StoreRuntimeBridge.File(path: $0.path, body: $0.body) }
        guard let manifestData = project.files.first(where: { $0.path == "package.json" })?.body else {
            throw Failure.malformed
        }
        let manifestFiles = project.files.map(\.path).filter { $0.hasPrefix("src/") || $0.hasPrefix("assets/") }
        let toolPaths = Set(try toolEntries(project: project))
        guard toolPaths.isEmpty || commandCapabilities != nil else { throw Failure.recipe }
        let allowsToolOnly = !toolPaths.isEmpty && (project.runtimeAPIVersion == nil || MacOSReviewedStoreTool.reviewedSDK(for: source) == project.runtimeAPIVersion)
        let commandUnits = built.filter { !toolPaths.contains($0.receipt.provenance.entry) }
        let toolUnits = built.filter { toolPaths.contains($0.receipt.provenance.entry) }
        let declared = try manifest(manifestData, files: Set(manifestFiles), source: source, apiVersion: project.runtimeAPIVersion,
                                    allowsToolOnly: allowsToolOnly)
        let manifest = try commandCapabilities == nil ? declared : declared.selectingStoreEntries(
            Set(commandUnits.map(\.receipt.provenance.entry)), allowsToolOnly: allowsToolOnly)
        guard MacOSReviewedManifestIdentity.accepts(source: source, manifest: manifest, bytes: manifestData, binding: recipe.manifestIdentity),
              RaycastPublicCatalog.declaresMacOS(manifest.platforms) else { throw Failure.identity }
        guard (1...256).contains(built.count), commandUnits.count == manifest.commands.count,
              built.reduce(0, { $0 + min(Self.limit, $1.artifact.count) }) <= 12 * 1024 * 1024 else { throw Failure.limit }
        let entries = Set(manifest.commands.map(\.entry))
        guard Set(commandUnits.map { $0.receipt.provenance.entry }) == entries,
              Set(toolUnits.map { $0.receipt.provenance.entry }) == toolPaths, toolUnits.count == toolPaths.count,
              entries.isDisjoint(with: toolPaths) else { throw Failure.command }
        guard let entry = manifest.commands.first?.entry ?? toolPaths.sorted().first else { throw Failure.command }
        // Envelope encoding is independent of the command entry; hash the project
        // once, not once per command.
        let projectDigest = try StoreRuntimeBridge.projectDigest(entry: entry, files: files)
        guard built.allSatisfy({ $0.receipt.provenance.projectDigest == projectDigest }) else { throw Failure.integrity }
        let content: BuildContent?
        if let expectedRecipe = recipe.buildRecipe {
            guard project.target == .macOSArm64, let artifact = buildArtifact else { throw Failure.recipe }
            let plan = if let commandCapabilities {
                try MacOSReviewedRaycastViewAdapter.installationPlan(project: project, manifest: manifest, commandGrants: commandCapabilities,
                                                                     toolEntries: toolPaths.sorted())
            } else {
                try MacOSExtensionBuild.Plan(files: project.files.map { .init(path: $0.path, body: $0.body) }, entries: manifest.commands.map(\.entry))
            }
            let outputs: [MacOSExtensionBuild.File] = Self.units(built).map { .init(path: $0.receipt.provenance.entry, body: $0.bytes) }
            guard artifact.inventory.projectDigest == (try plan.digest), artifact.inventory.recipeDigest == (try expectedRecipe.digest),
                  artifact.commands == outputs else { throw Failure.integrity }
            content = .init(inventory: artifact.inventory, resources: artifact.resources)
        } else {
            guard buildArtifact == nil else { throw Failure.recipe }; content = nil
        }
        let payload = Payload(slug: source.slug, revision: source.revision, installationID: installationID,
                              recipeID: recipe.identifier, runtimeDigest: recipe.runtimeDigest,
                              apiVersion: project.runtimeAPIVersion, manifest: manifestData,
                              manifestFiles: manifestFiles.sorted(), capabilities: capabilities.sorted(),
                              commandCapabilities: commandCapabilities?.mapValues { $0.sorted() },
                              commands: Self.units(commandUnits), tools: toolUnits.isEmpty ? nil : Self.units(toolUnits), build: content,
                              rendererIdentity: recipe.rendererIdentity)
        _ = try checkedManifest(payload, source: source, installationID: installationID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let body = try encoder.encode(payload)
        guard body.count <= 20 * 1024 * 1024 else { throw Failure.limit }
        let scoped = commandCapabilities != nil
        let signed = recipe.rendererIdentity != nil ? Self.rendererSignatureDomain + body : (scoped ? Self.scopedSignatureDomain + body : body)
        let signature = try sign(signed)
        guard publicKey.isValidSignature(signature, for: signed) else { throw Failure.untrusted }
        let schema = recipe.rendererIdentity != nil ? 4 : (scoped ? 3 : (recipe.buildRecipe == nil ? 1 : 2))
        let bytes = try encoder.encode(Envelope(schema: schema, payload: body, signature: signature.rawRepresentation))
        guard bytes.count <= Self.limit else { throw Failure.limit }
        return .init(bytes: bytes, digest: Self.hex(bytes), capabilities: capabilities)
    }

    public func verify(bytes: Data, source: RaycastStoreSource, installationID: UUID) throws -> RaycastStoreTrustedDescription {
        let payload = try read(bytes)
        let manifest = try checkedManifest(payload, source: source, installationID: installationID)
        // Reconstruct from the checked, selected manifest only. Never persist or trust a caller's local command contracts.
        var localArguments: [String: MacOSReviewedRaycastCommand.Entry] = [:]
        #if KEYLANE_LOCAL_STORE_TEST
        if recipe.buildRecipe != nil, let version = payload.apiVersion, !manifest.commands.isEmpty,
           MacOSReviewedRaycastCommand.commands(for: source).isEmpty {
            for entry in try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: version, manifest: manifest, manifestBytes: payload.manifest)
                where entry.requiresLocalContract {
                localArguments[entry.commandID] = entry
            }
        }
        #endif
        return .init(extensionID: payload.slug, manifest: manifest, requiredCapabilities: Set(payload.capabilities),
                     localArguments: localArguments,
                     commandCapabilities: payload.commandCapabilities?.mapValues { Set($0) }, tools: try checkedTools(payload, source: source))
    }

    private static func units(_ built: [StoreRuntimeBridge.BuiltCommand]) -> [Unit] {
        built.sorted { $0.receipt.provenance.entry < $1.receipt.provenance.entry }.map { .init(receipt: $0.receipt, bytes: $0.artifact) }
    }

    func openTool(_ artifact: RaycastStoreDiskRegistry.LaunchArtifact, installation: RaycastStoreInstallation,
                  tool: MacOSReviewedStoreTool.Tool) throws -> Data {
        guard installation.enabled, installation.generation > 0, artifact.source == installation.source,
              Self.hex(artifact.bytes) == artifact.digest else { throw Failure.integrity }
        let payload = try read(artifact.bytes)
        _ = try checkedManifest(payload, source: artifact.source, installationID: installation.id)
        guard let unit = payload.tools?.first(where: {
            $0.receipt.provenance.entry == tool.path && $0.receipt.artifactDigest == tool.digest
        }) else { throw Failure.command }
        return unit.bytes
    }

    private func checkedTools(_ payload: Payload, source: RaycastStoreSource) throws -> [MacOSReviewedStoreTool.Tool] {
        guard let tools = payload.tools else { return [] }
        guard let review = toolReviews.first(where: { $0.source == source }), recipe.buildRecipe != nil, review.sdkVersion == payload.apiVersion,
              payload.commandCapabilities != nil, !tools.isEmpty, tools.count == review.entries.count,
              Set(tools.map(\.receipt.provenance.entry)) == Set(review.entries.keys) else { throw Failure.recipe }
        return try MacOSReviewedStoreTool.declared(manifest: payload.manifest, files: Set(payload.manifestFiles), review: review)
            .map { declaration, path, parameters in
                guard let unit = tools.first(where: { $0.receipt.provenance.entry == path }),
                      unit.receipt.provenance.installation.id == payload.installationID.uuidString,
                      unit.receipt.provenance.installation.generation == 0,
                      unit.receipt.provenance.runtimeDigest == payload.runtimeDigest,
                      unit.receipt.provenance.projectDigest == review.projectDigest, (1...256 * 1024).contains(unit.bytes.count),
                      Self.hex(unit.bytes) == unit.receipt.artifactDigest else { throw Failure.integrity }
                return .init(declaration: declaration, path: path, parameters: parameters, digest: unit.receipt.artifactDigest,
                             hasConfirmation: review.confirmationEntries.contains(path), requiresReviewedAI: review.exposesAI)
            }
    }

    public func open(_ artifact: RaycastStoreDiskRegistry.LaunchArtifact, installation: RaycastStoreInstallation,
              commandID: String) throws -> RunArtifact {
        guard artifact.source == installation.source, Self.hex(artifact.bytes) == artifact.digest else { throw Failure.integrity }
        guard installation.enabled, installation.generation > 0 else { throw Failure.generation }
        let payload = try read(artifact.bytes)
        let manifest = try checkedManifest(payload, source: artifact.source, installationID: installation.id)
        guard let entry = manifest.commands.first(where: { $0.id == commandID })?.entry,
              let unit = payload.commands.first(where: { $0.receipt.provenance.entry == entry }) else { throw Failure.command }
        // This is extraction only; the active broker independently revalidates the
        // current generation and revocation watermark at actual admission.
        return .init(receipt: unit.receipt, bytes: unit.bytes, resources: payload.build?.resources ?? [])
    }

    func legacyRuntimeHint(_ bytes: Data) throws -> String {
        let payload = try read(bytes)
        guard payload.recipeID == recipe.identifier, Self.digestFormat(payload.runtimeDigest) else { throw Failure.recipe }
        return payload.runtimeDigest
    }

    private func read(_ bytes: Data) throws -> Payload {
        guard !bytes.isEmpty, bytes.count <= Self.limit else { throw Failure.limit }
        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(Envelope.self, from: bytes),
              envelope.schema == 4 || envelope.schema == 3 || envelope.schema == (recipe.buildRecipe == nil ? 1 : 2),
              envelope.signature.count == 64, !envelope.payload.isEmpty, envelope.payload.count <= 20 * 1024 * 1024,
              let signature = try? P256.Signing.ECDSASignature(rawRepresentation: envelope.signature)
        else { throw Failure.malformed }
        let scoped = envelope.schema == 3 || envelope.schema == 4
        let signed = envelope.schema == 4 ? Self.rendererSignatureDomain + envelope.payload : (scoped ? Self.scopedSignatureDomain + envelope.payload : envelope.payload)
        guard publicKey.isValidSignature(signature, for: signed) else { throw Failure.untrusted }
        let payload = try decoder.decode(Payload.self, from: envelope.payload)
        guard (payload.commandCapabilities != nil) == scoped,
              (payload.rendererIdentity != nil) == (envelope.schema == 4) else { throw Failure.malformed }
        return payload
    }

    private func checkedManifest(_ payload: Payload, source: RaycastStoreSource,
                                 installationID: UUID) throws -> RaycastExtensionManifest {
        guard payload.slug == source.slug, payload.revision == source.revision,
              payload.installationID == installationID else { throw Failure.identity }
        // Historical versions apply only to signed reads. Renderer, grants,
        // SDK admission and the actual executable are checked against today's app.
        let expectedBuild: String?
        if payload.recipeID == recipe.identifier && payload.runtimeDigest == recipe.runtimeDigest {
            expectedBuild = try recipe.buildRecipe?.digest
        } else {
            guard recipe.buildRecipe != nil, let digest = payload.build?.inventory.recipeDigest,
                  Self.digestFormat(digest), payload.recipeID == "macos-build-v1-" + digest,
                  Self.digestFormat(payload.runtimeDigest),
                  priorToolchains.contains(Recipe(identifier: payload.recipeID, runtimeDigest: payload.runtimeDigest,
                                                  qualifiedAPIVersions: []).toolchainID) else { throw Failure.recipe }
            expectedBuild = digest
        }
        guard payload.rendererIdentity == recipe.rendererIdentity,
              payload.apiVersion.map(recipe.qualifiedAPIVersions.contains) ?? true else { throw Failure.recipe }
        guard payload.manifestFiles.count <= 2_048, Set(payload.manifestFiles).count == payload.manifestFiles.count,
              payload.capabilities.count <= ExtensionCapabilityWire.maximumCount, Set(payload.capabilities).count == payload.capabilities.count,
              payload.capabilities.allSatisfy(Self.safeToken),
              payload.commands.count <= 256, (payload.tools?.count ?? 0) <= 16,
              (1...256).contains(payload.commands.count + (payload.tools?.count ?? 0)) else { throw Failure.limit }
        let tools = try checkedTools(payload, source: source)
        let allowsToolOnly = !tools.isEmpty && (payload.apiVersion == nil || MacOSReviewedStoreTool.reviewedSDK(for: source) == payload.apiVersion)
        let sealedEntries = Set(payload.commands.map(\.receipt.provenance.entry))
        let declared = try manifest(payload.manifest, files: Set(payload.manifestFiles), source: source, apiVersion: payload.apiVersion,
                                    sealedEntries: payload.commandCapabilities == nil ? sealedEntries : nil,
                                    allowsToolOnly: allowsToolOnly)
        let manifest = try payload.commandCapabilities == nil ? declared :
            declared.selectingStoreEntries(sealedEntries, allowsToolOnly: allowsToolOnly)
        guard MacOSReviewedManifestIdentity.accepts(source: source, manifest: manifest, bytes: payload.manifest, binding: recipe.manifestIdentity),
              RaycastPublicCatalog.declaresMacOS(manifest.platforms) else { throw Failure.identity }
        // A signed per-command table must account for every installed command, with no widening or orphaned grants.
        let aggregate = Set(payload.capabilities)
        if let scoped = payload.commandCapabilities {
            guard Set(scoped.keys) == Set(manifest.commands.map(\.id)),
                  scoped.values.allSatisfy({ $0.count <= ExtensionCapabilityWire.maximumCount && Set($0).count == $0.count }),
                  Set(scoped.values.flatMap { $0 }) == aggregate else { throw Failure.command }
        }
        if let version = payload.apiVersion, allowsToolOnly {
            guard MacOSReviewedStoreTool.reviewedSDK(for: source) == version, manifest.commands.isEmpty else { throw Failure.recipe }
        } else if recipe.buildRecipe != nil, let version = payload.apiVersion {
            let reviewed = try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: version, manifest: declared, manifestBytes: payload.manifest)
            if let scoped = payload.commandCapabilities {
                let ceilings = Dictionary(uniqueKeysWithValues: reviewed.map { ($0.commandID, $0.capabilities) })
                guard scoped.allSatisfy({ id, grants in ceilings[id].map { Set(grants).isSubset(of: $0) } == true })
                else { throw Failure.recipe }
            } else {
                guard manifest.commands.allSatisfy({ command in
                    reviewed.first(where: { $0.commandID == command.id }).map { aggregate.isSubset(of: $0.capabilities) } == true
                }) else { throw Failure.recipe }
            }
        }
        let expected = Set(manifest.commands.map(\.entry))
        var entries = Set<String>()
        for unit in payload.commands {
            let provenance = unit.receipt.provenance
            guard expected.contains(provenance.entry), entries.insert(provenance.entry).inserted else { throw Failure.command }
            guard provenance.installation.id == installationID.uuidString, provenance.installation.generation == 0 else {
                throw Failure.generation
            }
            guard provenance.runtimeDigest == payload.runtimeDigest, Self.digestFormat(provenance.projectDigest),
                  !unit.bytes.isEmpty, unit.bytes.count <= 4 * 1024 * 1024,
                  Self.hex(unit.bytes) == unit.receipt.artifactDigest else { throw Failure.integrity }
        }
        guard expected == entries else { throw Failure.command }
        guard expected.isDisjoint(with: tools.map(\.path)) else { throw Failure.command }
        if let expectedBuild {
            guard let content = payload.build, content.inventory.recipeDigest == expectedBuild else { throw Failure.recipe }
            try MacOSExtensionBuild.verifyInventory(content.inventory,
                commands: (payload.commands + (payload.tools ?? [])).sorted { $0.receipt.provenance.entry < $1.receipt.provenance.entry }
                    .map { .init(path: $0.receipt.provenance.entry, body: $0.bytes) }, resources: content.resources)
            guard manifestFilesContainResources(payload) else { throw Failure.integrity }
        } else if payload.build != nil { throw Failure.recipe }
        return manifest
    }
    private func manifest(_ data: Data, files: Set<String>, source: RaycastStoreSource,
                          apiVersion: String?, sealedEntries: Set<String>? = nil,
                          allowsToolOnly: Bool = false) throws -> RaycastExtensionManifest {
        if recipe.buildRecipe != nil {
            return try MacOSReviewedRaycastCommand.manifest(data: data, files: files, source: source, apiVersion: apiVersion,
                                                         sealedEntries: sealedEntries, allowsToolOnly: allowsToolOnly)
        }
        return try .readStoreManifest(data, files: files)
    }

    private func manifestFilesContainResources(_ payload: Payload) -> Bool {
        let resources = Set(payload.build?.resources.map(\.path) ?? [])
        return payload.manifestFiles.filter { $0.hasPrefix("assets/") }.allSatisfy(resources.contains)
    }

    private static func safeToken(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
        }
    }

    private static func digestFormat(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func hex(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}
