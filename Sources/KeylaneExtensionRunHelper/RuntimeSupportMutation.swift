import Foundation

// Operates exclusively on the per-invocation support dictionary, never on disk.
enum RuntimeSupportMutation {
    static func allowed(_ key: String, cacheEnabled: Bool) -> Bool {
        let parts = key.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        return key.hasPrefix("/support/") && key.utf8.count <= 256 &&
            !key.contains("\\") && !key.contains("\0") &&
            parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." } &&
            (!cacheEnabled || !(key + "/").contains("/cache/entries.json/"))
    }
    private static func hasChildren(_ key: String, _ files: [String: Data]) -> Bool {
        files.keys.contains { $0.hasPrefix(key + "/") }
    }
    static func hasFileAncestor(_ key: String, _ files: [String: Data]) -> Bool {
        var parent = (key as NSString).deletingLastPathComponent
        while parent != "/support" && parent != "/" && !parent.isEmpty {
            if files[parent] != nil { return true }
            parent = (parent as NSString).deletingLastPathComponent
        }
        return false
    }
    private static func sourceError(_ key: String, _ files: [String: Data]) -> String? {
        if hasFileAncestor(key, files) { return "ENOTDIR" }
        if hasChildren(key, files) { return "EISDIR" }
        if files[key] == nil { return "ENOENT" }
        return nil
    }
    static func writableFile(_ path: String, files: [String: Data], cacheEnabled: Bool) -> Bool {
        allowed(path, cacheEnabled: cacheEnabled) && !hasFileAncestor(path, files) &&
            !hasChildren(path, files) && (files[path] != nil || files.count < 32)
    }

    static func directory(_ op: String, _ path: String, recursive: Bool, force: Bool,
                          files: inout [String: Data], cacheEnabled: Bool) -> String? {
        guard allowed(path, cacheEnabled: cacheEnabled) else { return "EACCES" }
        if hasFileAncestor(path, files) { return "ENOTDIR" }
        let marker = path + "/"
        switch op {
        case "mkdir", "mkdtemp":
            if files[path] != nil { return "EEXIST" }
            if hasChildren(path, files) {
                return op == "mkdir" && recursive ? nil : "EEXIST"
            }
            // Collect missing parents before mutation so quota failure leaves no partial tree.
            var additions = [marker]
            var parent = (path as NSString).deletingLastPathComponent
            while parent != "/support" && !hasChildren(parent, files) {
                guard recursive || op == "mkdtemp" else { return "ENOENT" }
                additions.append(parent + "/")
                parent = (parent as NSString).deletingLastPathComponent
            }
            guard files.count + additions.count <= 32 else { return "ENOSPC" }
            for key in additions { files[key] = Data() }
        case "rm", "rmdir":
            if cacheEnabled && path.hasSuffix("/cache") { return "EACCES" }
            if files[path] != nil {
                guard op == "rm" else { return "ENOTDIR" }
                return unlink(path, files: &files, cacheEnabled: cacheEnabled)
            }
            let keys = files.keys.filter { $0.hasPrefix(marker) }
            if keys.isEmpty { return op == "rm" && force ? nil : "ENOENT" }
            if !recursive {
                if op == "rm" { return "EISDIR" }
                if keys.contains(where: { $0 != marker }) { return "ENOTEMPTY" }
            }
            for key in keys {
                let child = key.hasSuffix("/") ? String(key.dropLast()) : key
                guard allowed(child, cacheEnabled: cacheEnabled) else { return "EACCES" }
            }
            for key in keys { files.removeValue(forKey: key) }
        default:
            return "ENOSYS"
        }
        return nil
    }

    static func unlink(_ key: String, files: inout [String: Data], cacheEnabled: Bool) -> String? {
        guard allowed(key, cacheEnabled: cacheEnabled) else { return "EACCES" }
        if let error = sourceError(key, files) { return error }
        files.removeValue(forKey: key)
        return nil
    }
    static func rename(_ source: String, _ target: String, files: inout [String: Data], cacheEnabled: Bool) -> String? {
        guard allowed(source, cacheEnabled: cacheEnabled) else { return "EACCES" }
        if let error = sourceError(source, files) { return error }
        guard allowed(target, cacheEnabled: cacheEnabled) else { return "EACCES" }
        if source == target { return nil }
        if hasFileAncestor(target, files) { return "ENOTDIR" }
        if hasChildren(target, files) { return "EISDIR" }
        let parent = (target as NSString).deletingLastPathComponent
        if parent != "/support" && !hasChildren(parent, files) { return "ENOENT" }
        let value = files[source]!
        files.removeValue(forKey: source)
        files[target] = value
        return nil
    }
}
