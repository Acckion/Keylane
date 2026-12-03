import Foundation

/// App-owned review records, independent of Store listing and command grants.
/// The production list stays empty until a specific extension is reviewed.
package enum MacOSReviewedStoreTool {
    package struct Review: Sendable {
        package let source: RaycastStoreSource
        package let projectDigest: String
        package let entries: [String: [AIToolParameter]]
        package let confirmationEntries: Set<String>

        package init(source: RaycastStoreSource, projectDigest: String, entries: [String: [AIToolParameter]],
                     confirmationEntries: Set<String> = []) {
            self.source = source; self.projectDigest = projectDigest; self.entries = entries
            self.confirmationEntries = confirmationEntries
        }
    }

    package static let production: [Review] = []

    /// Plain advisory text. The extension cannot change host approval buttons,
    /// links, styling, receiver, the requested arguments or the permission check.
    static func confirmationText(_ json: String) throws -> String? {
        func safe(_ value: Any?, limit: Int) throws -> String {
            guard let value = value as? String, !value.isEmpty, value.utf8.count <= limit,
                  !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) ||
                      $0.properties.generalCategory == .format || $0.properties.generalCategory == .lineSeparator ||
                      $0.properties.generalCategory == .paragraphSeparator }) else { throw AIToolContractError.invalidResult }
            return value
        }
        guard json.utf8.count <= 8192 else { throw AIToolContractError.invalidResult }
        let raw = try JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
        if raw is NSNull { return nil }
        guard let object = raw as? [String: Any], Set(object.keys).isSubset(of: ["message", "info", "style"]) else {
            throw AIToolContractError.invalidResult
        }
        if let style = object["style"], !["regular", "destructive"].contains(try safe(style, limit: 16)) {
            throw AIToolContractError.invalidResult
        }
        var lines: [String] = []
        if object["message"] != nil { lines.append(try safe(object["message"], limit: 512)) }
        if let info = object["info"] {
            guard let items = info as? [[String: Any]], items.count <= 6 else { throw AIToolContractError.invalidResult }
            for item in items {
                guard Set(item.keys).isSubset(of: ["name", "value"]) else { throw AIToolContractError.invalidResult }
                let name = try safe(item["name"], limit: 96)
                if item["value"] != nil { lines.append(name + " · " + (try safe(item["value"], limit: 192))) }
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    package struct Tool: Sendable {
        package let declaration: MacOSReviewedExtensionAITools.Declaration
        let path: String
        let parameters: [AIToolParameter]
        let digest: String
        let hasConfirmation: Bool
    }

    static func declared(manifest: Data, files: Set<String>, review: Review) throws
        -> [(MacOSReviewedExtensionAITools.Declaration, String, [AIToolParameter])] {
        let declarations = try MacOSReviewedExtensionAITools.Declaration.parse(manifest)
        guard !review.entries.isEmpty, review.entries.count <= 16,
              review.confirmationEntries.isSubset(of: Set(review.entries.keys)),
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
