import Foundation
import JavaScriptCore

/// Only enumerates keys in a per-invocation virtual map; never touches the host filesystem.
func virtualDirectoryEntries(_ input: JSValue, root: String, files: [String: Data], limit: Int) -> NSDictionary? {
    guard input.isString, let path = input.toString(), path.utf8.count <= limit,
          path == root || path.hasPrefix(root + "/"), !path.contains("\\"), !path.contains("\0") else { return nil }
    let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
    guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
    if let file = files[path] { return ["kind": "file", "size": file.count] }
    let prefix = path + "/"
    var names: [String: Bool] = [:]
    for key in files.keys where key.hasPrefix(prefix) {
        let rest = key.dropFirst(prefix.count)
        guard !rest.isEmpty else { continue }
        let item = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let name = String(item[0]), isDirectory = item.count > 1
        if names[name] == nil || !isDirectory { names[name] = isDirectory }
    }
    guard path == root || files[prefix] != nil || !names.isEmpty else { return nil }
    let entries = names.keys.sorted().map { ["name": $0, "directory": names[$0] == true] as NSDictionary }
    return ["kind": "directory", "entries": entries]
}
