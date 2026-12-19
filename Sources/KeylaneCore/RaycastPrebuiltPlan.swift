#if KEYLANE_LOCAL_STORE_TEST
import Foundation

extension RaycastPrebuiltImport {
    /// A compilation input, never a receipt or a source of invocation grants.
    package static func buildPlan(_ source: URL, rendererArchives: URL? = nil) throws -> MacOSExtensionBuild.Plan {
        try snapshot(source, rendererArchives: rendererArchives, noViewOnly: false).plan
    }

    fileprivate static func snapshot(_ source: URL, rendererArchives: URL?, noViewOnly: Bool) throws
        -> (plan: MacOSExtensionBuild.Plan, commands: [RaycastExtensionManifest.Command]) {
        typealias File = MacOSExtensionBuild.File
        var remaining = 32 << 20
        var files = [File]()
        let reserved = Set(["@keylane", "@raycast", "react", "react-reconciler", "scheduler"])
        let item = try inspect(PrebuiltDirectory(url: source), remaining: &remaining, strict: true, checkName: {
            guard $0 == source.lastPathComponent else { throw MacOSExtensionBuild.Failure.project }
        }) { path, payload in
            let parts = path.lowercased().split(separator: "/")
            for (parent, child) in zip(parts, parts.dropFirst()) where parent == "node_modules" {
                guard !reserved.contains(String(child)) else { throw MacOSExtensionBuild.Failure.collision }
            }
            guard let payload else { return }
            files.append(File(path: path, body: payload))
        }

        // A prebuilt package may ship only some declared commands. Validate those
        // through the normal manifest parser while keeping the original bytes in the plan.
        guard let data = files.first(where: { $0.path == "package.json" })?.body,
              var metadata = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let commands = metadata["commands"] as? [[String: Any]] else { throw MacOSExtensionBuild.Failure.project }
        let built = Set(item.commands)
        metadata["commands"] = commands.filter { built.contains($0["name"] as? String ?? "") }
        // Keep relative imports at the package root. A CommonJS default does not
        // necessarily carry __esModule, and a direct function export is valid too.
        for command in item.commands {
            let path = command + ".js"
            let specifier = try JSONEncoder().encode("../" + path)
            let bridge = "const entry = require(\(String(decoding: specifier, as: UTF8.self))); export default entry?.default ?? entry;"
            files.append(File(path: "src/" + path, body: Data(bridge.utf8)))
        }
        let manifest = try RaycastExtensionManifest.readStoreManifest(JSONSerialization.data(withJSONObject: metadata),
                                                                      files: Set(files.map(\.path)))
        let eligible = manifest.commands.filter { command in
            !noViewOnly || (command.mode == .noView && !command.disabledByDefault &&
                command.arguments.isEmpty &&
                !(manifest.preferences + command.preferences).contains { $0.required == true })
        }
        guard !eligible.isEmpty else { throw MacOSExtensionBuild.Failure.project }
        let views = Set(eligible.filter { $0.mode != .noView }.map(\.entry))
        let semantics = MacOSNodeSemantics.select(local: true, environment: ProcessInfo.processInfo.environment)
        files += RaycastStoreBuildProject.sharedModules(semantics, reviewed: [])
        var adapters = MacOSReviewedRaycastAPI.files(for: semantics)
        if !views.isEmpty {
            guard let rendererArchives else { throw MacOSExtensionBuild.Failure.project }
            let archives = try PrebuiltDirectory(url: rendererArchives)
            for node in MacOSReviewedRaycastViewAdapter.dependencies {
                let bytes = try archives.read(node.name + ".tgz", limit: 8 << 20)
                let archive = try RaycastStoreDependencyArchive(tarball: bytes, node: node, target: .macOSArm64)
                files += archive.files.map { File(path: archive.installationPath + "/" + $0.key, body: $0.value) }
            }
            guard let license = files.first(where: { $0.path == "node_modules/react/LICENSE" })?.body else {
                throw RaycastStoreDependencyArchive.Failure.integrity
            }
            adapters += try MacOSReviewedRaycastViewAdapter.stagedFiles(retainingLicense: license, profile: semantics)
        }
        files += adapters.map { File(path: $0.path, body: $0.body) }
        let plan = try MacOSExtensionBuild.Plan.localViews(files: files, entries: eligible.map(\.entry),
                                                            views: views, timerViews: [])
        return (plan, eligible)
    }
}

/// A snapshot for local trials. Eligibility alone never authorizes execution.
package struct RaycastPrebuiltLaunch: Sendable {
    package let plan: MacOSExtensionBuild.Plan
    package let commands: [RaycastExtensionManifest.Command]
    private let source: URL
    private let digest: String

    package static func prepare(_ source: URL) throws -> Self {
        let snapshot = try RaycastPrebuiltImport.snapshot(source, rendererArchives: nil, noViewOnly: true)
        return try Self(plan: snapshot.plan, commands: snapshot.commands, source: source, digest: snapshot.plan.digest)
    }

    package func checkCurrent() throws {
        guard try Self.prepare(source).digest == digest else { throw MacOSExtensionBuild.Failure.stale }
    }
}
#endif
