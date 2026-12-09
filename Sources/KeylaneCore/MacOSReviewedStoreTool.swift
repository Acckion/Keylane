import Foundation

/// App-owned review records, independent of Store listing and command grants.
/// The production list stays empty until a specific extension is reviewed.
package enum MacOSReviewedStoreTool {
    package struct Review: Sendable {
        package let source: RaycastStoreSource
        package let projectDigest: String
        package let entries: [String: [AIToolParameter]]
        package let confirmationEntries: Set<String>
        let sdkVersion: String?
        var exposesAI: Bool { sdkVersion != nil }

        package init(source: RaycastStoreSource, projectDigest: String, entries: [String: [AIToolParameter]],
                     confirmationEntries: Set<String> = [], sdkVersion: String? = nil) {
            self.source = source; self.projectDigest = projectDigest; self.entries = entries
            self.confirmationEntries = confirmationEntries
            self.sdkVersion = sdkVersion
        }
    }

    package static let duckSlug = "duck-facts"
    private static let duckRevision = "e38232e713cc42a58cac81b8d3af9261fd1624e5"
    static let duckSDK = "1.104.25"
    private static let duckPath = "src/tools/generate-fact.ts"
    package static let production: [Review] = {
        let source = try! RaycastStoreSource(slug: duckSlug, catalog: .init(revision: duckRevision, slugs: [duckSlug]))
        return [.init(source: source, projectDigest: "1d7973428763b846d18781145b55004286d40b6ff3211ec83d9eb18e0dec62a0",
            entries: [duckPath: [
                .init("duckType", description: "Duck species", kind: .string(maximumLength: 128), required: false),
                .init("aspect", description: "Aspect of ducks", kind: .string(maximumLength: 128), required: false),
                .init("length", description: "Fact length", kind: .choice(["short", "medium", "long"]), required: false),
                .init("includeScientific", description: "Use scientific terminology", kind: .boolean, required: false)
            ]], sdkVersion: duckSDK)]
    }()

    package static func productionSource(forSlug slug: String) -> RaycastStoreSource? {
        production.first { $0.source.slug == slug }?.source
    }

    static func reviewedSDK(for source: RaycastStoreSource) -> String? {
        production.first { $0.source == source }?.sdkVersion
    }

    static func snapshot(for source: RaycastStoreSource) throws -> RaycastStoreSnapshot? {
        guard reviewedSDK(for: source) == duckSDK else { return nil }
        let treeSHA = "f666c2391accc1ce381f97e388f3d7df2e50434f"
        let data = """
        {"sha":"\(treeSHA)","truncated":false,"tree":[
        {"path":".eslintrc.json","mode":"100644","type":"blob","sha":"e6258e11d914332362f1d501cb01a7163c1cf29a","size":46},
        {"path":".gitignore","mode":"100644","type":"blob","sha":"84fc7188f5137d9f72743561e242133d2ae0d431","size":252},
        {"path":".prettierrc","mode":"100644","type":"blob","sha":"fc0f5030683fa6196d08943646300755fce2f207","size":48},
        {"path":"CHANGELOG.md","mode":"100644","type":"blob","sha":"ba9219963c04d5fb94d33d644a6c55313a08d8c9","size":91},
        {"path":"LICENSE","mode":"100644","type":"blob","sha":"bb4b81d1d2370c19c069a5224a03d6aae7934a41","size":1071},
        {"path":"README.md","mode":"100644","type":"blob","sha":"727cc9cc89963deae78fae5bb2278e3fd500e02d","size":2204},
        {"path":"assets","mode":"040000","type":"tree","sha":"81e979cd82d8bd84f85d7aa7369bbdb5636fc124"},
        {"path":"assets/duck.svg","mode":"100644","type":"blob","sha":"625ce2d54c06d530b1ea834389719961ce6d17df","size":2983},
        {"path":"assets/extension-icon.png","mode":"100644","type":"blob","sha":"c7c34093f463ff51ed6cb6ab2c97ae674b4d29be","size":139342},
        {"path":"assets/logo.png","mode":"100644","type":"blob","sha":"391bf562055c4c5c4044c3351533af77837548d1","size":282614},
        {"path":"metadata","mode":"040000","type":"tree","sha":"52ee5ecbef9000a0a48228c4b969d9325ce69498"},
        {"path":"metadata/duck-facts-1.png","mode":"100644","type":"blob","sha":"76962d823dc5d499ada5512da7d9ad7f65a1bc23","size":1143415},
        {"path":"package-lock.json","mode":"100644","type":"blob","sha":"395af8a5efc42947042da430e7b42ac37ff93373","size":118549},
        {"path":"package.json","mode":"100644","type":"blob","sha":"c3719569f193cf6fd211bd71cb90304ac6b5c4ce","size":10562},
        {"path":"src","mode":"040000","type":"tree","sha":"e5b7cf8dd5dafa1c14e70193c8f3d83dd2e69c56"},
        {"path":"src/index.tsx","mode":"100644","type":"blob","sha":"33c2265d61a38d670a9b1bd995a7864e069c06ee","size":2042},
        {"path":"src/tools","mode":"040000","type":"tree","sha":"4c2b62a23f09af7975b21030fd9a6467bf68a4b9"},
        {"path":"src/tools/generate-fact.ts","mode":"100644","type":"blob","sha":"2a050460255952588522261f2f470a31271d9425","size":2303},
        {"path":"tsconfig.json","mode":"100644","type":"blob","sha":"abb15806beca5a20e5408097fbaf39c6c7517129","size":409}
        ]}
        """
        return try .init(source: source, treeSHA: treeSHA, recursiveTreeJSON: Data(data.utf8))
    }

    // The guest never receives a transport, recipient, API key or callbacks.
    // The signed helper still consumes and produces its existing bounded JSON.
    static let adapterFiles: [RaycastStoreBuildProject.File] = [
        .init(path: "node_modules/@raycast/api/package.json", body: Data(#"{"name":"@raycast/api","type":"module","main":"index.js"}"#.utf8)),
        .init(path: "node_modules/@raycast/api/index.js", body: Data(#"""
        let ask;
        export const AI = Object.freeze({ ask(prompt, options) {
            if (!ask || options !== undefined) throw Error("AI unavailable");
            return ask(prompt);
        }});
        export function runReviewedTool(command, packet) {
            if (!packet || !packet.arguments || (packet.mode !== "probe" && packet.mode !== "complete")) throw Error("Invalid request");
            let prompt;
            ask = text => {
                if (prompt !== undefined || typeof text !== "string" || !text.length) throw Error("Invalid AI request");
                prompt = text;
                if (packet.mode === "probe") return new Promise(() => {});
                if (text !== packet.prompt || typeof packet.answer !== "string") throw Error("Unapproved AI request");
                return Promise.resolve(packet.answer);
            };
            try {
                const pending = Promise.resolve(command(packet.arguments));
                if (packet.mode === "probe") {
                    pending.catch(() => {});
                    if (prompt === undefined) throw Error("Missing reviewed AI request");
                    return prompt;
                }
                return pending.then(value => {
                    if (prompt === undefined || prompt !== packet.prompt || typeof value?.fact !== "string" ||
                        Object.keys(value).length !== 1 || value.fact !== packet.answer) throw Error("Invalid Tool output");
                    return JSON.stringify(value);
                });
            } finally { ask = undefined; }
        }
        """#.utf8))
    ]

    static func wrap(_ files: [MacOSExtensionBuild.File], entries: [String], source: RaycastStoreSource) -> [MacOSExtensionBuild.File] {
        guard reviewedSDK(for: source) == duckSDK, entries.contains(duckPath) else { return files }
        return files.flatMap { file in
            guard file.path == duckPath else { return [file] }
            return [
                .init(path: file.path, body: Data(#"""
                import command from "./__keylane-tool-generate-fact.ts";
                import { runReviewedTool } from "@raycast/api";
                export default packet => runReviewedTool(command, packet);
                """#.utf8)),
                .init(path: "src/tools/__keylane-tool-generate-fact.ts", body: file.body)
            ]
        }
    }

    package enum AIInvocation: Sendable {
        case probe
        case complete(prompt: String, answer: String)

        private static func acceptsPrompt(_ text: String) -> Bool {
            (1...4096).contains(text.utf8.count) && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) ||
                $0.properties.generalCategory == .format || $0.properties.generalCategory == .lineSeparator ||
                $0.properties.generalCategory == .paragraphSeparator }
        }

        func packet(_ arguments: [String: AIToolValue]) throws -> [String: AIToolValue] {
            switch self {
            case .probe: return ["mode": .string("probe"), "arguments": .object(arguments)]
            case .complete(let prompt, let answer):
                guard Self.acceptsPrompt(prompt), (1...4096).contains(answer.utf8.count) else { throw AIToolContractError.invalidResult }
                return ["mode": .string("complete"), "arguments": .object(arguments), "prompt": .string(prompt), "answer": .string(answer)]
            }
        }

        func validateResult(_ result: String) throws {
            switch self {
            case .probe:
                guard Self.acceptsPrompt(result) else { throw AIToolContractError.invalidResult }
            case .complete(_, let answer):
                guard let value = try? AIToolValue.arguments(result), value == ["fact": .string(answer)] else {
                    throw AIToolContractError.invalidResult
                }
            }
        }
    }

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
        let requiresReviewedAI: Bool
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
            guard names.insert(name).inserted, files.contains(path), path == (review.exposesAI ? "src/tools/" : "src/") + name + "." + (path as NSString).pathExtension,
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
