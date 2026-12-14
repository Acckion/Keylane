import Foundation

extension RaycastStoreSourcePackage {
    /// Yarn Classic registry records only. Selectors identify exact lock entries,
    /// never candidates for a fresh semver resolution. No Yarn configuration runs.
    static func projectYarnLock(_ bytes: Data, manifest: Data) throws -> Data {
        let invalid = Failure.invalidDependencyLock
        guard bytes.count <= 2 << 20, let text = String(data: bytes, encoding: .utf8),
              let root = try? JSONSerialization.jsonObject(with: manifest) as? [String: Any],
              root["resolutions"] == nil, root["workspaces"] == nil else { throw invalid }
        let fields = ["dependencies", "optionalDependencies", "devDependencies", "peerDependencies", "peerDependenciesMeta"]
        let entries = try YarnClassic.parse(text)
        var packages = ["": root.filter { fields.contains($0.key) }]
        var queue = [""], cursor = 0, remainingEdges = 32768, remainingSize = 2 << 20
        var placed = [String: Int]()
        while cursor < queue.count {
            let parent = queue[cursor]
            cursor += 1
            guard let attributes = packages[parent] else { throw invalid }
            for field in fields.prefix(4) {
                guard let requirements = attributes[field] as? [String: String] else { continue }
                remainingEdges -= requirements.count
                guard remainingEdges >= 0 else { throw invalid }
                for (name, spec) in requirements.sorted(by: { $0.key < $1.key }) {
                    guard name.utf8.count <= 214, spec.utf8.count <= 512,
                          let entry = entries[name + "@" + spec], entry.name == name else { throw invalid }
                    // Reserve direct roots first. Only share the root installation
                    // for identical selector groups. Put conflicts below the requester.
                    let top = "node_modules/" + name
                    let path = placed[top] == nil || placed[top] == entry.id ? top : parent + "/" + top
                    guard path.utf8.count <= 1024, !path.hasPrefix("/") else { throw invalid }
                    if let previous = placed[path] {
                        guard previous == entry.id else { throw invalid }
                        continue
                    }
                    remainingSize -= entry.size + path.utf8.count
                    guard remainingSize >= 0, placed.count < 4096 else { throw invalid }
                    placed[path] = entry.id
                    packages[path] = entry.attributes
                    queue.append(path)
                }
            }
        }
        let data = try JSONSerialization.data(withJSONObject: ["lockfileVersion": 3, "packages": packages],
                                               options: [.sortedKeys, .withoutEscapingSlashes])
        guard data.count <= 2 << 20 else { throw invalid }
        // Reject shadowing by a different nested version even if both satisfy the range.
        let plan = try RaycastStoreDependencyPlan(lockJSON: data)
        for edge in plan.rootEdges + plan.nodes.flatMap(\.edges) {
            guard let target = edge.targetPath, let id = placed[target],
                  entries[edge.name + "@" + edge.requestedVersion]?.id == id else { throw invalid }
        }
        return data
    }
}

private enum YarnClassic {
    struct Record {
        let id: Int
        let name: String
        let attributes: [String: Any]
        let size: Int
    }
    static let invalid = RaycastStoreSourcePackage.Failure.invalidDependencyLock

    static func parse(_ text: String) throws -> [String: Record] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n")
        guard lines.count <= 65536 else { throw invalid }
        var index = 0, header = false, records = [String: Record]()
        var identities = Set<String>()
        while index < lines.count && lines[index].hasPrefix("#") {
            if lines[index] == "# yarn lockfile v1" { header = true }
            index += 1
        }
        guard header else { throw invalid }
        while index < lines.count {
            let line = lines[index]
            guard line.last == ":", line.utf8.count <= 16384, !line.hasPrefix(" ") else { throw invalid }
            let selectors = try String(line.dropLast()).components(separatedBy: ", ").map { try token($0) }
            guard let first = selectors.first, let separator = first.lastIndex(of: "@") else { throw invalid }
            let name = String(first[..<separator])
            guard name.utf8.count <= 214, name != "node_modules",
                  name.range(of: #"^(?:@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*\z"#, options: .regularExpression) != nil,
                  let base = name.split(separator: "/").last else { throw invalid }
            index += 1
            var values = [String: String](), groups = [String: [String: String]]()
            while index < lines.count && lines[index].hasPrefix("  ") {
                let field = String(lines[index].dropFirst(2))
                index += 1
                if field == "dependencies:" || field == "optionalDependencies:" {
                    let group = String(field.dropLast())
                    guard groups[group] == nil else { throw invalid }
                    var deps = [String: String]()
                    while index < lines.count && lines[index].hasPrefix("    ") {
                        let (key, requirement) = try pair(String(lines[index].dropFirst(4)))
                        guard deps.updateValue(requirement, forKey: key) == nil else { throw invalid }
                        index += 1
                    }
                    guard !deps.isEmpty else { throw invalid }
                    groups[group] = deps
                } else {
                    let (key, value) = try pair(field)
                    guard ["version", "resolved", "integrity"].contains(key),
                          values.updateValue(value, forKey: key) == nil else { throw invalid }
                }
            }
            guard let version = values["version"], version.utf8.count <= 64,
                  identities.insert(name + "@" + version).inserted, identities.count <= 4096,
                  let resolved = values["resolved"], let sri = values["integrity"],
                  sri.hasPrefix("sha512-"), let digest = Data(base64Encoded: String(sri.dropFirst(7))),
                  digest.count == 64, "sha512-" + digest.base64EncodedString() == sri else { throw invalid }
            let parts = resolved.components(separatedBy: "#")
            let suffix = "/\(name)/-/\(base)-\(version).tgz"
            let canonical = "https://registry.npmjs.org" + suffix
            guard parts.count == 1 || (parts.count == 2 && parts[1].range(of: #"^[0-9a-f]{40}\z"#, options: .regularExpression) != nil),
                  parts[0] == canonical || parts[0] == "https://registry.yarnpkg.com" + suffix else { throw invalid }
            var attributes: [String: Any] = ["resolved": canonical, "integrity": sri, "version": version]
            for (key, value) in groups { attributes[key] = value }
            let record = Record(id: index, name: name, attributes: attributes,
                                size: try JSONSerialization.data(withJSONObject: attributes).count)
            for selector in selectors {
                guard selector.hasPrefix(name + "@"), selector.count > name.count + 1,
                      !selector.contains(":"), !selector.dropFirst(name.count + 1).contains("@"),
                      records.count < 32768, records.updateValue(record, forKey: selector) == nil else { throw invalid }
            }
        }
        return records
    }

    private static func pair(_ line: String) throws -> (String, String) {
        guard let space = line.firstIndex(of: " ") else { throw invalid }
        return try (token(String(line[..<space])), token(String(line[line.index(after: space)...])))
    }

    private static func token(_ raw: String) throws -> String {
        let quoted = raw.first == "\"" && raw.last == "\""
        let value = quoted ? String(raw.dropFirst().dropLast()) : raw
        guard !value.isEmpty, value.utf8.count <= 768,
              value.utf8.allSatisfy({ (32...126).contains($0) }),
              !value.contains("\""), !value.contains("\\"), !value.contains(","),
              quoted || !value.contains(" ") else { throw invalid }
        return value
    }
}
