#if KEYLANE_LOCAL_STORE_TEST
import Foundation

package enum TrialBuildTool: String, CaseIterable, Sendable {
    case pnpm, bun, yarn, npm

    package static var directories: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin",
                home + "/.volta/bin", home + "/.bun/bin", home + "/Library/pnpm", home + "/.local/bin"]
    }

    package static func available(in paths: [String] = directories) -> [Self] {
        allCases.filter { $0.executable(in: paths) != nil }
    }
    func executable(in paths: [String]) -> URL? {
        paths.map { URL(fileURLWithPath: $0).appendingPathComponent(rawValue) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
    var install: [String] {
        ["install", "--ignore-scripts"] + (self == .npm ? ["--no-audit", "--no-fund"] : [])
    }
}

enum TrialPackageInstaller {
    static func checkIdentity(_ source: RaycastStoreSource) throws {
        guard !MacOSReviewedRaycastCommand.supports(source),
              source.slug != MacOSReviewedDeveloperExamples.slug,
              source.slug != MacOSLocalTrialSource.vscode.slug,
              !MacOSReviewedStoreTool.production.contains(where: { $0.source.slug == source.slug })
        else { throw RaycastStoreInstaller.Failure.unsupportedBuild }
    }

    static func acquire(_ source: RaycastStoreSource, via input: StoreInstallPreparation.Input,
                        catalog: RaycastPublicCatalog,
                        configuration: URLSessionConfiguration = .ephemeral) async throws -> RaycastStoreSourcePackage {
        try checkIdentity(source)
        let fm = FileManager.default
        // Foundation can abbreviate /private/var back to /var. The descriptor
        // reader requires a physical path with no symlink in any component.
        guard let physical = realpath(fm.temporaryDirectory.path, nil) else {
            throw RaycastStoreInstaller.Failure.preparationFailed
        }
        defer { free(physical) }
        let root = URL(fileURLWithFileSystemRepresentation: physical, isDirectory: true, relativeTo: nil)
            .appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let output: URL
        var origin: TrialGitHubProject?
        switch input {
        case .official(let owner):
            let archive = try await RaycastPrebuiltDownload.fetch(slug: source.slug, owner: owner, configuration: configuration)
            let item = try RaycastPrebuiltZIP.install(archive, slug: source.slug, into: root)
            output = root.appendingPathComponent(item.name)
        case .build(let tool, let github, let resolved):
            let snapshot: RaycastStoreSnapshot
            if let github {
                guard let resolved, resolved.source == source, source.slug == github.slug else {
                    throw RaycastStoreInstaller.Failure.invalidArtifact
                }
                origin = github
                snapshot = resolved
            } else {
                snapshot = try await catalog.loadSnapshot(source)
            }
            let project = root.appendingPathComponent("project")
            try fm.createDirectory(at: project, withIntermediateDirectories: false)
            for file in snapshot.files {
                try Task.checkCancellation()
                let data: Data
                if let github { data = try await github.load(file, from: snapshot, catalog: catalog) }
                else { data = try await catalog.loadSourceFile(file.path, from: snapshot) }
                guard file.verifies(data) else { throw RaycastStoreSourcePackage.Failure.integrityFailure(file.path) }
                let url = project.appendingPathComponent(file.path)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .withoutOverwriting)
            }
            let manifest = try PrebuiltDirectory(url: project).read("package.json", limit: 1 << 20)
            let metadata = try RaycastStoreSourcePackage.installableMetadata(manifest)
            guard github != nil || metadata.name == source.slug else {
                throw RaycastStoreSourcePackage.Failure.invalidManifest
            }
            output = try await build(project, tool: tool, rust: snapshot.files.contains {
                $0.path.split(separator: "/").last == "Cargo.toml"
            }, run: execute)
        }
        try Task.checkCancellation()
        return try RaycastStoreSourcePackage(bundled: source, directory: output, github: origin)
    }

    typealias Run = (URL, [String], URL, [String]) async throws -> Void
    static func build(_ project: URL, tool: TrialBuildTool, rust: Bool,
                      paths: [String] = TrialBuildTool.directories, run: Run) async throws -> URL {
        let fm = FileManager.default
        guard let manager = tool.executable(in: paths),
              paths.contains(where: { fm.isExecutableFile(atPath: $0 + "/node") }) else {
            throw RaycastStoreInstaller.Failure.unsupportedBuild
        }
        try await run(manager, tool.install, project, paths)
        try Task.checkCancellation()
        let ray = project.appendingPathComponent("node_modules/.bin/ray")
        if fm.isExecutableFile(atPath: ray.path) {
            let output = project.deletingLastPathComponent().appendingPathComponent("output")
            try await run(ray, ["build", "-e", rust ? "dev" : "dist", "-o", output.path, "--non-interactive"], project, paths)
            return output
        }
        try await run(manager, ["run", "build"], project, paths)
        let dist = project.appendingPathComponent("dist")
        return fm.fileExists(atPath: dist.appendingPathComponent("package.json").path) ? dist : project
    }

    static func execute(_ binary: URL, _ arguments: [String], _ project: URL, _ paths: [String]) async throws {
        try Task.checkCancellation()
        let process = Process()
        process.currentDirectoryURL = project
        process.executableURL = binary
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.environment = ["PATH": paths.joined(separator: ":"), "CI": "1",
                               "HOME": project.deletingLastPathComponent().path,
                               "TMPDIR": project.deletingLastPathComponent().path]
        try process.run()
        let deadline = ContinuousClock.now.advanced(by: .seconds(300))
        do {
            while process.isRunning {
                guard ContinuousClock.now < deadline else { throw RaycastStoreInstaller.Failure.buildFailed }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            if process.isRunning { process.terminate() }
            throw error
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw RaycastStoreInstaller.Failure.buildFailed
        }
    }
}
#endif
