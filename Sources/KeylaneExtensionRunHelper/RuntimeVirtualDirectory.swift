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

func bindVirtualReads(to api: JSValue, name: String, lookup: @escaping (JSValue) -> Data?) {
    let read: @convention(block) (JSValue, Bool) -> NSObject? = { path, text in
        guard let data = lookup(path) else { return nil }
        if text { return String(decoding: data, as: UTF8.self) as NSString }
        return data.map { NSNumber(value: $0) } as NSArray
    }
    func safeInteger(_ value: JSValue) -> Int? {
        guard value.isNumber else { return nil }
        let number = value.toDouble()
        guard number >= 0, number <= 9_007_199_254_740_991 else { return nil }
        return Int(exactly: number)
    }
    let range: @convention(block) (JSValue, JSValue, JSValue) -> NSArray? = { path, start, length in
        guard let offset = safeInteger(start), let count = safeInteger(length), count > 0,
              let data = lookup(path) else { return nil }
        guard offset < data.count else { return NSArray() }
        let size = min(count, data.count - offset)
        return data.dropFirst(offset).prefix(size).map { NSNumber(value: $0) } as NSArray
    }
    api.setObject(read, forKeyedSubscript: name as NSString)
    api.setObject(range, forKeyedSubscript: (name + "Range") as NSString)
}
