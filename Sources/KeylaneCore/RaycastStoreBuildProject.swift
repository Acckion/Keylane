import Foundation

/// Ordered project files for the signed build protocol, kept as inert bytes.
/// This type never creates a directory, executes a command, or invokes npm.
public struct RaycastStoreBuildProject: Sendable {
    public enum Failure: Error, Equatable {
        case archiveSetMismatch, limit, unsafePath, conflictingPath
    }

    public struct File: Sendable {
        public let path: String
        public let body: Data
    }

    public let source: RaycastStoreSource
    public let files: [File]
    public let runtimeAPIVersion: String?
    public let target: RaycastStoreBuildDependencies.Target
    package let rendererIdentity: RendererReceiptIdentity?
    #if KEYLANE_LOCAL_STORE_TEST
    let usesLocalEntries: Bool

    // Keep the verified npm package intact. Route only the host adapter to its private slot.
    static func localAPIAdapters(hasRootUtils: Bool, profile: MacOSNodeSemantics = .node) -> [File] {
        let files = MacOSReviewedRaycastAPI.files(for: profile)
        guard hasRootUtils else { return files }
        return files.compactMap { file in
            switch file.path {
            case "node_modules/@raycast/utils/package.json": return nil
            case "node_modules/@raycast/utils/index.js":
                return File(path: MacOSExtensionBuild.noViewUtilsAdapterPath, body: file.body)
            default: return file
            }
        }
    }
    #endif

    static func virtualFileModules(for reviewed: [MacOSReviewedRaycastCommand.Entry],
                                   selection: RaycastStoreBuildDependencies,
                                   semantics: MacOSNodeSemantics = .node) -> [File] {
        #if KEYLANE_LOCAL_STORE_TEST
        // Resolve imports only. The host still binds each virtual root from the invocation grants.
        if !selection.localEntries.isEmpty { return MacOSReviewedRaycastAssets.files(for: semantics) }
        #endif
        let capabilities = Set(reviewed.flatMap(\.capabilities))
        let fileGrants = [MacOSReviewedRaycastAssets.capability, MacOSReviewedRaycastAssets.supportCapability,
                          MacOSReviewedRaycastCache.capability, "files.selection.read"]
        return capabilities.isDisjoint(with: fileGrants) ? [] : MacOSReviewedRaycastAssets.files
    }

    private static let maxFiles = 4_096
    private static let maxRawBytes = 32 * 1024 * 1024

    /// The caller fetches only the selected, pinned registry URLs. Content is
    /// independently validated against the plan recalculated from the source.
    public init(
        source: RaycastStoreSourcePackage, supportedRuntimeAPIVersions: Set<String>, tarballs: [String: Data],
        target: RaycastStoreBuildDependencies.Target = .linuxArm64
    ) throws {
        try self.init(source: source, supportedRuntimeAPIVersions: supportedRuntimeAPIVersions, tarballs: tarballs,
                      target: target, rendererProfile: .legacy)
    }

    /// Only trusted package code can opt into a different pinned renderer profile.
    package init(
        source: RaycastStoreSourcePackage, supportedRuntimeAPIVersions: Set<String>, tarballs: [String: Data],
        target: RaycastStoreBuildDependencies.Target,
        rendererProfile: MacOSReviewedRaycastViewAdapter.RendererProfile
    ) throws {
        let selection = try RaycastStoreBuildDependencies(source: source, supportedRuntimeAPIVersions: supportedRuntimeAPIVersions, target: target)
        let staging = try MacOSReviewedRaycastViewAdapter.stagingDependencies(for: source.source, target: target, selection: selection,
                                                                                rendererProfile: rendererProfile)
        guard Set(tarballs.keys) == Set(staging.archives.map(\.path)) else { throw Failure.archiveSetMismatch }
        guard tarballs.values.reduce(into: 0, { total, body in
            total = min(Self.maxRawBytes + 1, total + min(Self.maxRawBytes + 1, body.count))
        }) <= Self.maxRawBytes else { throw Failure.limit }

        var entries: [File] = [], rawBytes = 0
        var fileKeys = Set<String>(), directories: [String: String] = [:]
        func append(_ path: String, body: Data) throws {
            guard Self.safe(path) else { throw Failure.unsafePath }
            guard entries.count < Self.maxFiles, body.count <= Self.maxRawBytes - rawBytes else { throw Failure.limit }
            let key = path.lowercased()
            guard directories[key] == nil, fileKeys.insert(key).inserted else { throw Failure.conflictingPath }
            var directoriesToCheck = path.split(separator: "/").dropLast()
            while !directoriesToCheck.isEmpty {
                let directory = directoriesToCheck.joined(separator: "/")
                let comparison = directory.lowercased()
                guard !fileKeys.contains(comparison),
                      directories[comparison] == nil || directories[comparison] == directory else { throw Failure.conflictingPath }
                directories[comparison] = directory
                directoriesToCheck = directoriesToCheck.dropLast()
            }
            rawBytes += body.count
            entries.append(.init(path: path, body: body))
        }

        for (path, body) in source.files {
            // Dependency slots can only be filled by verified registry archives.
            guard path.split(separator: "/").allSatisfy({ $0.lowercased() != "node_modules" }) else { throw Failure.conflictingPath }
            try append(path, body: body)
        }
        for node in staging.archives {
            guard let bytes = tarballs[node.path] else { throw Failure.archiveSetMismatch }
            let archive = try RaycastStoreDependencyArchive(tarball: bytes, node: node, target: target,
                                                            reviewedSource: source.source)
            if target == .macOSArm64,
               ["node_modules/@keylane/reviewed-assets", "node_modules/@keylane/reviewed-view",
                "node_modules/@keylane/view-api", "node_modules/@keylane/view-utils", "node_modules/@keylane/node-path", "node_modules/@keylane/node-url", "node_modules/@keylane/node-util", "node_modules/@keylane/node-process", "node_modules/@keylane/node-os", MacOSNodeAsyncHooks.root, MacOSNodeQueryString.root, MacOSNodePunycode.root, MacOSNodeAssert.root, MacOSNodeStringDecoder.root, MacOSNodeDiagnostics.root, MacOSNodeEvents.root, MacOSNodeCrypto.root, MacOSNodeZlib.root, MacOSNodeStream.root, "node_modules/@keylane/node-bounded-transform", MacOSNodeBuffer.root, MacOSNodeTimers.root, MacOSNodeHTTPHeaders.root, MacOSNodeModule.root, MacOSNodeConsole.root, "node_modules/@keylane/react-jsx-dev"]
                .contains(archive.installationPath.lowercased()) {
                throw Failure.conflictingPath
            }
            #if KEYLANE_LOCAL_STORE_TEST
            if target == .macOSArm64, ["node_modules/@keylane/no-view-utils", MacOSNodeSQLiteExec.root].contains(archive.installationPath.lowercased()) {
                throw Failure.conflictingPath
            }
            #endif
            for (path, body) in archive.files {
                try append(archive.installationPath + "/" + path, body: body)
            }
        }
        if target == .macOSArm64, let version = selection.runtimeAPIVersion {
            if let toolSDK = MacOSReviewedStoreTool.reviewedSDK(for: source.source) {
                guard version == toolSDK, staging.archives.isEmpty,
                      let approved = try MacOSReviewedStoreTool.snapshot(for: source.source),
                      Set(source.files.keys) == Set(approved.files.map(\.path)),
                      approved.files.allSatisfy({ file in source.files[file.path].map(file.verifies) == true }) else {
                    throw RaycastStoreArtifactSeal.Failure.integrity
                }
                for file in MacOSReviewedStoreTool.adapterFiles { try append(file.path, body: file.body) }
            } else {
                #if KEYLANE_LOCAL_STORE_TEST
                let reviewed = try selection.localEntries.isEmpty
                    ? MacOSReviewedRaycastCommand.buildEntries(for: source.source, apiVersion: version)
                    : selection.localEntries
                let semantics = MacOSNodeSemantics.select(local: !selection.localEntries.isEmpty,
                                                         environment: ProcessInfo.processInfo.environment)
                #else
                let reviewed = try MacOSReviewedRaycastCommand.buildEntries(for: source.source, apiVersion: version)
                let semantics = MacOSNodeSemantics.node
                #endif
                for file in Self.virtualFileModules(for: reviewed, selection: selection, semantics: semantics) {
                    try append(file.path, body: file.body)
                }
                try append(MacOSNodePath.file.path, body: MacOSNodePath.file.body)
                for file in MacOSNodeUtil.files(for: semantics) { try append(file.path, body: file.body) }
                for file in semantics.assertionFiles { try append(file.path, body: file.body) }
                try append(MacOSNodeStringDecoder.file.path, body: MacOSNodeStringDecoder.file.body)
                try append(MacOSNodeDiagnostics.file.path, body: MacOSNodeDiagnostics.file.body)
                try append(MacOSNodeEvents.file.path, body: MacOSNodeEvents.file.body)
                for file in [MacOSNodeStream.indexFile(for: semantics), MacOSNodeStream.promisesFile, MacOSNodeReadableStream.file, MacOSNodeWritableStream.file] { try append(file.path, body: file.body) }
                try append(MacOSNodeCrypto.file.path, body: MacOSNodeCrypto.file(for: semantics).body)
                try append(MacOSNodeZlib.file.path, body: MacOSNodeZlib.file(for: semantics).body)
                try append(MacOSNodeBuffer.file.path, body: MacOSNodeBuffer.file(for: semantics).body)
                for file in MacOSNodeTimers.stagedFiles(for: reviewed) { try append(file.path, body: file.body) }
                try append(MacOSNodeAsyncHooks.file.path, body: MacOSNodeAsyncHooks.file.body)
                try append(semantics.queryFile.path, body: semantics.queryFile.body)
                try append(MacOSNodeOS.file.path, body: MacOSNodeOS.file.body)
                try append(MacOSNodeHTTPHeaders.file.path, body: MacOSNodeHTTPHeaders.file.body)
                for file in MacOSNodeHTTPClient.files { try append(file.path, body: file.body) }
                try append(MacOSNodeModule.file.path, body: MacOSNodeModule.file.body)
                try append(MacOSNodeConsole.file.path, body: MacOSNodeConsole.file.body)
                for file in MacOSAsyncReact.files { try append(file.path, body: file.body) }
                for file in MacOSNodeProcess.files(for: semantics) { try append(file.path, body: file.body) }
                let noticeNames = ["whatwg-url/LICENSE.txt", "tr46/LICENSE.md", "punycode/LICENSE-MIT.txt", "webidl-conversions/LICENSE.md"]
                let notices = try noticeNames.map { name -> Data in
                    let path = MacOSNodeWebURL.root + "/node_modules/" + name
                    guard let data = entries.first(where: { $0.path == path })?.body else {
                        throw RaycastStoreDependencyArchive.Failure.integrity
                    }
                    return data
                }
                for file in try MacOSNodeWebURL.files(retainingLicenses: notices) {
                    let staged = file.path == MacOSNodeLegacyURL.file.path ? MacOSNodeLegacyURL.file(for: semantics) : file
                    try append(staged.path, body: staged.body)
                }
                let punycode = try MacOSNodePunycode.file(retainingLicense: notices[2])
                try append(punycode.path, body: punycode.body)
                var adapterFiles = MacOSReviewedRaycastAPI.files
                #if KEYLANE_LOCAL_STORE_TEST
                if !selection.localEntries.isEmpty {
                    for module in [MacOSNodeSQLiteExec.file(for: semantics), MacOSNodeSQLiteExec.databaseFile] {
                        try append(module.path, body: module.body)
                    }
                    adapterFiles = Self.localAPIAdapters(hasRootUtils: staging.archives.contains {
                        $0.path == "node_modules/@raycast/utils" && $0.name == "@raycast/utils"
                    }, profile: semantics)
                }
                #endif
                if staging.usesRenderer {
                    guard let license = entries.first(where: { $0.path == "node_modules/react/LICENSE" })?.body else {
                        throw RaycastStoreDependencyArchive.Failure.integrity
                    }
                    adapterFiles += try MacOSReviewedRaycastViewAdapter.stagedFiles(retainingLicense: license, profile: semantics)
                }
                for file in adapterFiles {
                    try append(file.path, body: file.body)
                }
            }
        }
        #if KEYLANE_LOCAL_STORE_TEST
        usesLocalEntries = !selection.localEntries.isEmpty
        #endif
        self.source = source.source
        files = entries.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        runtimeAPIVersion = selection.runtimeAPIVersion
        self.target = target
        self.rendererIdentity = rendererProfile == .react1931 ? .react1931 : nil
    }

    private static func safe(_ path: String) -> Bool {
        guard path.utf8.count <= 1_024, path.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) ||
                [45, 46, 47, 64, 95, 43].contains($0)
        }) else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix("-")
        }
    }
}
