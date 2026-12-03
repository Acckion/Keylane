import Foundation

/// App-owned review records, independent of Store listing and command grants.
/// The production list stays empty until a specific extension is reviewed.
package enum MacOSReviewedStoreTool {
    package struct Review: Sendable {
        package let source: RaycastStoreSource
        package let projectDigest: String
        package let entries: [String: [AIToolParameter]]

        package init(source: RaycastStoreSource, projectDigest: String, entries: [String: [AIToolParameter]]) {
            self.source = source; self.projectDigest = projectDigest; self.entries = entries
        }
    }

    package static let production: [Review] = []

    package struct Tool: Sendable {
        package let declaration: MacOSReviewedExtensionAITools.Declaration
        let path: String
        let parameters: [AIToolParameter]
        let digest: String
    }

    static func declared(manifest: Data, files: Set<String>, review: Review) throws
        -> [(MacOSReviewedExtensionAITools.Declaration, String, [AIToolParameter])] {
        let declarations = try MacOSReviewedExtensionAITools.Declaration.parse(manifest)
        guard !review.entries.isEmpty, review.entries.count <= 16,
              let metadata = try JSONSerialization.jsonObject(with: manifest) as? [String: Any],
              let tools = metadata["tools"] as? [[String: Any]] else { throw RaycastStoreArtifactSeal.Failure.command }
        var names = Set<String>()
        return try review.entries.keys.sorted().map { path in
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            guard names.insert(name).inserted, files.contains(path), path == "src/" + name + "." + (path as NSString).pathExtension,
                  ["js", "ts"].contains((path as NSString).pathExtension),
                  let declaration = declarations.first(where: { $0.name == name }),
                  let tool = tools.first(where: { $0["name"] as? String == name }),
                  tool["functionalities"] == nil || (tool["functionalities"] as? [String]) == [],
                  let parameters = review.entries[path] else { throw RaycastStoreArtifactSeal.Failure.command }
            _ = try AIToolDefinition(name: name, title: declaration.title, description: declaration.description, parameters: parameters)
            return (declaration, path, parameters)
        }
    }
}
