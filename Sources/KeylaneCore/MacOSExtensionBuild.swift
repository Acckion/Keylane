import CryptoKit
import Foundation

/// Inert, versioned build data. Source acquisition/SRI belongs to the Store
/// source verifier; a build digest is never an installation or execution grant.
public enum MacOSExtensionBuild {
    package static let timerAdapterRoot = "node_modules/@keylane/node-timers"
    package static let reactViewRuntimeModule = "node_modules/@keylane/reviewed-view/index.cjs"
    package static let viewAPIAdapterPath = "node_modules/@keylane/view-api/index.js"
    package static let viewUtilsAdapterPath = "node_modules/@keylane/view-utils/index.js"
    #if KEYLANE_LOCAL_STORE_TEST
    package static let noViewUtilsAdapterPath = "node_modules/@keylane/no-view-utils/index.js"
    #endif
    public enum Failure: Error, Equatable {
        case recipe, path, collision, limit, project, lifecycle, nativeContent
        case busy, stale, response, integrity, toolchainChanged
    }

    public struct Recipe: Codable, Equatable, Sendable {
        public let schema: Int
        public let policy: String
        public let target: String
        public let compilerVersion: String
        public let compilerSHA256: String
        public let helperSHA256: String

        /// Values come from the app-owned signed profile, never a manifest.
        public init(compilerSHA256: String, helperSHA256: String) throws {
            schema = 1; policy = "restricted-jsc-build-v1"; target = "darwin-arm64"
            compilerVersion = "0.25.5"
            self.compilerSHA256 = compilerSHA256; self.helperSHA256 = helperSHA256
            try validate()
        }

        public func validate() throws {
            guard schema == 1, policy == "restricted-jsc-build-v1", target == "darwin-arm64",
                  compilerVersion == "0.25.5", isDigest(compilerSHA256), isDigest(helperSHA256)
            else { throw Failure.recipe }
        }

        public var digest: String { get throws { try validate(); return hash(try MacOSExtensionBuild.encode(self)) } }
    }

    public struct File: Codable, Equatable, Sendable {
        public let path: String
        public let body: Data
        public init(path: String, body: Data) { self.path = path; self.body = body }
    }

    static func viewWrapper(command module: String) -> Data {
        Data("""
        import * as command from "./\(module)";
        import runtime from "@keylane/reviewed-view";
        export default () => runtime.start(command.default);
        export const onEvent = runtime.onEvent;
        """.utf8)
    }

    public struct Plan: Codable, Sendable {
        public let files: [File]
        public let entries: [String]
        package let viewEntries: [String]?
        package let timerViewEntries: [String]?
        private let localViewWrappers: Bool?
        package let localSQLiteImports: Bool?

        #if KEYLANE_LOCAL_STORE_TEST
        // Command modules can import other commands. Keep their paths and named exports intact.
        private static func wrapperFile(_ entry: String) -> File {
            let path = entry as NSString
            let name = path.lastPathComponent
            return File(path: path.deletingLastPathComponent + "/__keylane-start-" + name,
                        body: viewWrapper(command: name))
        }

        static func localViews(files: [File], entries: [String], views: Set<String>, timerViews: Set<String>,
                               localSQLiteImports: Bool? = nil) throws -> Plan {
            try Plan(files: files + views.map(wrapperFile), entries: entries, viewEntries: views.isEmpty ? nil : Array(views),
                     timerViewEntries: timerViews.isEmpty ? nil : Array(timerViews), localViewWrappers: views.isEmpty ? nil : true,
                     localSQLiteImports: localSQLiteImports)
        }

        package func compilerEntry(_ entry: String) -> String {
            guard localViewWrappers == true, viewEntries?.contains(entry) == true else { return entry }
            return Self.wrapperFile(entry).path
        }
        #endif

        public init(files: [File], entries: [String]) throws {
            try self.init(files: files, entries: entries, viewEntries: nil)
        }

        init(files: [File], entries: [String], viewEntries: [String]?, timerViewEntries: [String]? = nil,
             localViewWrappers: Bool? = nil, localSQLiteImports: Bool? = nil) throws {
            guard (1...4096).contains(files.count), (1...256).contains(entries.count) else { throw Failure.limit }
            var seen = Set<String>(), directories: [String: String] = [:], total = 0
            for file in files {
                guard safePath(file.path) else { throw Failure.path }
                guard file.body.count <= 8 * 1024 * 1024, file.body.count <= 32 * 1024 * 1024 - total else { throw Failure.limit }
                total += file.body.count
                let folded = file.path.lowercased()
                guard seen.insert(folded).inserted, directories[folded] == nil else { throw Failure.collision }
                var parts = file.path.split(separator: "/"); parts.removeLast()
                while !parts.isEmpty {
                    let parent = parts.joined(separator: "/")
                    let key = parent.lowercased()
                    guard !seen.contains(key), directories[key] == nil || directories[key] == parent else { throw Failure.collision }
                    directories[key] = parent; parts.removeLast()
                }
                try rejectNative(file)
                if file.path == "package.json" || file.path.hasSuffix("/package.json") {
                    guard file.body.count <= 1024 * 1024,
                          let metadata = try JSONSerialization.jsonObject(with: file.body) as? [String: Any] else { throw Failure.project }
                    if let scripts = metadata["scripts"] {
                        guard let scripts = scripts as? [String: String] else { throw Failure.project }
                        guard !["preinstall", "install", "postinstall"].contains(where: { scripts[$0] != nil }) else { throw Failure.lifecycle }
                    }
                    guard metadata["gypfile"] as? Bool != true else { throw Failure.nativeContent }
                }
            }
            let exact = Set(files.map(\.path))
            guard exact.contains("package.json"), Set(entries).count == entries.count,
                  entries.allSatisfy({ safePath($0) && $0.hasPrefix("src/") && exact.contains($0)
                      && ["js", "jsx", "ts", "tsx"].contains(($0 as NSString).pathExtension) }) else { throw Failure.project }
            if let viewEntries {
                guard !viewEntries.isEmpty, Set(viewEntries).count == viewEntries.count,
                      Set(viewEntries).isSubset(of: Set(entries)),
                      exact.isSuperset(of: [viewAPIAdapterPath, viewUtilsAdapterPath, reactViewRuntimeModule]) else { throw Failure.project }
            }
            if let timerViewEntries {
                guard !timerViewEntries.isEmpty, Set(timerViewEntries).count == timerViewEntries.count,
                      Set(timerViewEntries).isSubset(of: Set(viewEntries ?? [])),
                      exact.isSuperset(of: [timerAdapterRoot + "/index.js", timerAdapterRoot + "/promises.js"]) else { throw Failure.project }
            }
            if let localViewWrappers {
                #if KEYLANE_LOCAL_STORE_TEST
                guard localViewWrappers, let viewEntries else { throw Failure.project }
                for entry in viewEntries {
                    let expected = Self.wrapperFile(entry)
                    guard !entries.contains(expected.path),
                          files.first(where: { $0.path == expected.path })?.body == expected.body else {
                        throw Failure.project
                    }
                }
                #else
                throw Failure.project
                #endif
            }
            if let localSQLiteImports {
                #if KEYLANE_LOCAL_STORE_TEST
                let trial = files.contains(MacOSNodeSQLiteExec.file(for: .tinycast))
                    && MacOSNodeProcess.files(for: .tinycast).allSatisfy { files.contains($0) }
                guard localSQLiteImports, files.contains(MacOSNodeSQLiteExec.file) || trial,
                      files.contains(MacOSNodeSQLiteExec.databaseFile) else { throw Failure.project }
                #else
                throw Failure.project
                #endif
            }
            self.localSQLiteImports = localSQLiteImports
            self.localViewWrappers = localViewWrappers
            self.timerViewEntries = timerViewEntries?.sorted()
            self.files = files.sorted { $0.path < $1.path }; self.entries = entries.sorted()
            self.viewEntries = viewEntries?.sorted()
        }

        public init(from decoder: Decoder) throws {
            let value = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(files: value.decode([File].self, forKey: .files), entries: value.decode([String].self, forKey: .entries),
                          viewEntries: value.decodeIfPresent([String].self, forKey: .viewEntries),
                          timerViewEntries: value.decodeIfPresent([String].self, forKey: .timerViewEntries),
                          localViewWrappers: value.decodeIfPresent(Bool.self, forKey: .localViewWrappers),
                          localSQLiteImports: value.decodeIfPresent(Bool.self, forKey: .localSQLiteImports))
        }

        public var digest: String { get throws { hash(try MacOSExtensionBuild.encode(self)) } }
    }

    public struct Request: Codable, Sendable {
        public let id: UUID
        public let recipe: Recipe
        public let plan: Plan
        public init(id: UUID = UUID(), recipe: Recipe, plan: Plan) throws {
            try recipe.validate(); self.id = id; self.recipe = recipe; self.plan = plan
        }
        public func encoded() throws -> Data {
            try recipe.validate()
            let data = try MacOSExtensionBuild.encode(self)
            guard data.count <= 46 * 1024 * 1024 else { throw Failure.limit }
            return data
        }
        public static func decode(_ bytes: Data) throws -> Self {
            guard bytes.count <= 46 * 1024 * 1024 else { throw Failure.limit }
            let request = try JSONDecoder().decode(Self.self, from: bytes)
            try request.recipe.validate(); return request
        }
    }

    public struct Reply: Codable, Sendable {
        public let id: UUID
        public let recipeDigest: String
        public let projectDigest: String
        public let commands: [File]
        public init(id: UUID, recipeDigest: String, projectDigest: String, commands: [File]) {
            self.id = id; self.recipeDigest = recipeDigest; self.projectDigest = projectDigest; self.commands = commands
        }
    }

    public struct Inventory: Codable, Equatable, Sendable {
        public struct Item: Codable, Equatable, Sendable {
            public let path: String
            public let sha256: String
            public let bytes: Int
        }
        public let schema: Int
        public let recipeDigest: String
        public let projectDigest: String
        public let commands: [Item]
        public let resources: [Item]
    }

    /// Immutable verified output, not a signed receipt. The Store authority must
    /// seal this output and bind its source, installation, grants and generation.
    public struct Artifact: Sendable {
        public let inventory: Inventory
        public let commands: [File]
        public let resources: [File]
        public var digest: String { get throws { hash(try MacOSExtensionBuild.encode(inventory)) } }

        public init(request: Request, reply: Reply) throws {
            guard reply.id == request.id, reply.recipeDigest == (try request.recipe.digest),
                  reply.projectDigest == (try request.plan.digest), reply.commands.count == request.plan.entries.count,
                  Set(reply.commands.map(\.path)) == Set(request.plan.entries) else { throw Failure.response }
            var total = 0
            for file in reply.commands {
                guard !file.body.isEmpty, file.body.count <= 4 * 1024 * 1024,
                      file.body.count <= 12 * 1024 * 1024 - total else { throw Failure.limit }
                guard String(data: file.body, encoding: .utf8) != nil, !file.body.contains(0) else { throw Failure.integrity }
                total += file.body.count
            }
            commands = reply.commands.sorted { $0.path < $1.path }
            // Never accept a helper-supplied resource list. Preserve original
            // assets and license notices from the verified input snapshot.
            resources = request.plan.files.filter { file in
                let name = (file.path as NSString).lastPathComponent.lowercased()
                return file.path.hasPrefix("assets/") || name.hasPrefix("license") || name.hasPrefix("licence") || name.hasPrefix("notice") || name == "copying"
            }
            func item(_ file: File) -> Inventory.Item { .init(path: file.path, sha256: hash(file.body), bytes: file.body.count) }
            inventory = .init(schema: 1, recipeDigest: reply.recipeDigest, projectDigest: reply.projectDigest,
                              commands: commands.map(item), resources: resources.map(item))
            try MacOSExtensionBuild.verifyInventory(inventory, commands: commands, resources: resources)
        }
    }

    public static func verifyInventory(_ inventory: Inventory, commands: [File], resources: [File]) throws {
        guard inventory.schema == 1, isDigest(inventory.recipeDigest), isDigest(inventory.projectDigest),
              (1...256).contains(commands.count), resources.count <= 4096 else { throw Failure.limit }
        let all = commands + resources
        guard all.allSatisfy({ safePath($0.path) }), Set(all.map { $0.path.lowercased() }).count == all.count else { throw Failure.path }
        var total = 0
        for file in all {
            guard file.body.count <= 32 * 1024 * 1024 - total else { throw Failure.limit }; total += file.body.count
        }
        guard commands.reduce(0, { $0 + $1.body.count }) <= 12 * 1024 * 1024,
              resources.allSatisfy({ $0.body.count <= 8 * 1024 * 1024 }) else { throw Failure.limit }
        let paths = Set(all.map { $0.path.lowercased() })
        for path in paths {
            var parts = path.split(separator: "/"); parts.removeLast()
            while !parts.isEmpty {
                guard !paths.contains(parts.joined(separator: "/")) else { throw Failure.collision }; parts.removeLast()
            }
        }
        guard commands.allSatisfy({ !$0.body.isEmpty && $0.body.count <= 4 * 1024 * 1024 && String(data: $0.body, encoding: .utf8) != nil && !$0.body.contains(0) }) else { throw Failure.integrity }
        func items(_ files: [File]) -> [Inventory.Item] {
            files.sorted { $0.path < $1.path }.map { .init(path: $0.path, sha256: hash($0.body), bytes: $0.body.count) }
        }
        guard inventory.commands == items(commands), inventory.resources == items(resources) else { throw Failure.integrity }
    }

    public protocol Service: Sendable {
        /// Verify OS signature, exact expected bytes, rights and app-owned profile.
        /// Returning a self-reported compiler hash is not verification.
        func verifiedRecipe() throws -> Recipe
        /// Return/throw only after all owned compiler processes have exited.
        func compile(_ request: Request) async throws -> Reply
        /// Idempotent cancellation for this request only, including pre-spawn.
        func cancel(_ requestID: UUID)
    }

    public actor Coordinator {
        private let expected: Recipe
        private let service: any Service
        private var building = false
        public init(expected: Recipe, service: any Service) throws {
            try expected.validate(); self.expected = expected; self.service = service
        }
        public func build(_ plan: Plan, isCurrent: @Sendable () async throws -> Bool) async throws -> Artifact {
            guard !building else { throw Failure.busy }
            building = true; defer { building = false }
            try Task.checkCancellation()
            guard try await isCurrent() else { throw Failure.stale }
            guard try service.verifiedRecipe() == expected else { throw Failure.toolchainChanged }
            let request = try Request(recipe: expected, plan: plan)
            let reply = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await service.compile(request)
            } onCancel: { service.cancel(request.id) }
            try Task.checkCancellation()
            guard try await isCurrent() else { throw Failure.stale }
            try Task.checkCancellation()
            guard try service.verifiedRecipe() == expected else { throw Failure.toolchainChanged }
            return try Artifact(request: request, reply: reply)
        }
    }

    public static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    private static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func safePath(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= 1024, path.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 47, 64, 95, 43].contains($0)
        }) else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix("-")
        }
    }
    private static func rejectNative(_ file: File) throws {
        let name = (file.path as NSString).lastPathComponent.lowercased()
        let ext = (name as NSString).pathExtension
        let magic = Array(file.body.prefix(4))
        guard !["node", "so", "dylib", "dll", "exe", "a", "o", "wasm"].contains(ext), name != "binding.gyp",
              Array(file.body.prefix(2)) != [0x4d, 0x5a],
              ![[0x7f,0x45,0x4c,0x46], [0xcf,0xfa,0xed,0xfe], [0xce,0xfa,0xed,0xfe], [0xfe,0xed,0xfa,0xcf],
                [0xfe,0xed,0xfa,0xce], [0xca,0xfe,0xba,0xbe], [0xbe,0xba,0xfe,0xca], [0xca,0xfe,0xba,0xbf], [0xbf,0xba,0xfe,0xca]].contains(magic)
        else { throw Failure.nativeContent }
    }
}
