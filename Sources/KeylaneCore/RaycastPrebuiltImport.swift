import Darwin
import Foundation

/// Offline inbox only. Imported bytes are untrusted and never become store receipts.
public enum RaycastPrebuiltImport {
    public struct Item: Encodable, Sendable {
        public let name: String
        public let title: String
        public let commands: [String]
    }

    private struct Manifest: Decodable {
        struct Command: Decodable { let name: String; let title: String }
        let name: String
        let title: String?
        let platforms: [String]?
        let commands: [Command]
    }

    private enum Failure: LocalizedError {
        case invalid, budget, conflict, output
        var errorDescription: String? {
            switch self {
            case .output: return "Unable to write the imported files."
            case .invalid: return "Invalid or unsupported prebuilt extension."
            case .budget: return "Extension import limit exceeded."
            case .conflict: return "Could not publish import. Check the destination and existing items."
            }
        }
    }

    public static func folder(_ source: URL, into destination: URL) throws -> Item {
        _ = try PrebuiltDirectory(url: destination)
        var remaining = 64 << 20
        return try stage(PrebuiltDirectory(url: source), into: destination, remaining: &remaining)
    }

    public static func raycast(config: URL, into destination: URL) throws -> [Item] {
        let root = try PrebuiltDirectory(url: config)
        _ = try PrebuiltDirectory(url: destination)
        var remaining = 512 << 20
        var imported = [Item]()
        for channel in ["raycast", "raycast-x"] {
            guard let extensions = try? root.directory(channel).directory("extensions") else { continue }
            for child in try extensions.names(limit: 4096).sorted() where !child.hasPrefix(".") {
                guard remaining > 0 else { throw Failure.budget }
                // A malformed sibling must not suppress a valid one in the other channel.
                do {
                    let candidate = try extensions.directory(child)
                    imported.append(try stage(candidate, into: destination, remaining: &remaining))
                } catch Failure.output {
                    throw Failure.output
                } catch {
                    continue
                }
            }
        }
        return imported.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private static func stage(_ root: PrebuiltDirectory, into destination: URL, remaining: inout Int) throws -> Item {
        let data = try root.read("package.json", limit: min(remaining, 1 << 20))
        remaining -= data.count
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        let name = manifest.name
        guard !name.isEmpty, !name.hasPrefix("."), name.utf8.count <= 255,
              !name.contains("/"), !name.contains("\\"), !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              manifest.commands.count <= 256,
              manifest.platforms?.contains(where: { $0.lowercased() == "macos" }) ?? true else { throw Failure.invalid }
        let fm = FileManager.default
        let target = destination.appendingPathComponent(name, isDirectory: true)
        guard !fm.fileExists(atPath: target.path) else { throw Failure.conflict }
        let names = Set(try root.names(limit: 8192))
        var seen = Set<String>()
        let commands = try manifest.commands.compactMap { command -> String? in
            let key = command.name
            guard !key.isEmpty, !key.hasPrefix("."), !key.contains("/"), !key.contains("\\"),
                  !key.utf8.contains(0), seen.insert(key.lowercased()).inserted else { throw Failure.invalid }
            return names.contains(key + ".js") ? key : nil
        }
        guard !commands.isEmpty else { throw Failure.invalid }

        func write(_ operation: () throws -> Void) throws {
            do { try operation() } catch { throw Failure.output }
        }
        let temporary = destination.appendingPathComponent(".import-" + UUID().uuidString, isDirectory: true)
        try write { try fm.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
        defer { try? fm.removeItem(at: temporary) }
        var bytes = min(remaining, (64 << 20) - data.count)
        var entries = 8192
        func copy(_ parent: PrebuiltDirectory, _ component: String, to output: URL, depth: Int) throws {
            guard depth <= 32, entries > 0 else { throw Failure.budget }
            entries -= 1
            let url = output.appendingPathComponent(component)
            if try parent.isDirectory(component) {
                guard depth > 0 || ["assets", "node_modules"].contains(component) else { throw Failure.invalid }
                let child = try parent.directory(component)
                try write { try fm.createDirectory(at: url, withIntermediateDirectories: false) }
                for entry in try child.names(limit: entries) where !entry.lowercased().hasSuffix(".map") {
                    try copy(child, entry, to: url, depth: depth + 1)
                }
            } else {
                guard depth > 0 || component.hasSuffix(".js") else { throw Failure.invalid }
                let payload = try parent.read(component, limit: bytes)
                bytes -= payload.count
                remaining -= payload.count
                try write { try payload.write(to: url, options: .withoutOverwriting) }
            }
        }
        try write { try data.write(to: temporary.appendingPathComponent("package.json"), options: .withoutOverwriting) }
        for command in commands { try copy(root, command + ".js", to: temporary, depth: 0) }
        for directory in ["assets", "node_modules"] where names.contains(directory) {
            try copy(root, directory, to: temporary, depth: 0)
        }
        guard renamex_np(temporary.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? Failure.conflict : Failure.output
        }
        return Item(name: name, title: manifest.title ?? name, commands: commands)
    }
}
