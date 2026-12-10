import Foundation

enum MacOSReviewedMarkdownPlainText {
    static let slug = "markdown-to-plain-text"
    static let revision = "a35d16d7452ec42feaa1a1b7a62ba0fbceaf8ed6"
    static let sdk = "1.104.25"
    static let entry = MacOSReviewedRaycastCommand.Entry(slug: slug, revision: revision, apiVersion: sdk,
        commandID: "extension:raycast:skyline-123/markdown-to-plain-text/index", argument: nil,
        capabilities: ["clipboard.text.read", "clipboard.paste", "feedback.toast"])

    static func snapshot(for source: RaycastStoreSource) throws -> RaycastStoreSnapshot {
        guard source.slug == slug, source.revision == revision else { throw RaycastStoreArtifactSeal.Failure.identity }
        let treeSHA = "27d04ee8b0fc62357b3e3c43dffaf4a3bf3f4552"
        let tree = """
        {"sha":"\(treeSHA)","truncated":false,"tree":[
        {"path":".gitignore","mode":"100644","type":"blob","sha":"065518417eff916e6b1b65dd8ebdf067bfe1ef6e","size":251,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/065518417eff916e6b1b65dd8ebdf067bfe1ef6e"},
        {"path":".prettierrc","mode":"100644","type":"blob","sha":"fc0f5030683fa6196d08943646300755fce2f207","size":48,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/fc0f5030683fa6196d08943646300755fce2f207"},
        {"path":"CHANGELOG.md","mode":"100644","type":"blob","sha":"bc7314d35e178bd47b5dcbe472218eeb5596b361","size":268,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/bc7314d35e178bd47b5dcbe472218eeb5596b361"},
        {"path":"README.md","mode":"100644","type":"blob","sha":"27c77db7de0ed7b3c5712291a843804d184b32b1","size":109,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/27c77db7de0ed7b3c5712291a843804d184b32b1"},
        {"path":"assets","mode":"040000","type":"tree","sha":"91114383c5380443cefd2eb7528b4dcac97a3361","url":"https://api.github.com/repos/raycast/extensions/git/trees/91114383c5380443cefd2eb7528b4dcac97a3361"},
        {"path":"assets/command-icon.png","mode":"100644","type":"blob","sha":"d19fc4f7adfd8c37af1202125b6cf5cdc810ba39","size":238450,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/d19fc4f7adfd8c37af1202125b6cf5cdc810ba39"},
        {"path":"eslint.config.mjs","mode":"100644","type":"blob","sha":"a17709640a97849f1daffa9723e06c7ce3bb3fee","size":148,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/a17709640a97849f1daffa9723e06c7ce3bb3fee"},
        {"path":"package-lock.json","mode":"100644","type":"blob","sha":"c6685aa438d41ab0265c8af05b4a79248a3aea4d","size":110357,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/c6685aa438d41ab0265c8af05b4a79248a3aea4d"},
        {"path":"package.json","mode":"100644","type":"blob","sha":"c2cdb65feeed9fd672019ce17411031f40129ca7","size":1248,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/c2cdb65feeed9fd672019ce17411031f40129ca7"},
        {"path":"src","mode":"040000","type":"tree","sha":"53c715ac6e88b2035e34cd56dcda5461cdaf7e18","url":"https://api.github.com/repos/raycast/extensions/git/trees/53c715ac6e88b2035e34cd56dcda5461cdaf7e18"},
        {"path":"src/index.ts","mode":"100644","type":"blob","sha":"86a87c0fdde6094db35543dd4438451a2ff30878","size":559,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/86a87c0fdde6094db35543dd4438451a2ff30878"},
        {"path":"tsconfig.json","mode":"100644","type":"blob","sha":"3546500fbbb777cb2d8d29817b842c4d85001d18","size":413,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/3546500fbbb777cb2d8d29817b842c4d85001d18"}
        ]}
        """
        return try .init(source: source, treeSHA: treeSHA, recursiveTreeJSON: Data(tree.utf8))
    }

    /// These exact archives export both concrete roots and an unused wildcard.
    /// Remove only that wildcard for this review. Never resolve wildcard targets
    /// or change the policy applied to other extensions.
    static func archiveManifest(_ raw: [String: Any], node: RaycastStoreDependencyPlan.Node,
                                source: RaycastStoreSource?, target: RaycastStoreBuildDependencies.Target) throws -> [String: Any]? {
        let pinned: [String: (version: String, integrity: String)] = [
            "markdown-it": ("14.3.3",
                "sha512-L//tDAkjTjJCU6pBUSBTgs3Kg4InVaZuUZog/b6V12UKhcDQ7S78877ibbCanRExwPuYP1CZD7Gd2dxSy1GXRg=="),
            "linkify-it": ("5.0.2",
                "sha512-ONTm2jCMAVZjgQa/Fy1kScXsuOoF5NPTsoFBdE1KVIZ2vAh/r9+Bqo+0jINCBYnavTPQZz38QzFTme79ENoN3Q=="),
            "mdurl": ("2.0.0",
                "sha512-Lf+9+2r+Tdp5wXDXC4PcIBjTDtq4UKjCPMQhKIuzpJNW0b96kVqSwW0bT7FhRSfmAiFYgP+SCRvdrDozfh0U5w=="),
            "uc.micro": ("2.1.0",
                "sha512-ARDJmphmdvUk6Glw7y9DQ2bFkKBHwQHLi2lsaH6PPmz/Ka9sFOBsBluozhDltWmnv9u/cF6Rt87znRTPV+yp/A=="),
        ]
        guard let source, source.slug == slug, source.revision == revision, target == .macOSArm64,
              let archive = pinned[node.name], node.path == "node_modules/" + node.name,
              node.version == archive.version, node.integrity == archive.integrity else { return nil }
        guard var exports = raw["exports"] as? [String: Any], Set(exports.keys) == [".", "./*"],
              let wildcard = exports["./*"] as? [String: String], wildcard == ["require": "./*", "import": "./*"] else {
            throw RaycastStoreDependencyArchive.Failure.runtimeEntry
        }
        exports["./*"] = nil
        var projected = raw
        projected["exports"] = exports
        return projected
    }

    /// Paste only nonempty plain text, and await the native completion result.
    static func buildFiles(_ files: [MacOSExtensionBuild.File], entries: [String],
                           source: RaycastStoreSource) throws -> [MacOSExtensionBuild.File] {
        guard source.slug == slug, source.revision == revision else { return files }
        let path = "src/index.ts"
        let pin = try snapshot(for: source)
        let operation = "await Clipboard.paste(result);"
        let missingInput = #"showHUD("❌ No text in clipboard");"#
        guard entries == [path], let original = files.first(where: { $0.path == path }),
              pin.files.first(where: { $0.path == path })?.verifies(original.body) == true,
              let text = String(data: original.body, encoding: .utf8),
              text.components(separatedBy: operation).count == 2,
              text.components(separatedBy: missingInput).count == 2 else {
            throw RaycastStoreArtifactSeal.Failure.integrity
        }
        let projected = text.replacingOccurrences(of: operation, with: """
        if (typeof result !== "string" || !result.trim()) {
              await showHUD("No plain text to paste");
              return;
            }
            await Clipboard.paste(result);
        """).replacingOccurrences(of: missingInput, with: "await " + missingInput)
        return files.map { $0.path == path ? .init(path: path, body: Data(projected.utf8)) : $0 }
    }
}
