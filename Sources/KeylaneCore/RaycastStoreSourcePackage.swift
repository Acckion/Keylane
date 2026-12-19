import Foundation

/// Source-as-data handoff to the isolated builder. No host directory, executable,
/// npm invocation, lifecycle hook or signing operation is created by this type.
public struct RaycastStoreSourcePackage: Sendable {
    public struct Metadata: Decodable, Sendable {
        public struct Command: Decodable, Sendable {
            public let name: String
            public let title: String
            public let mode: String
        }
        public let name: String
        public let title: String
        public let author: String?
        public let license: String?
        public let platforms: [String]?
        public let commands: [Command]
        public let dependencies: [String: String]?
        public let devDependencies: [String: String]?
        public let optionalDependencies: [String: String]?
        public let peerDependencies: [String: String]?
        public struct PeerMetadata: Decodable, Sendable { public let optional: Bool? }
        public let peerDependenciesMeta: [String: PeerMetadata]?
    }
    public enum Failure: Error, Equatable, Sendable, LocalizedError {
        case fileSetMismatch, integrityFailure(String), missingManifest, invalidManifest
        case unsupportedPlatform, missingDependencyLock, invalidDependencyLock
        public var errorDescription: String? {
            switch self {
            case .fileSetMismatch: return "源码文件清单不完整或包含额外文件，请重新获取固定版本。"
            case .integrityFailure: return "源码内容与官方固定版本摘要不符，已停止准备。"
            case .missingManifest: return "扩展缺少 package.json。"
            case .invalidManifest: return "扩展命令清单无效，需要修正后再安装。"
            case .unsupportedPlatform: return "此扩展未声明支持 macOS，仍可在商店中浏览。"
            case .missingDependencyLock: return "扩展声明了依赖但没有受支持的 npm、pnpm、Bun 或 Yarn Classic 依赖锁文件，无法固定依赖版本。"
            case .invalidDependencyLock: return "扩展的依赖锁文件格式无效或版本不受支持。"
            }
        }
    }
    private struct LockMetadata: Decodable { let lockfileVersion: Int }
    public let source: RaycastStoreSource
    /// Includes original manifests, lockfiles, license notices and source verbatim.
    public let files: [String: Data]
    let dependencyLock: Data?
    #if KEYLANE_LOCAL_STORE_TEST
    private(set) var bundledCommands = false

    // Only emitted JS and assets enter this path. Never substitute a bundled
    // package for a reviewed source or treat its dev dependencies as inputs.
    init(bundled source: RaycastStoreSource, directory: URL, github: TrialGitHubProject? = nil) throws {
        try TrialPackageInstaller.checkIdentity(source)
        var remaining = 32 << 20
        var files = [String: Data]()
        let item = try RaycastPrebuiltImport.inspect(PrebuiltDirectory(url: directory), remaining: &remaining,
            checkName: { guard github == nil ? $0 == source.slug : github?.slug == source.slug else { throw Failure.invalidManifest } },
            includeDependencies: false) { path, data in
                if let data { files[path] = data }
            }
        guard let bytes = files["package.json"],
              var json = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let commands = json["commands"] as? [[String: Any]] else { throw Failure.invalidManifest }
        if let github {
            guard RaycastStoreSource.validSlug(item.name) else { throw Failure.invalidManifest }
            json["name"] = github.slug
            json["title"] = (json["title"] as? String ?? item.name) + " · GitHub"
            json["keylaneGitHubSource"] = github.label
        }
        let built = Set(item.commands)
        json["commands"] = commands.filter { built.contains($0["name"] as? String ?? "") }
        let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])
        let metadata = try Self.installableMetadata(data)
        files["package.json"] = data
        for command in metadata.commands {
            let path = command.name + ".js"
            let bridge = "const entry = require('../" + path + "'); export default entry?.default ?? entry;"
            files["src/" + path] = Data(bridge.utf8)
        }
        self.source = source
        self.metadata = metadata
        self.files = files
        licensePaths = []
        dependencyLock = nil
        bundledCommands = true
    }
    #endif
    public let metadata: Metadata
    public let licensePaths: [String]

    public init(snapshot: RaycastStoreSnapshot, files: [String: Data]) throws {
        try self.init(snapshot: snapshot, files: files, allowsToolOnly: false)
    }

    package init(snapshot: RaycastStoreSnapshot, files: [String: Data], allowsToolOnly: Bool) throws {
        guard Set(files.keys) == Set(snapshot.files.map(\.path)) else { throw Failure.fileSetMismatch }
        for file in snapshot.files {
            guard let bytes = files[file.path], file.verifies(bytes) else { throw Failure.integrityFailure(file.path) }
        }
        guard let manifest = files["package.json"] else { throw Failure.missingManifest }
        let metadata = try Self.installableMetadata(manifest, allowsToolOnly: allowsToolOnly)
        // Preserve the original blobs. Only the isolated dependency planner sees this projection.
        if let npm = files["package-lock.json"] {
            guard files["npm-shrinkwrap.json"] == nil else { throw Failure.invalidDependencyLock }
            dependencyLock = npm
        } else if let shrinkwrap = files["npm-shrinkwrap.json"] {
            dependencyLock = shrinkwrap
        } else if let pnpm = files["pnpm-lock.yaml"] {
            dependencyLock = try Self.projectPNPMLock(pnpm)
        } else if let bun = files["bun.lock"] {
            guard files["bun.lockb"] == nil else { throw Failure.invalidDependencyLock }
            dependencyLock = try Self.projectBunLock(bun)
        } else if let yarn = files["yarn.lock"] {
            guard files["bun.lockb"] == nil else { throw Failure.invalidDependencyLock }
            dependencyLock = try Self.projectYarnLock(yarn, manifest: manifest)
        } else {
            dependencyLock = nil
        }
        if [metadata.dependencies, metadata.devDependencies, metadata.optionalDependencies, metadata.peerDependencies].contains(where: { !($0 ?? [:]).isEmpty }) {
            guard let lock = dependencyLock else { throw Failure.missingDependencyLock }
            guard let metadata = try? JSONDecoder().decode(LockMetadata.self, from: lock),
                  (1...3).contains(metadata.lockfileVersion) else {
                throw Failure.invalidDependencyLock
            }
            // This only establishes that pinned dependency metadata is present.
            // The isolated resolver must still check lock/manifest consistency,
            // tarball integrity, dependency limits and unsupported native modules.
        }
        source = snapshot.source
        self.files = files
        self.metadata = metadata
        licensePaths = files.keys.filter {
            let name = $0.split(separator: "/").last?.lowercased() ?? ""
            return name.hasPrefix("license") || name.hasPrefix("licence") || name.hasPrefix("notice") || name == "copying"
        }.sorted()
    }

    static func installableMetadata(_ manifest: Data, allowsToolOnly: Bool = false) throws -> Metadata {
        var decodingBytes = manifest
        if allowsToolOnly, let value = try? JSONSerialization.jsonObject(with: manifest) as? [String: Any],
           value["commands"] == nil {
            var projected = value
            projected["commands"] = []
            decodingBytes = try JSONSerialization.data(withJSONObject: projected)
        }
        guard let metadata = try? JSONDecoder().decode(Metadata.self, from: decodingBytes),
              RaycastStoreSource.validSlug(metadata.name), !metadata.title.isEmpty,
              metadata.commands.count <= 256,
              Set(metadata.commands.map { $0.name.lowercased() }).count == metadata.commands.count,
              metadata.commands.allSatisfy({ RaycastStoreSource.validSlug($0.name) && !$0.title.isEmpty && !$0.mode.isEmpty }) else {
            throw Failure.invalidManifest
        }
        if metadata.commands.isEmpty {
            guard allowsToolOnly, let tools = try? MacOSReviewedExtensionAITools.Declaration.parse(manifest),
                  !tools.isEmpty else { throw Failure.invalidManifest }
        }
        guard RaycastPublicCatalog.declaresMacOS(metadata.platforms) else { throw Failure.unsupportedPlatform }
        return metadata
    }
}

extension RaycastPublicCatalog {
    /// Download every bounded inventory member and verify it before the builder can
    /// see the package. The aggregate remains capped by RaycastStoreSnapshot.
    public func prepareSource(_ source: RaycastStoreSource) async throws -> RaycastStoreSourcePackage {
        try await prepareSource(source, allowsToolOnly: false)
    }

    func prepareSource(_ source: RaycastStoreSource, allowsToolOnly: Bool) async throws -> RaycastStoreSourcePackage {
        let snapshot = try await loadSnapshot(source)
        guard snapshot.files.contains(where: { $0.path == "package.json" }) else {
            throw RaycastStoreSourcePackage.Failure.missingManifest
        }
        let manifest = try await loadSourceFile("package.json", from: snapshot)
        _ = try RaycastStoreSourcePackage.installableMetadata(manifest, allowsToolOnly: allowsToolOnly)
        var files = ["package.json": manifest]
        for file in snapshot.files where file.path != "package.json" {
            try Task.checkCancellation()
            files[file.path] = try await loadSourceFile(file.path, from: snapshot)
        }
        return try RaycastStoreSourcePackage(snapshot: snapshot, files: files, allowsToolOnly: allowsToolOnly)
    }
}
