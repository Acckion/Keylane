import CryptoKit
import Foundation

/// The developer panel imports this fixed public source projection only. The
/// production Store list and installed command runtime remain separate.
package enum MacOSReviewedDeveloperExamples {
    package static let slug = "keylane-api-examples"
    package static let revision = "c6766cfbfd9bf1b0bf32b35f2b7df590b70f4b11"
    package static let repository = URL(string: "https://github.com/raycast/extensions/tree/\(revision)/examples/api-examples")!
    static let sdk = "1.104.25"
    package static let source = try! RaycastStoreSource(slug: slug, catalog: .init(revision: revision, slugs: [slug]))

    private struct Sample {
        let name: String
        let title: String
        let suffix: String
        let hash: String
        let mode: RaycastExtensionManifest.Mode
        let grants: Set<String>
        var path: String { "src/" + name + "." + suffix }
    }

    private static let samples: [Sample] = [
        .init(name: "markdown", title: "Markdown", suffix: "tsx", hash: "e2942ea4175527b3b5a059ffca7ebbeda38817030b5c33f19919cae3851a34ea", mode: .view, grants: ["view.render"]),
        .init(name: "state", title: "State", suffix: "tsx", hash: "cee2f2c247732a045f945a4d23f68eb681148fab02efa0afcacc513f29ffa8cb", mode: .view, grants: ["view.render"]),
        .init(name: "navigation", title: "Navigation", suffix: "tsx", hash: "5fdd93fb8d24275a7ebc386f18b69535683c3c869702393a3556081b2ba8c629", mode: .view, grants: ["view.render"]),
        .init(name: "form", title: "Form", suffix: "tsx", hash: "c9b613624fdb83db280a1e3fda3aee61803bce6a1ae8459ef7a535754961a2f5", mode: .view, grants: ["view.render", "feedback.toast"]),
        .init(name: "javascript", title: "JavaScript", suffix: "js", hash: "2de398ce5d023fd795c3f09cf31f02c18a0d422eb699f4c89cc730b2b1d8b3ae", mode: .noView, grants: ["feedback.toast"]),
    ]

    static let entries = samples.map {
        MacOSReviewedRaycastCommand.Entry(mode: $0.mode, slug: slug, revision: revision, apiVersion: sdk,
            commandID: "extension:raycast:raycast/" + slug + "/" + $0.name, argument: nil, capabilities: $0.grants)
    }
    package static let commandCount = samples.count

    static let rawRoot = URL(string: "https://raw.githubusercontent.com/raycast/extensions/\(revision)")!
    static let assets: [(path: String, remote: URL, hash: String)] = samples.map {
        ($0.path, rawRoot.appendingPathComponent("examples/api-examples").appendingPathComponent($0.path), $0.hash)
    } + [("LICENSE", rawRoot.appendingPathComponent("LICENSE"), "7f727f8b20cdd0e65f84e70b9cac2fce337dcecee4dc88955eb012ea27f02755")]

    static let manifest = try! JSONSerialization.data(withJSONObject: [
        "name": slug, "title": "API Examples", "author": "raycast", "license": "MIT", "platforms": ["macOS"],
        "dependencies": ["@raycast/api": sdk],
        "commands": samples.map { ["name": $0.name, "title": $0.title, "mode": $0.mode.rawValue, "keywords": ["API Examples"]] as [String: Any] }
    ], options: [.sortedKeys])

    private static let lock = Data("""
    {"lockfileVersion":3,"packages":{"":{"dependencies":{"@raycast/api":"\(sdk)"}},"node_modules/@raycast/api":{"version":"\(sdk)","resolved":"https://registry.npmjs.org/@raycast/api/-/api-\(sdk).tgz","integrity":"sha512-4tZaoGBb5iVd9OQrDAwaTZlinz4/oRYpCaYXIaWKvjM5zxajos/Kpajp/y0ia+cOEv+qCvZ0e6m7qUvfqHj80Q=="}}}
    """.utf8)

    static func package(_ verifiedSources: [String: Data]) throws -> RaycastStoreSourcePackage {
        guard Set(verifiedSources.keys) == Set(assets.map(\.path)) else { throw RaycastStoreSourcePackage.Failure.fileSetMismatch }
        for asset in assets {
            guard let body = verifiedSources[asset.path], body.count <= 64 * 1024, MacOSExtensionBuild.hash(body) == asset.hash
            else { throw RaycastStoreSourcePackage.Failure.integrityFailure(asset.path) }
        }
        var files = verifiedSources
        files["package.json"] = manifest
        files["package-lock.json"] = lock
        // This is a curated build projection, not a claim about the full upstream Git tree.
        var tree: [[String: Any]] = [["mode": "040000", "path": "src", "sha": revision, "type": "tree"]]
        for (path, body) in files {
            var hash = Insecure.SHA1()
            hash.update(data: Data("blob \(body.count)\0".utf8))
            hash.update(data: body)
            tree.append(["path": path, "mode": "100644", "type": "blob", "size": body.count,
                         "sha": hash.finalize().map { String(format: "%02x", $0) }.joined()])
        }
        let data = try JSONSerialization.data(withJSONObject: ["sha": revision, "truncated": false, "tree": tree])
        return try RaycastStoreSourcePackage(snapshot: .init(source: source, treeSHA: revision, recursiveTreeJSON: data), files: files)
    }
}
