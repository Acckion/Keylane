import Foundation

extension RaycastStoreSourcePackage {
    /// A single workspace using the default registry. Never invoke Bun, resolve
    /// floating versions or interpret executable project configuration.
    static func projectBunLock(_ bytes: Data) throws -> Data {
        struct Header: Decodable { let lockfileVersion: Int }
        let invalid = Failure.invalidDependencyLock
        guard bytes.count <= 2 << 20,
              let header = try? JSONDecoder().decode(Header.self, from: bytes),
              header.lockfileVersion == 1,
              let lock = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              Set(lock.keys).isSubset(of: ["lockfileVersion", "configVersion", "workspaces", "packages"]),
              let workspaces = lock["workspaces"] as? [String: [String: Any]],
              workspaces.count == 1, let root = workspaces[""],
              let entries = lock["packages"] as? [String: [Any]], entries.count <= 4096
        else { throw invalid }
        var packages = ["": root]
        for (key, tuple) in entries {
            guard tuple.count == 4, let identifier = tuple[0] as? String,
                  let separator = identifier.lastIndex(of: "@"),
                  let registry = tuple[1] as? String, registry.isEmpty,
                  var attributes = tuple[2] as? [String: Any],
                  let integrity = tuple[3] as? String,
                  let path = bunInstallationPath(key, leaf: String(identifier[..<separator]))
            else { throw invalid }
            let version = String(identifier[identifier.index(after: separator)...])
            let name = String(identifier[..<separator])
            guard let base = name.split(separator: "/").last, packages[path] == nil,
                  attributes["resolved"] == nil, attributes["integrity"] == nil,
                  attributes["version"] == nil, attributes["optionalPeers"] == nil,
                  attributes["libc"] == nil else { throw invalid }
            attributes["version"] = version
            attributes["resolved"] = "https://registry.npmjs.org/\(name)/-/\(base)-\(version).tgz"
            attributes["integrity"] = integrity
            packages[path] = attributes
        }
        let projected = try JSONSerialization.data(withJSONObject: ["lockfileVersion": 3, "packages": packages],
                                                   options: [.sortedKeys, .withoutEscapingSlashes])
        guard projected.count <= 2 << 20 else { throw invalid }
        return projected
    }

    // The existing dependency plan checks names, parent existence, depths,
    // integrity, versions and canonical URLs after this path translation.
    private static func bunInstallationPath(_ key: String, leaf: String) -> String? {
        guard key.utf8.count <= 1024 else { return nil }
        var parts = key.split(separator: "/", omittingEmptySubsequences: false).makeIterator()
        var names = [String]()
        while let first = parts.next() {
            guard !first.isEmpty else { return nil }
            if first.hasPrefix("@") {
                guard let second = parts.next(), !second.isEmpty else { return nil }
                names.append("\(first)/\(second)")
            } else {
                names.append(String(first))
            }
        }
        guard names.last == leaf else { return nil }
        return "node_modules/" + names.joined(separator: "/node_modules/")
    }
}
