import Darwin
import Foundation
import JavaScriptCore
import Security
import KeylaneBootstrapWire

private let maximumSourceBytes = 4 * 1024 * 1024

private func evaluate() throws -> Bool {
    var coreLimit = rlimit(rlim_cur: 0, rlim_max: 0)
    guard setrlimit(RLIMIT_CORE, &coreLimit) == 0, fcntl(3, F_GETFD) >= 0 else { return false }
    // The watcher runs independently of the JavaScript thread, including
    // during input reads and uninterruptible JavaScript evaluation.
    var watcher: pthread_t?
    guard pthread_create(&watcher, nil, { _ in
        var byte: UInt8 = 0
        while Darwin.read(3, &byte, 1) < 0 && errno == EINTR {}
        _exit(70)
    }, nil) == 0, let watcher else { return false }
    pthread_detach(watcher)
    if CommandLine.arguments == [CommandLine.arguments[0], "--reviewed-view-session"] {
        return try ViewSession.run()
    }
    if CommandLine.arguments.dropFirst() == ["--reviewed-ai-tool"] {
        return try ReviewedAITool.run()
    }
    #if DEBUG
    let syntheticFetchMode = CommandLine.arguments.dropFirst() == ["--reviewed-no-view-synthetic-fetch"]
    let syntheticDuplexMode = syntheticFetchMode || CommandLine.arguments.dropFirst() == ["--reviewed-no-view-synthetic-duplex"]
    #else
    let syntheticFetchMode = false
    let syntheticDuplexMode = false
    #endif
    let bootstrapMode = syntheticDuplexMode || CommandLine.arguments.dropFirst() == ["--reviewed-no-view-bootstrap"]
    let desktopMode = CommandLine.arguments.dropFirst() == ["--reviewed-no-view-desktop"]
    let liveToastMode = CommandLine.arguments.dropFirst() == ["--reviewed-no-view-feedback"]
    let framed = desktopMode || liveToastMode
    guard CommandLine.arguments.count == 1 || framed || bootstrapMode else { return false }
    if framed {
        var cpuLimit = rlimit(rlim_cur: 5, rlim_max: 5)
        guard setrlimit(RLIMIT_CPU, &cpuLimit) == 0 else { return false }
    }
    alarm(desktopMode ? 46 : 6)

    func readInput(limit: Int, framed: Bool) throws -> Data {
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 32768)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(STDIN_FILENO, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw CocoaError(.fileReadUnknown) }
            if count == 0 { break }
            guard count <= limit - bytes.count else { throw CocoaError(.fileReadTooLarge) }
            bytes.append(contentsOf: buffer.prefix(count))
            if framed, let newline = bytes.firstIndex(of: 10) {
                guard newline == bytes.index(before: bytes.endIndex) else { throw CocoaError(.fileReadCorruptFile) }
                return Data(bytes.dropLast())
            }
        }
        if framed { throw CocoaError(.fileReadCorruptFile) }
        return bytes
    }
    func readBootstrap() throws -> Data {
        var decoder = BootstrapFrames.Receiver(), frame = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(STDIN_FILENO, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw CocoaError(.fileReadCorruptFile) }
            for i in 0..<count {
                frame.append(buffer[i]); guard frame.count <= 512 else { throw CocoaError(.fileReadTooLarge) }
                if buffer[i] == 10 {
                    if let result = try decoder.accept(frame) {
                        guard i == count - 1 else { throw CocoaError(.fileReadCorruptFile) }
                        return result
                    }
                    frame.removeAll(keepingCapacity: true)
                }
            }
        }
    }
    let input = try bootstrapMode ? readBootstrap() : readInput(limit: 8 * 1024 * 1024 + (framed ? 1 : 0), framed: framed)
    guard let request = try JSONSerialization.jsonObject(with: input) as? [String: Any],
          let script = request["source"] as? String, !script.isEmpty, script.utf8.count <= maximumSourceBytes,
          let preferences = request["preferences"] as? [String: Any],
          let toast = request["toast"] as? Bool, let clipboard = request["clipboard"] as? Bool,
          let context = JSContext() else { return false }
    context.isInspectable = false
    var failed = false
    var effects: [[String: String]] = []
    context.exceptionHandler = { _, _ in failed = true }

    func frozenRecord(_ record: Any) throws -> JSValue? {
        let data = try JSONSerialization.data(withJSONObject: record)
        guard data.count <= 4096 else { return nil }
        let literal = try JSONEncoder().encode(String(decoding: data, as: UTF8.self))
        return context.evaluateScript("Object.freeze(JSON.parse(" + String(decoding: literal, as: UTF8.self) + "))")
    }
    let arguments: [String: String]
    if let supplied = request["arguments"] {
        guard let values = supplied as? [String: String] else { return false }
        arguments = values
    } else {
        arguments = [:]
    }
    let environment: [String: String]
    if let supplied = request["environment"] {
        guard let fields = supplied as? [String: String],
              Set(fields.keys).isSubset(of: ["ownerOrAuthorName", "extensionName", "entryPointName", "appearance", "textSize", "raycastVersion", "assetsPath", "supportPath"]),
              ["assetsPath", "supportPath"].compactMap({ fields[$0] }).allSatisfy({ $0.hasPrefix("/") && !$0.utf8.contains(0) && $0.utf8.count < 4096 }),
              fields["raycastVersion"].map({ !$0.isEmpty && $0.utf8.count <= 64 }) ?? true,
              fields["appearance"].map({ ["dark", "light"].contains($0) }) ?? true,
              fields["textSize"].map({ ["medium", "large"].contains($0) }) ?? true else { return false }
        environment = fields
    } else {
        environment = [:]
    }
    let invocation = request["invocation"] as? [String: Any] ?? [:]
    guard let invocationObject = try frozenRecord(invocation) else { return false }
    let preferenceFields = request["preferenceFields"] ?? []
    guard let fields = preferenceFields as? [[String: Any]], fields.count <= 32,
          let fieldsObject = try frozenRecord(fields),
          let environmentObject = try frozenRecord(environment),
          let api = JSValue(newObjectIn: context),
          let preferenceObject = try frozenRecord(preferences),
          let argumentObject = try frozenRecord(arguments) else { return false }
    api.setObject(invocationObject, forKeyedSubscript: "invocation" as NSString)
    api.setObject(environmentObject, forKeyedSubscript: "environment" as NSString)
    api.setObject(preferenceObject, forKeyedSubscript: "preferences" as NSString)
    api.setObject(fieldsObject, forKeyedSubscript: "preferenceFields" as NSString)

    func checkedPath(_ path: String, root: String, maximumBytes: Int) -> Bool {
        let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        return path.hasPrefix(root + "/") && path.utf8.count <= maximumBytes &&
            !path.contains("\\") && !path.contains("\0") &&
            parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    func decodeFiles(_ value: Any, root: String, maximumFiles: Int, maximumBytes: Int, maximumPathBytes: Int) -> [String: Data]? {
        guard let encoded = value as? [String: String], encoded.count <= maximumFiles else { return nil }
        var files: [String: Data] = [:], byteCount = 0
        for (path, value) in encoded {
            guard root == "/support" || checkedPath(path, root: root, maximumBytes: maximumPathBytes),
                  let data = Data(base64Encoded: value), data.count <= maximumBytes - byteCount else { return nil }
            files[path] = data
            byteCount += data.count
        }
        if root == "/support" && !SupportFileMap.isValid(files) { return nil }
        return files
    }

    if let rawAssets = request["packagedAssets"] {
        guard let assets = decodeFiles(rawAssets, root: "/assets", maximumFiles: 128,
                                       maximumBytes: 512 * 1024, maximumPathBytes: 1025) else { return false }
        bindVirtualReads(to: api, name: "readAsset") { path in
            guard path.isString, let key = path.toString(), key.utf8.count <= 1025 else { return nil }
            return assets[key]
        }
        let list: @convention(block) (JSValue) -> NSDictionary? = { path in
            virtualDirectoryEntries(path, root: "/assets", files: assets, limit: 1025)
        }
        api.setObject(list, forKeyedSubscript: "listAssetDirectory" as NSString)
        if request["sqlite"] as? Bool == true { RuntimeSQLite.bind(to: api, assets: assets) }
    }

    let cacheEnabled = request["cacheSnapshot"] != nil
    var supportUpdate: [String: Data]?
    var attributes = RuntimeSupportAttributes()
    if let metadata = request["supportMetadata"] {
        guard request["supportFiles"] != nil, metadata is [String: Any],
              let raw = try? JSONSerialization.data(withJSONObject: metadata),
              let decoded = try? JSONDecoder().decode([String: SupportFileAttributes].self, from: raw) else { return false }
        attributes.values = decoded
    }
    if let input = request["supportFiles"] {
        guard var files = decodeFiles(input, root: "/support", maximumFiles: 32,
                                      maximumBytes: 32 * 1024, maximumPathBytes: 256) else { return false }
        guard SupportFileMap.isValid(files, metadata: attributes.values) else { return false }
        let setAttributes: @convention(block) (JSValue, JSValue, JSValue, JSValue) -> NSString? = { operation, input, first, second in
            guard operation.isString, let op = operation.toString(), input.isString, let path = input.toString(),
                  first.isNumber, second.isNumber else { return "EINVAL" }
            if let error = attributes.change(op, path: path, first: first.toDouble(), second: second.toDouble(),
                                             files: files, cacheEnabled: cacheEnabled) { return error as NSString }
            supportUpdate = files
            return nil
        }
        api.setObject(setAttributes, forKeyedSubscript: "setSupportAttributes" as NSString)
        var bytes = files.values.reduce(0) { $0 + $1.count }
        bindVirtualReads(to: api, name: "readSupport") { path in
            guard path.isString, let key = path.toString(), !key.hasSuffix("/"), key.utf8.count <= 256 else { return nil }
            guard attributes.traversable(key), attributes.allows(key, 0o400) else { return nil }
            return files[key]
        }
        func isWritableSupportKey(_ key: String) -> Bool {
            attributes.traversable(key, changingParent: files[key] == nil) && attributes.allows(key, 0o200) &&
                checkedPath(key, root: "/support", maximumBytes: 256) &&
                (!cacheEnabled || !key.hasSuffix("/cache/entries.json"))
        }
        let canWrite: @convention(block) (JSValue) -> Bool = { path in
            guard path.isString, let key = path.toString() else { return false }
            return isWritableSupportKey(key) && files[key] != nil
        }
        func storeBytes(_ path: JSValue, _ value: JSValue, position: Int?) -> Int {
            guard path.isString, let key = path.toString(), isWritableSupportKey(key),
                  value.isArray, let length = value.forProperty("length")?.toUInt32(),
                  files[key] != nil || files.count < 32 else { return -1 }
            guard length <= 32 * 1024 else { return -1 }
            var data = Data(capacity: Int(length))
            for index in 0..<Int(length) {
                guard let item = value.atIndex(index), item.isNumber,
                      let byte = UInt8(exactly: item.toDouble()) else { return -1 }
                data.append(byte)
            }
            // Array getters can re-enter the bridge. Check the current map after reading all bytes.
            let otherBytes = bytes - (files[key]?.count ?? 0)
            guard isWritableSupportKey(key), RuntimeSupportMutation.writableFile(key, files: files, cacheEnabled: cacheEnabled),
                  data.count <= 32 * 1024 - otherBytes else { return -1 }
            var end = data.count
            if let position {
                var previous = files[key] ?? Data()
                let start = position == -1 ? previous.count : position
                guard start >= 0 && start <= 32 * 1024 - otherBytes - data.count else { return -1 }
                end = start + data.count
                if end > previous.count { previous.count = end }
                previous.replaceSubrange(start..<end, with: data)
                data = previous
            }
            files[key] = data
            attributes.wrote(key)
            bytes = otherBytes + data.count
            supportUpdate = files
            return end
        }
        let write: @convention(block) (JSValue, JSValue) -> Bool = { path, value in
            storeBytes(path, value, position: nil) >= 0
        }
        // Append and positional writes must not expose old bytes to a write-only guest.
        let rangeWrite: @convention(block) (JSValue, JSValue, JSValue) -> Int = { path, value, offset in
            guard offset.isNumber, let start = Int(exactly: offset.toDouble()), start >= -1 else { return -1 }
            return storeBytes(path, value, position: start)
        }
        api.setObject(rangeWrite, forKeyedSubscript: "writeSupportRange" as NSString)
        let rename: @convention(block) (JSValue, JSValue) -> NSString? = { from, to in
            guard from.isString, to.isString, let source = from.toString(), let target = to.toString() else { return "EACCES" }
            guard attributes.traversable(source, changingParent: true),
                  attributes.traversable(target, changingParent: true) else { return "EACCES" }
            if let error = RuntimeSupportMutation.rename(source, target, files: &files, cacheEnabled: cacheEnabled) { return error as NSString }
            if source == target { return nil }
            attributes.values[target] = attributes.values.removeValue(forKey: source)
            attributes.values[target]?.ctimeMs = Date().timeIntervalSince1970 * 1000
            attributes.prune(files)
            bytes = files.values.reduce(0) { $0 + $1.count }
            supportUpdate = files
            return nil
        }
        let unlink: @convention(block) (JSValue) -> NSString? = { path in
            guard path.isString, let key = path.toString() else { return "EACCES" }
            guard attributes.traversable(key, changingParent: true) else { return "EACCES" }
            if let error = RuntimeSupportMutation.unlink(key, files: &files, cacheEnabled: cacheEnabled) { return error as NSString }
            attributes.prune(files)
            bytes = files.values.reduce(0) { $0 + $1.count }
            supportUpdate = files
            return nil
        }
        let directory: @convention(block) (JSValue, JSValue, JSValue, JSValue) -> NSString? = { operation, input, recursive, force in
            guard operation.isString, let op = operation.toString(), input.isString, let path = input.toString(),
                  path.utf8.count <= 256, recursive.isBoolean, force.isBoolean else { return "EACCES" }
            let temporary = op == "mkdtemp"
            for _ in 0..<(temporary ? 8 : 1) {
                let target = temporary ? path + String(UUID().uuidString.prefix(6)) : path
                guard RuntimeSupportMutation.allowed(target, cacheEnabled: cacheEnabled) else { return "EACCES" }
                if RuntimeSupportMutation.hasFileAncestor(target, files) { return "ENOTDIR" }
                guard attributes.traversable(target, changingParent: true) else { return "EACCES" }
                var next = files
                if let error = RuntimeSupportMutation.directory(op, target, recursive: recursive.toBool(),
                    force: force.toBool(), files: &next, cacheEnabled: cacheEnabled) {
                    if temporary && error == "EEXIST" { continue }
                    return error as NSString
                }
                if next != files {
                    guard SupportFileMap.isValid(next) else { return "EACCES" }
                    for changed in Set(files.keys).symmetricDifference(next.keys) {
                        let name = changed.hasSuffix("/") ? String(changed.dropLast()) : changed
                        guard attributes.traversable(name, changingParent: true) else { return "EACCES" }
                    }
                    attributes.prune(next)
                    for added in next.keys where files[added] == nil {
                        attributes.wrote(String(added.dropLast()), directory: true)
                    }
                    files = next
                    bytes = next.values.reduce(0) { $0 + $1.count }
                    supportUpdate = next
                }
                return temporary ? target as NSString : nil
            }
            return "EEXIST"
        }
        api.setObject(directory, forKeyedSubscript: "mutateSupportDirectory" as NSString)
        let list: @convention(block) (JSValue) -> NSDictionary? = { path in
            guard let entry = virtualDirectoryEntries(path, root: "/support", files: files, limit: 256),
                  let key = path.toString(), attributes.traversable(key) else { return nil }
            return attributes.listing(key, entry)
        }
        api.setObject(list, forKeyedSubscript: "listSupportDirectory" as NSString)
        api.setObject(write, forKeyedSubscript: "writeSupport" as NSString)
        api.setObject(canWrite, forKeyedSubscript: "canWriteSupport" as NSString)
        api.setObject(rename, forKeyedSubscript: "renameSupport" as NSString)
        api.setObject(unlink, forKeyedSubscript: "unlinkSupport" as NSString)
    }

    var cacheUpdate: Data?
    if let supplied = request["cacheSnapshot"] {
        guard let snapshot = supplied as? String,
              bindRuntimeStorage(.cache, seed: snapshot, to: api, record: { cacheUpdate = $0 })
        else { return false }
    }

    var localStorageUpdate: Data?
    if let supplied = request["localStorageSnapshot"] {
        guard let snapshot = supplied as? String,
              bindRuntimeStorage(.localStorage, seed: snapshot, to: api, record: { localStorageUpdate = $0 })
        else { return false }
    }

    func enqueue(_ kind: String, _ limit: Int) -> @convention(block) (JSValue) -> Bool {
        { argument in
            guard argument.isString, let text = argument.toString(), text.utf8.count <= limit,
                  effects.count < 8 else { return false }
            effects.append(["kind": kind, "value": text])
            return true
        }
    }

    if desktopMode {
        // The production host independently validates the exact command grants.
        // This transport ceiling leaves room for all reviewed families.
        guard let grants = request["desktopGrants"] as? [String], (1...32).contains(grants.count),
              Set(grants).count == grants.count, grants.allSatisfy({ (1...96).contains($0.utf8.count) }),
              let grantObject = try frozenRecord(grants) else { return false }
        var methods = ["operation", "query", "clipboardHistory", "trash", "setWindowBounds", "browserTabs", "browserText"]
        #if KEYLANE_LOCAL_STORE_TEST
        if toast && grants.contains("feedback.toast") { methods.append("toastAction") }
        if grants.contains("oauth.authorize") {
            methods.append("oauthAuthorize")
            alarm(181)
        }
        #endif
        api.setObject(grantObject, forKeyedSubscript: "desktopGrants" as NSString)
        var sequence = 0
        let desktop: @convention(block) (JSValue, JSValue) -> String? = { methodValue, payloadValue in
            guard !failed, sequence < 8, methodValue.isString, payloadValue.isString,
                  let method = methodValue.toString(), methods.contains(method),
                  let payload = payloadValue.toString(), payload.utf8.count <= 16 * 1024 else { return nil }
            do {
                sequence += 1
                let data = try JSONSerialization.data(withJSONObject: ["id": sequence, "method": method, "payload": payload])
                try FileHandle.standardOutput.write(contentsOf: data + Data([10]))
                let answer = try readInput(limit: 32 * 1024, framed: true)
                return try JSONSerialization.jsonObject(with: answer, options: .fragmentsAllowed) as? String
            } catch {
                failed = true
                return nil
            }
        }
        api.setObject(desktop, forKeyedSubscript: "desktop" as NSString)
    }

    if liveToastMode {
        guard toast, request["liveToast"] as? Bool == true else { return false }
        var sequence = 0
        let live: @convention(block) (JSValue) -> Bool = { value in
            guard !failed, sequence < 8, value.isString, let event = value.toString(),
                  event.utf8.count <= 4096 else { return false }
            do {
                sequence += 1
                let data = try JSONSerialization.data(withJSONObject: ["id": sequence, "toast": event])
                try FileHandle.standardOutput.write(contentsOf: data + Data([10]))
                let ack = try readInput(limit: 16, framed: true)
                guard ack == Data("true".utf8) else { failed = true; return false }
                return true
            } catch {
                failed = true
                return false
            }
        }
        api.setObject(live, forKeyedSubscript: "toast" as NSString)
    } else if toast { api.setObject(enqueue("toast", 4096), forKeyedSubscript: "toast" as NSString) }
    if clipboard { api.setObject(enqueue("copy", 4096), forKeyedSubscript: "copy" as NSString) }
    #if KEYLANE_LOCAL_STORE_TEST
    if toast {
        api.setObject(enqueue("celebrate", 0), forKeyedSubscript: "celebrate" as NSString)
        api.setObject(enqueue("playAsset", 255), forKeyedSubscript: "playAsset" as NSString)
    }
    #endif
    if let closeWindow = request["closeWindow"] {
        guard let allowed = closeWindow as? Bool else { return false }
        if allowed { api.setObject(enqueue("close", 15), forKeyedSubscript: "closeWindow" as NSString) }
    }
    for kind in ["clearSearch", "popToRoot", "openPreferences"] {
        if let provided = request[kind] {
            guard let allowed = provided as? Bool else { return false }
            if allowed { api.setObject(enqueue(kind, kind == "openPreferences" ? 9 : 5), forKeyedSubscript: kind as NSString) }
        }
    }
    for (kind, limit) in [("launchCommand", 8192), ("commandMetadata", 2048)] {
        if request[kind == "launchCommand" ? "commandLaunch" : kind] as? Bool == true { api.setObject(enqueue(kind, limit), forKeyedSubscript: kind as NSString) }
    }
    var diagnosticSamples: [[String: Any]] = []
    if let supplied = request["diagnostics"] {
        guard let allowed = supplied as? Bool else { return false }
        if allowed {
            let capture: @convention(block) (JSValue) -> Void = { kind in
                guard diagnosticSamples.count < 16, kind.isString, let category = kind.toString() else { return }
                if ["undefined", "boolean", "number", "string", "bigint", "symbol", "object", "function"].contains(category) {
                    diagnosticSamples.append(["exceptionCategory": category])
                }
            }
            let memory: @convention(block) () -> Void = {
                var usage = rusage()
                if diagnosticSamples.count < 16, getrusage(RUSAGE_SELF, &usage) == 0, usage.ru_maxrss > 0 {
                    var sample: [String: Any] = ["peakResidentBytes": usage.ru_maxrss]
                    var info = mach_task_basic_info()
                    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
                    let status = withUnsafeMutablePointer(to: &info) { pointer in
                        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
                        }
                    }
                    if status == KERN_SUCCESS, info.resident_size > 0 {
                        sample["residentBytes"] = info.resident_size
                        sample["peakResidentBytes"] = max(UInt64(usage.ru_maxrss), info.resident_size)
                    }
                    diagnosticSamples.append(sample)
                }
            }
            api.setObject(capture, forKeyedSubscript: "captureExceptionCategory" as NSString)
            api.setObject(memory, forKeyedSubscript: "captureMemoryUsage" as NSString)
        }
    }
    if let identity = request["processIdentity"] {
        guard CFGetTypeID(identity as CFTypeRef) == CFBooleanGetTypeID(), let allowed = identity as? Bool else { return false }
        installRuntimeProcessIdentity(in: api, allowed: allowed)
    }
    func osFlag(_ key: String) -> Bool? {
        guard let raw = request[key] else { return false }
        guard CFGetTypeID(raw as CFTypeRef) == CFBooleanGetTypeID() else { return nil }
        return raw as? Bool
    }
    guard let profile = osFlag("osProfile"), let cpu = osFlag("osCPU"),
          let interfaces = osFlag("osInterfaces") else { return false }
    installRuntimeOSProfile(in: api, profile: profile, cpu: cpu, interfaces: interfaces)
    if let metrics = request["osMetrics"] {
        guard CFGetTypeID(metrics as CFTypeRef) == CFBooleanGetTypeID(), let allowed = metrics as? Bool else { return false }
        installRuntimeOSMetrics(in: api, allowed: allowed)
    }
    installRuntimeCrypto(in: api)
    installRuntimeZlib(in: api)
    var syntheticPump: RuntimeSyntheticDuplex?
    if syntheticDuplexMode {
        guard let token = request["duplexSession"] as? String,
              let session = UUID(uuidString: token), let pump = RuntimeSyntheticDuplex(session:session),
              pump.install(in:context,api:api) else { return false }
        syntheticPump = pump
    }
    #if KEYLANE_LOCAL_STORE_TEST
    installTrialProcessBridge(api)
    let fetchPump = TrialFetchPump(api)
    #endif
    context.setObject(api, forKeyedSubscript: "keylane" as NSString)
    context.evaluateScript("Object.freeze(globalThis.keylane)")
    installRuntimeWebPlatform(in: context) { failed = true }
    installRuntimeMonotonicClock(in: context)
    var windowSeconds: Int?
    #if KEYLANE_LOCAL_STORE_TEST
    if let window = request["timerWindowSeconds"] as? Int {
        guard (15...120).contains(window), request["shortTimers"] as? Bool == true else { return false }
        windowSeconds = window
    }
    #endif
    let timers = request["shortTimers"] as? Bool == true ? ShortCommandTimers(windowSeconds: windowSeconds) : nil
    if let timers { timers.install(in: context) }
    // Capture the Promise and property primitives before running guest code.
    // The optional timer queue is pumped only while this command is pending.
    let invokeCommand = context.evaluateScript("""
        (() => {
            const hasOwn = Function.prototype.call.bind(Object.prototype.hasOwnProperty);
            const freeze = Object.freeze;
            const resolve = Promise.resolve.bind(Promise);
            const then = Function.prototype.call.bind(Promise.prototype.then);
            return (exports, args, host, expectsCommand, finish) => {
                if (exports == null || !hasOwn(exports, "default")) {
                    finish(!expectsCommand);
                    return;
                }
                const command = exports.default;
                if (typeof command !== "function") {
                    finish(false);
                    return;
                }
                then(resolve(command(freeze({ arguments: args, launchType: host.type ?? "userInitiated", launchContext: host.context == null ? undefined : JSON.parse(host.context), fallbackText: host.fallbackText }))), async () => {
                    try {
                        if (globalThis.keylane.desktopGrants?.includes("feedback.toast")) await globalThis.__keylaneFinishToast?.();
                        finish(true);
                    } catch { finish(false); }
                }, () => finish(false));
            };
        })()
        """)
    context.evaluateScript(script)
    context.evaluateScript("delete globalThis.__keylaneMonotonicNS")
    guard !failed, let invokeCommand,
          let namespace = context.objectForKeyedSubscript("__keylaneCommandExports") else { return false }
    var completed: Bool?
    let finish: @convention(block) (Bool) -> Void = { success in completed = success }
    guard let callback = JSValue(object: finish, in: context) else { return false }
    invokeCommand.call(withArguments: [namespace, argumentObject, invocationObject, !arguments.isEmpty, callback])
    while !failed && completed == nil {
        #if KEYLANE_LOCAL_STORE_TEST
        if let fetchPump, fetchPump.pending {
            _ = timers?.fireReady()
            if !failed && completed == nil && fetchPump.pending { fetchPump.step() }
            continue
        }
        #endif
        if let syntheticPump {
            _ = timers?.fireReady()
            if completed == nil && !failed { guard syntheticPump.step(keepGoing: { !failed && completed == nil }) else { return false } }
        }
        else { guard timers?.fireNext() == true else { return false } }
    }
    guard !failed, completed == true else { return false }
    if let syntheticPump {
        guard syntheticPump.finish() else { return false }
        while syntheticPump.hasOutput { guard syntheticPump.step(keepGoing: { false }) else { return false } }
        if !syntheticFetchMode { return true }
        let flags = fcntl(STDOUT_FILENO, F_GETFL)
        guard flags >= 0, fcntl(STDOUT_FILENO, F_SETFL, flags & ~O_NONBLOCK) == 0 else { return false }
    }
    var response: [String: Any] = ["effects": effects]
    if !diagnosticSamples.isEmpty { response["diagnostics"] = diagnosticSamples }
    if let cacheUpdate {
        response["cache"] = cacheUpdate.base64EncodedString()
    }
    if let localStorageUpdate {
        response["localStorage"] = localStorageUpdate.base64EncodedString()
    }
    if let supportUpdate {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard SupportFileMap.isValid(supportUpdate, metadata: attributes.values) else { return false }
        response["supportFiles"] = try encoder.encode(supportUpdate).base64EncodedString()
        response["supportMetadata"] = try JSONSerialization.jsonObject(with: encoder.encode(attributes.values))
    }
    let output = try JSONSerialization.data(withJSONObject: response, options: [.withoutEscapingSlashes])
    guard output.count <= 192 * 1024 else { return false }
    if framed || bootstrapMode {
        let frame = try JSONSerialization.data(withJSONObject: ["result": response], options: [.withoutEscapingSlashes])
        try FileHandle.standardOutput.write(contentsOf: frame + Data([10]))
    } else {
        try FileHandle.standardOutput.write(contentsOf: output)
    }
    return true
}

exit((try? evaluate()) == true ? 0 : 71)
