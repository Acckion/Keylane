import Darwin
import Foundation
import KeylaneBootstrapWire
import JavaScriptCore

/// One command evaluation per supervised process; subsequent frames provide
/// typed event data to the same context. Storage writes return as bounded data.
enum ViewSession {
    private struct Request: Decodable {
        let session: UUID
        let sequence: Int
        let source: String?
        let capabilities: [String]?
        let storage: StorageSeed?
        let assets: [String: Data]?
        let mode: String?
        let invocation: Invocation?
        let arguments: [String: String]?
        let applicationPaths: [String]?
        let editorSnapshot: [String: String]?
        let identity: [String: String]?
        let preferencesJSON: String?
        let virtualSQLite: Bool?
        let databaseAlias: String?
        let directoryAliases: [String]?
        let selectedLinks: [String: [String: Double]]?
        let viewTimers: Bool?
        let event: Event?
        let data: DataReply?
    }

    private struct Invocation: Decodable {
        let type: String
        let context: String?
        let fallbackText: String?
    }

    private struct DataReply: Decodable {
        let id: Int
        let status: Int?
        let headers: [String: String]?
        let body: Data?
        let url: String?
        let error: String?
        let sqlite: SQLiteInput?

        struct SQLiteInput: Decodable {
            let database: Data
            let statement: String
        }

        var payload: [String: Any]? {
            guard sqlite == nil, (1...64).contains(id) else { return nil }
            if let error {
                guard ["denied", "unavailable", "response", "limit", "timeout", "model-unavailable"].contains(error),
                      status == nil, body == nil, headers == nil, url == nil else { return nil }
                return ["id": id, "error": error]
            }
            guard let status, (200...599).contains(status), let body, body.count <= 64 * 1024,
                  let headers, headers.count <= 4, let url, url.utf8.count <= 2048 else { return nil }
            return ["id": id, "status": status, "headers": headers, "body": body.base64EncodedString(), "url": url]
        }
    }

    private static func selectedSQLitePayload(_ frame: DataReply, _ input: DataReply.SQLiteInput) -> [String: Any]? {
        guard (1...64).contains(frame.id), frame.status == nil, frame.headers == nil,
              frame.body == nil, frame.url == nil, frame.error == nil else { return nil }
        guard let rows = try? RuntimeSQLite.select(input.database, input.statement) else {
            return ["id": frame.id, "error": "response"]
        }
        return ["id": frame.id, "status": 200, "headers": [String: String](),
                "body": rows.base64EncodedString(), "url": "sqlite"]
    }

    private struct StorageSeed: Decodable {
        let cache: String?
        let localStorage: String?
    }

    private struct Event: Codable {
        enum Kind: String, Codable { case action, back, confirm, dismiss, toastAction, search, submenuOpen, data, timer, listSelect, listQuery, listDropdown, listDropdownQuery, listMore, tag, formEdit, formBlur, formFocus, formSubmit, pickDate, menuAction, menuRightClick }
        let kind: Kind
        let actionID: String?
        let query: String?
        let values: [String: Value]?

        enum Value: Codable {
            case plain(String), flag(Bool), tags([String])
            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let value = try? c.decode(Bool.self) { self = .flag(value) }
                else if let value = try? c.decode(String.self) { self = .plain(value) }
                else { self = .tags(try c.decode([String].self)) }
            }
            func encode(to encoder: Encoder) throws {
                var c = encoder.singleValueContainer()
                switch self {
                case .plain(let value): try c.encode(value)
                case .flag(let value): try c.encode(value)
                case .tags(let value): try c.encode(value)
                }
            }
            var content: Any {
                switch self {
                case .plain(let value): value
                case .flag(let value): value
                case .tags(let value): value
                }
            }
        }
    }

    private struct Reply: Encodable {
        let session: UUID
        let sequence: Int
        let snapshot: String
        let cache: Data?
        let localStorage: Data?
    }

    static func run() throws -> Bool {
        var buffer = Data()
        var session: UUID?
        var sequence = 0
        var viewTimersAllowed = false
        guard let context = JSContext() else { return false }
        context.isInspectable = false
        var failed = false
        context.exceptionHandler = { _, _ in failed = true }
        guard let dispatch = context.evaluateScript("""
            (() => {
              const resolve = Promise.resolve.bind(Promise);
              const then = Function.prototype.call.bind(Promise.prototype.then);
              const stringify = JSON.stringify.bind(JSON);
              return (callback, event, finish) =>
                then(resolve(callback(event)), value => finish(stringify(value)), () => finish(undefined));
            })()
            """) else { return false }
        var receive: JSValue?
        var dirtyCache: Data?
        var dirtyStorage: Data?
        installRuntimeWebPlatform(in: context) { failed = true }
        installRuntimeMonotonicClock(in: context)
        var bytes = [UInt8](repeating: 0, count: 16384)
        var selectedSQLiteAllowed = false
        var selectedSQLiteRemaining = 8
        while true {
            let count = bytes.withUnsafeMutableBytes { Darwin.read(STDIN_FILENO, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            if count == 0 { break }
            let limit = session == nil ? 8 * 1024 * 1024 : selectedSQLiteAllowed ? 768 * 1024 : 128 * 1024
            guard count > 0, count <= limit - buffer.count else { return false }
            buffer.append(contentsOf: bytes.prefix(count))
            guard let newline = buffer.firstIndex(of: 10) else { continue }
            guard newline == buffer.index(before: buffer.endIndex), sequence < 128 else { return false }
            let request = try JSONDecoder().decode(Request.self, from: buffer[..<newline])
            buffer.removeAll(keepingCapacity: false)
            guard request.sequence == sequence else { return false }
            // Bound CPU time for each request. The parent owns the overall
            // deadline and the lifetime FD even while waiting for input.
            alarm(5)
            let callback: JSValue
            let event: [String: Any]
            if let session {
                guard session == request.session, request.source == nil, request.capabilities == nil, request.storage == nil, request.assets == nil, request.mode == nil, request.invocation == nil, request.arguments == nil, request.applicationPaths == nil, request.editorSnapshot == nil, request.identity == nil, request.preferencesJSON == nil, request.virtualSQLite == nil, request.databaseAlias == nil, request.directoryAliases == nil, request.selectedLinks == nil, request.viewTimers == nil, let input = request.event,
                      let receive, (input.kind == .listSelect || ([Event.Kind.action, .timer, .toastAction, .search, .submenuOpen, .listDropdown, .tag, .formEdit, .formBlur, .formFocus, .formSubmit, .pickDate, .menuAction, .menuRightClick].contains(input.kind) == (input.actionID != nil))),
                      ([Event.Kind.search, .listQuery, .listDropdownQuery].contains(input.kind) == (input.query != nil)),
                      ([Event.Kind.formEdit, .formBlur, .formFocus, .formSubmit, .pickDate].contains(input.kind) == (input.values != nil)),
                      (input.values?.count ?? 0) <= 48,
                      (input.kind == .data) == (request.data != nil),
                      (input.kind != .timer || viewTimersAllowed),
                      (input.query?.utf8.count ?? 0) <= 256,
                      input.actionID.map({ !$0.isEmpty && $0.utf8.count <= 96 }) ?? true else { return false }
                callback = receive
                var payload: [String: Any] = ["kind": input.kind.rawValue]
                payload["actionID"] = input.actionID
                payload["query"] = input.query
                payload["values"] = input.values?.mapValues(\.content)
                if let data = request.data {
                    if let sqlite = data.sqlite {
                        guard selectedSQLiteAllowed, selectedSQLiteRemaining > 0,
                              let value = selectedSQLitePayload(data, sqlite) else { return false }
                        selectedSQLiteRemaining -= 1
                        payload["data"] = value
                    } else {
                        guard let value = data.payload else { return false }
                        payload["data"] = value
                    }
                }
                event = payload
            } else {
                guard request.event == nil, request.data == nil, let source = request.source, !source.isEmpty,
                      source.utf8.count <= 4 * 1024 * 1024 else { return false }
                let capabilities = request.capabilities ?? []
                viewTimersAllowed = request.viewTimers == true && request.mode == "view" && capabilities.contains("runtime.short-timers")
                guard request.viewTimers != true || viewTimersAllowed else { return false }
                context.setObject(viewTimersAllowed, forKeyedSubscript: "__keylaneViewTimers" as NSString)
                selectedSQLiteAllowed = request.mode == "view" && capabilities.contains("data.sqlite.selection.read")
                guard request.virtualSQLite != true || selectedSQLiteAllowed else { return false }
                if let directories = request.directoryAliases {
                    guard request.mode == "view", capabilities.contains("files.select"), directories.count <= 16,
                          directories.allSatisfy({ $0.hasPrefix("/") && $0.utf8.count <= 1025 }) else { return false }
                    context.setObject(directories, forKeyedSubscript: "__keylaneDirectoryAliases" as NSString)
                }
                if let links = request.selectedLinks {
                    guard let directories = request.directoryAliases, capabilities.contains("files.selection.read"),
                          !links.isEmpty, links.count <= 16 else { return false }
                    let keys: Set<String> = ["mode", "size", "uid", "gid", "atimeMs", "mtimeMs", "ctimeMs", "birthtimeMs"]
                    for (name, info) in links {
                        let parts = name.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                        guard name.hasPrefix("/"), name.utf8.count <= 1025, parts.count >= 2,
                              !name.contains("\\"), !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                              !["assets", "selection", "support"].contains(parts[0].lowercased()),
                              directories.contains("/" + parts.dropLast().joined(separator: "/")), !directories.contains(name),
                              Set(info.keys) == keys, info.values.allSatisfy(\.isFinite),
                              let mode = info["mode"].flatMap({ mode_t(exactly: $0) }), mode & S_IFMT == S_IFLNK,
                              let size = info["size"], size >= 0 else { return false }
                    }
                    context.setObject(links, forKeyedSubscript: "__keylaneSelectedLinks" as NSString)
                }
                if let alias = request.databaseAlias {
                    guard request.virtualSQLite == true, alias.hasPrefix("/"), alias.utf8.count <= 1025,
                          !alias.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return false }
                    context.setObject(alias, forKeyedSubscript: "__keylaneDatabaseAlias" as NSString)
                }
                context.setObject(request.virtualSQLite == true, forKeyedSubscript: "__keylaneVirtualSQLite" as NSString)
                guard capabilities.count <= ExtensionCapabilityWire.maximumCount, capabilities.allSatisfy({ $0.utf8.count <= 64 }) else { return false }
                guard let api = JSValue(newObjectIn: context) else { return false }
                let decodeDataText: @convention(block) (JSValue) -> NSString? = { value in
                    guard value.isString, let raw = value.toString(), raw.utf8.count <= 88 * 1024,
                          let bytes = Data(base64Encoded: raw), bytes.count <= 64 * 1024 else { return nil }
                    return String(decoding: bytes, as: UTF8.self) as NSString
                }
                api.setObject(decodeDataText, forKeyedSubscript: "decodeDataText" as NSString)
                let decodeDataBytes: @convention(block) (JSValue) -> NSArray? = { value in
                    guard value.isString, let raw = value.toString(), raw.utf8.count <= 11 * 1024,
                          let bytes = Data(base64Encoded: raw), bytes.count <= 8 * 1024 else { return nil }
                    return bytes.map { NSNumber(value: $0) } as NSArray
                }
                api.setObject(decodeDataBytes, forKeyedSubscript: "decodeDataBytes" as NSString)
                if let cache = request.storage?.cache {
                    guard capabilities.contains("cache.write"),
                          bindRuntimeStorage(.cache, seed: cache, to: api, record: { dirtyCache = $0 })
                    else { return false }
                }
                if let local = request.storage?.localStorage {
                    guard capabilities.contains("storage.request"),
                          bindRuntimeStorage(.localStorage, seed: local, to: api, record: { dirtyStorage = $0 })
                    else { return false }
                }
                #if KEYLANE_LOCAL_STORE_TEST
                if let paths = request.applicationPaths {
                    guard request.mode == "view", capabilities.contains("desktop.applications.read"),
                          paths.count <= 512, paths.reduce(0, { $0 + $1.utf8.count }) <= 65536 else { return false }
                    api.setObject(paths, forKeyedSubscript: "applicationPaths" as NSString)
                }
                if let snapshot = request.editorSnapshot {
                    guard request.mode == "view", capabilities.contains("editor.recents.read"), snapshot.count == 1,
                          let file = snapshot.first, file.key.utf8.count <= 256, file.value.utf8.count <= 16384 else { return false }
                    api.setObject(snapshot, forKeyedSubscript: "editorSnapshot" as NSString)
                }
                #endif
                if let assets = request.assets {
                    guard capabilities.contains("files.assets.read"), assets.count <= 128,
                          assets.values.reduce(0, { $0 + $1.count }) <= 512 * 1024 else { return false }
                    bindVirtualReads(to: api, name: "readAsset") { path in
                        guard path.isString, let key = path.toString() else { return nil }
                        return assets[key]
                    }
                    let list: @convention(block) (JSValue) -> NSDictionary? = { path in
                        virtualDirectoryEntries(path, root: "/assets", files: assets, limit: 1025)
                    }
                    api.setObject(list, forKeyedSubscript: "listAssetDirectory" as NSString)
                    if capabilities.contains("data.sqlite.read") { RuntimeSQLite.bind(to: api, assets: assets) }
                }
                session = request.session
                installRuntimeProcessIdentity(in: api, allowed: capabilities.contains("runtime.process.identity"))
                installRuntimeOSProfile(
                    in: api, profile: capabilities.contains("runtime.os.profile"),
                    cpu: capabilities.contains("runtime.os.cpu"), interfaces: capabilities.contains("runtime.os.interfaces")
                )
                installRuntimeOSMetrics(in: api, allowed: capabilities.contains("runtime.os.metrics"))
                installRuntimeCrypto(in: api)
                installRuntimeZlib(in: api)
                #if KEYLANE_LOCAL_STORE_TEST
                installTrialProcessBridge(api)
                if getenv("KEYLANE_TRIAL_VIEW_FETCH") != nil {
                    api.setObject(true, forKeyedSubscript: "trialFetch" as NSString)
                }
                #endif
                context.setObject(api, forKeyedSubscript: "keylane" as NSString)
                context.evaluateScript("Object.freeze(globalThis.keylane)")
                context.setObject(capabilities, forKeyedSubscript: "__keylaneViewCapabilities" as NSString)
                var launch: [String: Any] = ["mode": request.mode ?? "view", "type": request.invocation?.type ?? "userInitiated",
                                             "arguments": request.arguments ?? [:], "identity": request.identity ?? [:]]
                if let preferences = request.preferencesJSON {
                    guard capabilities.contains("preferences.read"), preferences.utf8.count <= 32 * 1024 else { return false }
                    launch["preferencesJSON"] = preferences
                }
                launch["context"] = request.invocation?.context
                launch["fallbackText"] = request.invocation?.fallbackText
                context.setObject(launch, forKeyedSubscript: "__keylaneInvocation" as NSString)
                context.evaluateScript(source)
                context.evaluateScript("delete globalThis.__keylaneMonotonicNS")
                guard !failed, let exports = context.objectForKeyedSubscript("__keylaneCommandExports"),
                      let root = exports.objectForKeyedSubscript("default"), !root.isUndefined,
                      let onEvent = exports.objectForKeyedSubscript("onEvent"), !onEvent.isUndefined else { return false }
                receive = onEvent
                callback = root
                event = [:]
            }
            var snapshot: String?
            let finish: @convention(block) (JSValue) -> Void = { result in
                if result.isString { snapshot = result.toString() }
            }
            guard let result = JSValue(object: finish, in: context) else { return false }
            dispatch.call(withArguments: [callback, event, result])
            guard !failed, let snapshot, snapshot.utf8.count <= 32 * 1024 else { return false }
            var response = try JSONEncoder().encode(Reply(session: request.session, sequence: sequence, snapshot: snapshot,
                cache: dirtyCache, localStorage: dirtyStorage))
            dirtyCache = nil
            dirtyStorage = nil
            guard response.count < 192 * 1024 else { return false }
            response.append(10)
            try FileHandle.standardOutput.write(contentsOf: response)
            alarm(0)
            sequence += 1
        }
        return session != nil && buffer.isEmpty
    }
}
