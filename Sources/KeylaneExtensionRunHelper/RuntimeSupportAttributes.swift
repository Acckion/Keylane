import Foundation
import KeylaneBootstrapWire

/// One virtual owner per installation. Mode bits cannot grant host file access.
struct RuntimeSupportAttributes {
    var values: [String: SupportFileAttributes] = [:]

    func allows(_ path: String, _ bits: Int) -> Bool {
        guard let item = values[path] else { return true }
        return item.mode & bits == bits
    }

    func traversable(_ path: String, changingParent: Bool = false) -> Bool {
        guard path == "/support" || path.hasPrefix("/support/"), path.utf8.count <= 256 else { return false }
        for (key, value) in values where path.hasPrefix(key + "/") {
            if value.mode & 0o100 == 0 { return false }
            if changingParent && value.mode & 0o200 == 0 {
                let suffix = path.dropFirst(key.count + 1)
                if !suffix.contains("/") { return false }
            }
        }
        return true
    }

    private func initial(directory: Bool, now: Double) -> SupportFileAttributes {
        SupportFileAttributes(mode: directory ? 0o700 : 0o600, atimeMs: now, mtimeMs: now,
                              ctimeMs: now, birthtimeMs: now)
    }

    mutating func change(_ op: String, path: String, first: Double, second: Double,
                         files: [String: Data], cacheEnabled: Bool) -> String? {
        guard RuntimeSupportMutation.allowed(path, cacheEnabled: cacheEnabled), traversable(path) else { return "EACCES" }
        let directory = files[path] == nil
        if directory && !files.keys.contains(where: { $0.hasPrefix(path + "/") }) { return "ENOENT" }
        guard values[path] != nil || values.count < 32 else { return "ENOSPC" }
        let now = Date().timeIntervalSince1970 * 1000
        var item = values[path] ?? initial(directory: directory, now: now)
        switch op {
        case "chmod":
            guard let mode = Int(exactly: first), (0...0o7777).contains(mode), second == 0 else { return "EINVAL" }
            item.mode = mode
        case "utimes":
            guard abs(first) <= 8_640_000_000_000, abs(second) <= 8_640_000_000_000 else { return "EINVAL" }
            item.atimeMs = (first * 1_000_000).rounded() / 1000
            item.mtimeMs = (second * 1_000_000).rounded() / 1000
        default: return "EINVAL"
        }
        item.ctimeMs = now
        values[path] = item
        return nil
    }

    mutating func wrote(_ path: String, directory: Bool = false) {
        guard values[path] != nil || values.count < 32 else { return }
        let now = Date().timeIntervalSince1970 * 1000
        var item = values[path] ?? initial(directory: directory, now: now)
        item.mtimeMs = now
        item.ctimeMs = now
        values[path] = item
    }

    mutating func prune(_ files: [String: Data]) {
        values = values.filter { key, _ in files[key] != nil || files.keys.contains { $0.hasPrefix(key + "/") } }
    }

    func listing(_ path: String, _ entry: NSDictionary) -> NSDictionary {
        let result = entry.mutableCopy() as! NSMutableDictionary
        let folder = entry["kind"] as? String == "directory"
        // Legacy snapshots and implicit directories have no persisted times.
        // Project stable defaults without consuming the metadata quota.
        let item = values[path] ?? initial(directory: folder, now: 0)
        result["mode"] = item.mode | (folder ? 0o040000 : 0o100000)
        // Match the virtual account in MacOSNodeOS.userInfo().
        result["uid"] = -1
        result["gid"] = -1
        result["atimeMs"] = item.atimeMs
        result["mtimeMs"] = item.mtimeMs
        result["ctimeMs"] = item.ctimeMs
        result["birthtimeMs"] = item.birthtimeMs
        if folder {
            result["size"] = 0
            if item.mode & 0o400 == 0 { result.removeObject(forKey: "entries") }
        }
        return result
    }
}
