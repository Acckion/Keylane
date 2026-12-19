import Foundation


extension RaycastStoreSourcePackage {
    /// pnpm 9 single-importer registry graph. Flatten only unambiguous versions.
    static func projectPNPMLock(_ data: Data) throws -> Data {
        let invalid = Failure.invalidDependencyLock
        guard data.count <= 2 << 20, let text = String(data: data, encoding: .utf8) else { throw invalid }
        func map(_ node: LockField?) throws -> [String: LockField] {
            guard let node, node.string == nil else { throw invalid }
            return node.children
        }
        let document = try LockField.parse(text)
        let lock = try map(document)
        guard lock["lockfileVersion"]?.string == "9.0",
              Set(lock.keys).isSubset(of: ["lockfileVersion", "settings", "importers", "packages", "snapshots"])
        else { throw invalid }
        let importers = try map(lock["importers"])
        let importer = try map(importers["."])
        let records = try map(lock["packages"])
        let snapshots = try map(lock["snapshots"])
        let fields = ["dependencies", "optionalDependencies", "devDependencies"]
        guard importers.count == 1, Set(importer.keys).isSubset(of: fields),
              records.count <= 4096, Set(records.keys) == Set(snapshots.keys) else { throw invalid }
        var packages = [String: [String: Any]]()
        var versions = [String: String]()
        for (id, node) in records {
            guard let split = id.lastIndex(of: "@") else { throw invalid }
            let name = String(id[..<split]), version = String(id[id.index(after: split)...])
            let record = try map(node)
            let resolution = try map(record["resolution"])
            guard let base = name.split(separator: "/").last, versions[name] == nil,
                  !version.contains("("), resolution.count == 1, let digest = resolution["integrity"]?.string,
                  Set(record.keys).isSubset(of: ["resolution", "engines", "hasBin", "deprecated", "license"])
            else { throw invalid }
            versions[name] = version
            packages["node_modules/" + name] = [
                "version": version, "integrity": digest,
                "resolved": "https://registry.npmjs.org/\(name)/-/\(base)-\(version).tgz"
            ]
        }
        func edges(_ group: LockField?, root: Bool) throws -> [String: String] {
            var result = [String: String]()
            for (name, node) in try map(group) {
                let spec: String?
                let reference: String?
                if root {
                    let entry = try map(node)
                    guard entry.count == 2 else { throw invalid }
                    spec = entry["specifier"]?.string
                    reference = entry["version"]?.string
                } else {
                    spec = node.string
                    reference = spec
                }
                guard let spec, let reference, versions[name] == reference else { throw invalid }
                result[name] = spec
            }
            return result
        }
        var root = [String: Any]()
        for field in fields where importer[field] != nil {
            root[field] = try edges(importer[field], root: true)
        }
        packages[""] = root
        for (name, version) in versions {
            let entry = try map(snapshots[name + "@" + version])
            guard Set(entry.keys).isSubset(of: fields.prefix(2)) else { throw invalid }
            for field in entry.keys {
                packages["node_modules/" + name]?[field] = try edges(entry[field], root: false)
            }
        }
        let result = try JSONSerialization.data(withJSONObject: ["lockfileVersion": 3, "packages": packages],
                                                options: [.sortedKeys, .withoutEscapingSlashes])
        guard result.count <= 2 << 20 else { throw invalid }
        return result
    }
}

// Only the two-space, mapping-only subset emitted by pnpm. Reject duplicate keys,
// aliases, arbitrary flow syntax and nested/ambiguous resolutions.
private final class LockField {
    var children = [String: LockField]()
    let string: String?
    init(_ string: String? = nil) { self.string = string }

    static func parse(_ text: String) throws -> LockField {
        let invalid = RaycastStoreSourcePackage.Failure.invalidDependencyLock
        let root = LockField()
        var parents = [root]
        func scalar(_ token: Substring) throws -> String {
            var token = token
            if let quote = token.first, quote == "'" || quote == "\"" {
                guard token.count >= 2, token.last == quote else { throw invalid }
                token = token.dropFirst().dropLast()
            }
            guard !token.isEmpty, token.utf8.count <= 2048,
                  !token.contains(where: { "'\"\\{}[]&!#".contains($0) }) else { throw invalid }
            return String(token)
        }
        let lines = text.split(whereSeparator: \.isNewline)
        guard lines.count <= 65536 else { throw invalid }
        for line in lines {
            let spaces = line.prefix(while: { $0 == " " }).count
            let depth = spaces / 2
            guard spaces.isMultiple(of: 2), depth <= 5, depth < parents.count,
                  !line.contains("\t"), let colon = line.firstIndex(of: ":") else { throw invalid }
            let name = try scalar(line.dropFirst(spaces).prefix(upTo: colon))
            let parent = parents[depth]
            guard parent.children[name] == nil else { throw invalid }
            parents.removeLast(parents.count - depth - 1)
            let value = line[line.index(after: colon)...].drop(while: { $0 == " " })
            if value.isEmpty {
                let child = LockField()
                parent.children[name] = child
                parents.append(child)
            } else if value == "{}" {
                parent.children[name] = LockField()
            } else if name == "resolution", value.hasPrefix("{integrity: "), value.last == "}" {
                let child = LockField()
                child.children["integrity"] = LockField(try scalar(value.dropFirst(12).dropLast()))
                parent.children[name] = child
            } else {
                parent.children[name] = LockField(try scalar(value))
            }
        }
        return root
    }
}
