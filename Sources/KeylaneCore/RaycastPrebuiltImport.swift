import Darwin
import Foundation

/// Offline inbox only. Imported bytes are untrusted and never become store receipts.
public enum RaycastPrebuiltImport {
    public struct Item: Encodable, Sendable, Hashable {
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
        try raycast(config: config, into: destination, selected: nil)
    }

    package static func raycast(config: URL, into destination: URL, selected: Set<Item>?) throws -> [Item] {
        if selected?.isEmpty == true { return [] }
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
                    imported.append(try stage(candidate, into: destination, remaining: &remaining, selected: selected))
                    if imported.count == selected?.count { break }
                } catch Failure.output {
                    throw Failure.output
                } catch {
                    continue
                }
            }
        }
        return imported.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    #if KEYLANE_LOCAL_STORE_TEST
    static func downloaded(_ root: PrebuiltDirectory, slug: String, into inbox: URL) throws -> Item {
        var remaining = 32 << 20
        return try stage(root, into: inbox, remaining: &remaining, expectedName: slug)
    }
    #endif

    private static func stage(_ root: PrebuiltDirectory, into destination: URL, remaining: inout Int,
                              selected: Set<Item>? = nil, expectedName: String? = nil) throws -> Item {
        let fm = FileManager.default
        func write(_ operation: () throws -> Void) throws {
            do { try operation() } catch { throw Failure.output }
        }
        let temporary = destination.appendingPathComponent(".import-" + UUID().uuidString, isDirectory: true)
        var created = false
        defer { if created { try? fm.removeItem(at: temporary) } }
        let item = try inspect(root, remaining: &remaining, strict: expectedName != nil, checkName: { name in
            if let expectedName, !name.utf8.elementsEqual(expectedName.utf8) { throw Failure.invalid }
            guard !fm.fileExists(atPath: destination.appendingPathComponent(name).path) else { throw Failure.conflict }
        }, selected: selected) { path, payload in
            if !created {
                try write { try fm.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
                created = true
            }
            let url = temporary.appendingPathComponent(path)
            try write {
                if let payload { try payload.write(to: url, options: .withoutOverwriting) }
                else { try fm.createDirectory(at: url, withIntermediateDirectories: false) }
            }
        }
        let target = destination.appendingPathComponent(item.name, isDirectory: true)
        if expectedName != nil { try Task.checkCancellation() }
        guard renamex_np(temporary.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? Failure.conflict : Failure.output
        }
        created = false
        return item
    }

    static func metadata(_ root: PrebuiltDirectory, remaining: inout Int, strict: Bool = false,
                         checkName: (String) throws -> Void) throws -> (item: Item, data: Data, names: Set<String>) {
        let data = try root.read("package.json", limit: min(remaining, 1 << 20))
        remaining -= data.count
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        let name = manifest.name
        guard !name.isEmpty, !name.hasPrefix("."), name.utf8.count <= 255,
              !name.contains("/"), !name.contains("\\"), !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              manifest.commands.count <= 256,
              manifest.platforms?.contains(where: { $0.lowercased() == "macos" }) ?? true else { throw Failure.invalid }
        try checkName(name)
        let names = Set(try root.names(limit: 8192))
        if strict && names.contains("src") { throw Failure.invalid }
        var seen = Set<String>()
        let commands = try manifest.commands.compactMap { command -> String? in
            let key = command.name
            guard !key.isEmpty, !key.hasPrefix("."), !key.contains("/"), !key.contains("\\"),
                  !key.utf8.contains(0), seen.insert(key.lowercased()).inserted else { throw Failure.invalid }
            return names.contains(key + ".js") ? key : nil
        }
        guard !commands.isEmpty else { throw Failure.invalid }

        for command in commands {
            guard try !root.isDirectory(command + ".js") else { throw Failure.invalid }
        }
        return (Item(name: name, title: manifest.title ?? name, commands: commands), data, names)
    }

    // Import and compilation inspect the same descriptor-relative tree. Recheck on every use.
    static func inspect(_ root: PrebuiltDirectory, remaining: inout Int, strict: Bool = false,
                        checkName: (String) throws -> Void,
                        selected: Set<Item>? = nil, includeDependencies: Bool = true, visit: (String, Data?) throws -> Void) throws -> Item {
        let (item, data, names) = try metadata(root, remaining: &remaining, strict: strict, checkName: checkName)
        guard selected?.contains(item) ?? true else { throw Failure.invalid }
        var bytes = min(remaining, (64 << 20) - data.count)
        var entries = 8192
        func copy(_ parent: PrebuiltDirectory, _ component: String, to output: String, depth: Int) throws {
            guard depth <= 32, entries > 0 else { throw Failure.budget }
            entries -= 1
            let path = output + component
            if try parent.isDirectory(component) {
                guard depth > 0 || ["assets", "node_modules"].contains(component) else { throw Failure.invalid }
                let child = try parent.directory(component)
                try visit(path, nil)
                for entry in try child.names(limit: entries) where !entry.lowercased().hasSuffix(".map") {
                    try copy(child, entry, to: path + "/", depth: depth + 1)
                }
            } else {
                guard depth > 0 || component.hasSuffix(".js") else { throw Failure.invalid }
                let payload = try parent.read(component, limit: bytes)
                bytes -= payload.count
                remaining -= payload.count
                try visit(path, payload)
            }
        }
        try visit("package.json", data)
        for command in item.commands { try copy(root, command + ".js", to: "", depth: 0) }
        for directory in ["assets", "node_modules"] where names.contains(directory) && (includeDependencies || directory == "assets") {
            try copy(root, directory, to: "", depth: 0)
        }
        return item
    }
}
