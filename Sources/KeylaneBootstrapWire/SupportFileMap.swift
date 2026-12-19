import Foundation

/// Explicit directories use a trailing slash and no payload. Legacy maps can
/// still describe implicit directories through their descendant file keys.
package enum SupportFileMap {
    package static func isValid(_ files: [String: Data]) -> Bool {
        guard files.count <= 32 else { return false }
        var remaining = 32 * 1024
        for (key, data) in files {
            let directory = key.hasSuffix("/")
            let path = directory ? String(key.dropLast()) : key
            guard path.hasPrefix("/support/"), path.utf8.count <= 256,
                  !path.contains("\\"), !path.contains("\0"),
                  !directory || (data.isEmpty && files[path] == nil),
                  data.count <= remaining else { return false }
            let components = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return false }
            if !directory && files.keys.contains(where: { $0.hasPrefix(path + "/") }) { return false }
            remaining -= data.count
        }
        return true
    }
}

/// Virtual owner attributes. File type is derived from the map, never supplied by a guest.
package struct SupportFileAttributes: Codable, Sendable, Equatable {
    package var mode: Int
    package var atimeMs: Double
    package var mtimeMs: Double
    package var ctimeMs: Double
    package var birthtimeMs: Double

    package init(mode: Int, atimeMs: Double, mtimeMs: Double, ctimeMs: Double, birthtimeMs: Double) {
        self.mode = mode
        self.atimeMs = atimeMs
        self.mtimeMs = mtimeMs
        self.ctimeMs = ctimeMs
        self.birthtimeMs = birthtimeMs
    }
}

extension SupportFileMap {
    package static func isValid(_ files: [String: Data], metadata: [String: SupportFileAttributes]) -> Bool {
        guard isValid(files), metadata.count <= 32 else { return false }
        return metadata.allSatisfy { path, item in
            path.hasPrefix("/support/") && !path.hasSuffix("/") && path.utf8.count <= 256 &&
            (files[path] != nil || files.keys.contains { $0.hasPrefix(path + "/") }) &&
            (0...0o7777).contains(item.mode) &&
            [item.atimeMs, item.mtimeMs, item.ctimeMs, item.birthtimeMs].allSatisfy {
                $0.isFinite && abs($0) <= 8_640_000_000_000_000
            }
        }
    }
}
