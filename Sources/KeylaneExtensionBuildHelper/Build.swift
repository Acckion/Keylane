import Foundation
import Darwin
#if SWIFT_PACKAGE
import KeylaneCore
#endif

// First-party signed integration fixture. Not shipped or selectable by manifest.
// It uses the real Core data contract; product profile/XPC enrollment is pending.
private final class Supervisor: @unchecked Sendable {
    private let lock = NSLock()
    private var child: pid_t?
    private(set) var stopped = false
    func stop() { lock.withLock { stopped = true; if let child { kill(child, SIGKILL) } } }
    func spawn(_ body: () throws -> pid_t) throws -> pid_t {
        try lock.withLock {
            guard !stopped else { throw CancellationError() }
            let pid = try body(); child = pid; return pid
        }
    }
    func wait(_ pid: pid_t) throws {
        // Observe without reaping so cancellation cannot signal a reused PID.
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) != 0 {
            guard errno == EINTR else { throw CocoaError(.fileReadUnknown) }
        }
        try lock.withLock {
            var status: Int32 = 0
            guard waitpid(pid, &status, 0) == pid else { throw CocoaError(.fileReadUnknown) }
            child = nil
            guard !stopped else { throw CancellationError() }
            guard status == 0 else { throw MacOSExtensionBuild.Failure.project }
        }
    }
    var isStopped: Bool { lock.withLock { stopped } }
    func cleanup() {
        lock.withLock {
            guard let pid = child else { return }
            stopped = true; kill(pid, SIGKILL)
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 { if errno != EINTR { break } }
            child = nil
        }
    }
}

@available(macOS 26.0, *)
@main private enum BuildHelper {
    typealias Build = MacOSExtensionBuild
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        var core = rlimit(rlim_cur: 0, rlim_max: 0); setrlimit(RLIMIT_CORE, &core)
        do { try run() } catch is CancellationError { exit(75) }
        catch { exit(70) } // never expose source bodies/compiler diagnostics
    }
    static func run() throws {
        guard fcntl(3, F_GETFD) >= 0 else { throw Build.Failure.project }
        let supervisor = Supervisor()
        defer { supervisor.cleanup() }
        let parent = DispatchSource.makeReadSource(fileDescriptor: 3, queue: .global())
        parent.setEventHandler { supervisor.stop() }; parent.resume()
        defer { parent.cancel() }
        var input = Data()
        while let part = try FileHandle.standardInput.read(upToCount: 65536), !part.isEmpty {
            guard part.count <= 46 * 1024 * 1024 - input.count else { throw Build.Failure.limit }
            input.append(part)
        }
        let request = try Build.Request.decode(input)
        guard !supervisor.isStopped else { throw CancellationError() }
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let compiler = executable.deletingLastPathComponent().appendingPathComponent("esbuild")
        func verify() throws {
            guard Build.hash(try Data(contentsOf: executable)) == request.recipe.helperSHA256,
                  Build.hash(try Data(contentsOf: compiler)) == request.recipe.compilerSHA256 else { throw Build.Failure.toolchainChanged }
        }
        try verify()
        let scratch = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("keylane-m1-build-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
#if M1_FIXTURE
        // First-party negative control only: an existing, harmless neighboring
        // source demonstrates the metadata fence, rather than a missing path.
        let neighbor = scratch.deletingLastPathComponent().appendingPathComponent("keylane-m1-neighbor-" + request.id.uuidString + ".js")
        var neighborCreated = false, outsideInputRead = false
#endif
        defer {
            supervisor.cleanup()
            let removed: Bool
            do {
#if M1_FIXTURE
                if neighborCreated { try FileManager.default.removeItem(at: neighbor) }
#endif
                try FileManager.default.removeItem(at: scratch); removed = true
            } catch { removed = false }
#if M1_FIXTURE
            var record: [String: Bool] = ["scratchRemoved": removed, "cancelled": supervisor.isStopped]
            if outsideInputRead { record["outsideInputRead"] = true }
            if let data = try? Build.encode(record) { try? FileHandle.standardError.write(contentsOf: data) }
#endif
            if !removed { exit(74) }
        }
#if M1_FIXTURE
        try Data("export default 42;".utf8).write(to: neighbor, options: .withoutOverwriting)
        neighborCreated = true
#endif
        let deadline = DispatchSource.makeTimerSource(queue: .global())
        deadline.schedule(deadline: .now() + .seconds(20)); deadline.setEventHandler { supervisor.stop() }; deadline.resume()
        defer { deadline.cancel() }
        // The staging root is a new, private fixture directory. Every path was
        // validated before any write; no archive links or caller output path.
        for file in request.plan.files {
            if supervisor.isStopped { throw CancellationError() }
            let destination = scratch.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try file.body.write(to: destination, options: .withoutOverwriting)
        }
        var fileLimit = rlimit(rlim_cur: 8 * 1024 * 1024, rlim_max: 8 * 1024 * 1024)
        var cpuLimit = rlimit(rlim_cur: 20, rlim_max: 20)
        guard setrlimit(RLIMIT_FSIZE, &fileLimit) == 0, setrlimit(RLIMIT_CPU, &cpuLimit) == 0 else { throw Build.Failure.limit }
        func compile(_ arguments: [String]) throws {
            let pid = try supervisor.spawn {
                var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
                guard posix_spawn_file_actions_init(&actions) == 0 else { throw Build.Failure.project }
                defer { posix_spawn_file_actions_destroy(&actions) }
                guard posix_spawnattr_init(&attributes) == 0 else { throw Build.Failure.project }
                defer { posix_spawnattr_destroy(&attributes) }
                guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0,
                      posix_spawn_file_actions_addchdir(&actions, scratch.path) == 0 else { throw Build.Failure.project }
                for fd: Int32 in 0...2 {
                    guard posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0) == 0 else { throw Build.Failure.project }
                }
                let argv = arguments.map { strdup($0) } + [nil]
                let env = [strdup("PATH=/usr/bin:/bin"), nil]
                defer { for arg in argv { free(arg) }; for value in env { free(value) } }
                var pid: pid_t = 0
                let error = argv.withUnsafeBufferPointer { args in env.withUnsafeBufferPointer { environment in
                    posix_spawn(&pid, compiler.path, &actions, &attributes, args.baseAddress!, environment.baseAddress!)
                } }
                guard error == 0, pid > 0 else { throw Build.Failure.project }; return pid
            }
            try supervisor.wait(pid)
        }
        try DynamicRequire.prepare(request.plan, scratch: scratch, compiler: compiler, compile: compile)
        var commands: [Build.File] = []
        var outputBytes = 0
        for (index, entry) in request.plan.entries.enumerated() {
            let out = "__m1-output-\(index).js", meta = "__m1-output-\(index).json"
            // Output names are outside src/assets/node_modules and reserved in
            // the input validation below, so source cannot prepopulate them.
            guard !request.plan.files.contains(where: { $0.path == out || $0.path == meta }) else { throw Build.Failure.collision }
            #if KEYLANE_LOCAL_STORE_TEST
            let compilerEntry = request.plan.compilerEntry(entry)
            #else
            let compilerEntry = entry
            #endif
            var arguments = [compiler.path, "./" + compilerEntry, "--bundle", "--platform=neutral", "--format=iife",
                             "--global-name=__keylaneCommandExports", "--charset=utf8", "--main-fields=module,main", "--tsconfig-raw={}", "--log-level=error",
                             "--legal-comments=inline",
                             // Keep esbuild's current order and add the reviewed
                             // runtime's CommonJS extension/index fallback last.
                             "--resolve-extensions=.tsx,.ts,.jsx,.js,.css,.json,.cjs",
                             "--outfile=" + out, "--metafile=" + meta]
            if request.plan.viewEntries?.contains(entry) == true {
                arguments += ["--alias:@raycast/api=./" + Build.viewAPIAdapterPath,
                              "--alias:@raycast/utils=./" + Build.viewUtilsAdapterPath]
            }
            #if KEYLANE_LOCAL_STORE_TEST
            // The Tinycast adapter uses host processes only with a separate runtime lease.
            // Without it these aliases retain the restricted SQLite projection.
            let sql = MacOSNodeSQLiteExec.databaseFile
            let cli = MacOSNodeSQLiteExec.file
            if request.plan.localSQLiteImports == true {
                arguments += ["--alias:child_process=./" + cli.path, "--alias:node:child_process=./" + cli.path,
                              "--alias:node:sqlite=./" + sql.path]
            }
            if request.plan.viewEntries?.contains(entry) != true,
               request.plan.files.contains(where: { $0.path == Build.noViewUtilsAdapterPath }) {
                arguments.append("--alias:@raycast/utils=./" + Build.noViewUtilsAdapterPath)
            }
            #endif
            if request.plan.viewEntries?.contains(entry) ?? request.plan.files.contains(where: { $0.path == Build.reactViewRuntimeModule }) {
                arguments += ["--jsx=automatic", #"--define:process.env.NODE_ENV="production""#]
            }
            let timerMain = Build.timerAdapterRoot + "/index.js"
            let timerPromises = Build.timerAdapterRoot + "/promises.js"
            let timerFiles = Set(request.plan.files.map(\.path))
            guard timerFiles.contains(timerMain) == timerFiles.contains(timerPromises) else { throw Build.Failure.project }
            let timerViewEntry = request.plan.viewEntries.map { $0.contains(entry) }
                ?? request.plan.files.contains(where: { $0.path == Build.reactViewRuntimeModule })
            if timerFiles.contains(timerMain) && (!timerViewEntry || request.plan.timerViewEntries?.contains(entry) == true) {
                for name in ["timers", "node:timers"] {
                    arguments.append("--alias:" + name + "=./" + timerMain)
                }
                for name in ["timers/promises", "node:timers/promises"] {
                    arguments.append("--alias:" + name + "=./" + timerPromises)
                }
            }
            if timerFiles.contains("node_modules/@keylane/node-module/index.cjs") {
                guard request.plan.files.first(where: { $0.path == "node_modules/@keylane/node-module/index.cjs" })?.body == MacOSNodeModule.file.body else { throw Build.Failure.project }
                let roots: [(String, String)] = [
                    ("PATH", "node-path/index.js"), ("OS", "node-os/index.js"), ("UTIL", "node-util/index.js"),
                    ("UTIL_TYPES", "node-util/types.cjs"), ("PROCESS", "node-process/index.js"), ("CONSOLE", "node-console/index.cjs"), ("BUFFER", "node-buffer/index.js"),
                    ("EVENTS", "node-events/index.js"), ("STREAM", "node-stream/index.js"), ("STREAM_PROMISES", "node-stream/promises.js"),
                    ("CRYPTO", "node-crypto/index.js"), ("ZLIB", "node-zlib/index.js"), ("DGRAM", "node-dgram/index.js"), ("HTTP", "node-http-headers/index.js"),
                    ("ASSERT", "node-assert/index.js"), ("ASSERT_STRICT", "node-assert/strict.cjs"),
                    ("DIAGNOSTICS", "node-diagnostics/index.js"), ("STRING_DECODER", "node-string-decoder/index.js"),
                    ("PUNYCODE", "node-punycode/index.js"), ("QUERYSTRING", "node-querystring/index.js"), ("ASYNC_HOOKS", "node-async-hooks/index.js"),
                    ("URL", "node-url/index.js"), ("FS", "reviewed-assets/index.js"), ("FS_PROMISES", "reviewed-assets/promises.js")
                ]
                for (name, path) in roots {
                    let enabled = timerFiles.contains("node_modules/@keylane/" + path) && (name != "FS_PROMISES" || timerFiles.contains("node_modules/@keylane/reviewed-assets/index.js"))
                    arguments.append("--define:__KL_" + name + "__=" + (enabled ? "true" : "false"))
                }
                let timersAllowed = timerFiles.contains(timerMain) && (!timerViewEntry || request.plan.timerViewEntries?.contains(entry) == true)
                arguments.append("--define:__KL_TIMERS__=" + (timersAllowed ? "true" : "false"))
                let reviewedRenderer = timerViewEntry && timerFiles.contains(Build.reactViewRuntimeModule)
                for (name, path) in [("REACT", "index.js"), ("REACT_JSX", "jsx-runtime.js"), ("REACT_JSX_DEV", "jsx-dev-runtime.js")] {
                    let enabled = reviewedRenderer && timerFiles.contains("node_modules/react/" + path)
                    arguments.append("--define:__KL_" + name + "__=" + (enabled ? "true" : "false"))
                }
                let apiPath = request.plan.viewEntries?.contains(entry) == true ? Build.viewAPIAdapterPath : "node_modules/@raycast/api/index.js"
                arguments.append("--define:__KL_RAYCAST__=" + (timerFiles.contains(apiPath) ? "true" : "false"))
                for name in ["module", "node:module"] { arguments.append("--alias:" + name + "=./node_modules/@keylane/node-module/index.cjs") }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-path/index.js" }) {
                for name in ["path", "node:path"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-path/index.js")
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-string-decoder/index.js" }) {
                for name in ["string_decoder", "node:string_decoder"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-string-decoder/index.js")
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-assert/index.js" }) {
                for name in ["assert", "node:assert"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-assert/index.js")
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-assert/strict.cjs" }) {
                for name in ["assert/strict", "node:assert/strict"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-assert/strict.cjs")
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-diagnostics/index.js" }) {
                for name in ["diagnostics_channel", "node:diagnostics_channel"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-diagnostics/index.js")
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-stream/index.js" }) {
                for name in ["stream", "node:stream"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-stream/index.js")
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-stream/promises.js" }) {
                for name in ["stream/promises", "node:stream/promises"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-stream/promises.js")
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-events/index.js" }) {
                for name in ["events", "node:events"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-events/index.js")
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-buffer/index.js" }) {
                for name in ["buffer", "node:buffer"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-buffer/index.js")
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-crypto/index.js" }) {
                for name in ["crypto", "node:crypto"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-crypto/index.js")
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-zlib/index.js" }) {
                for name in ["zlib", "node:zlib"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-zlib/index.js")
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-dgram/index.js" }) {
                for name in ["dgram", "node:dgram"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-dgram/index.js")
                }
            }
            let reactRoot = "node_modules/@keylane/react-jsx-dev/"
            if timerFiles.contains(reactRoot + "react.cjs") && timerFiles.contains("node_modules/react/index.js") {
                arguments.append("--alias:react=./" + reactRoot + "react.cjs")
                arguments.append("--alias:react/jsx-runtime=./" + reactRoot + "jsx.cjs")
            }
            if timerFiles.contains(reactRoot + "index.js") {
                arguments.append("--alias:react/jsx-dev-runtime=./node_modules/@keylane/react-jsx-dev/index.js")
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-http-headers/index.js" }) {
                let root = "node_modules/@keylane/node-http-headers/"
                // Client libraries import these modules eagerly. Only HTTPS upgrade
                // can reach the reviewed transport. Direct connect always fails.
                if timerFiles.contains(root + "raw-denied.cjs") {
                    for name in ["net", "node:net", "tls", "node:tls"] {
                        arguments.append("--alias:" + name + "=./" + root + "raw-denied.cjs")
                    }
                    if timerFiles.contains("node_modules/@keylane/node-buffer/index.js") {
                        arguments.append("--inject:./node_modules/@keylane/node-buffer/index.js")
                    }
                }
                for scheme in ["http", "https"] {
                    let entry = root + scheme + ".cjs"
                    let path = timerFiles.contains(entry) ? entry : root + "index.js"
                    for name in [scheme, "node:" + scheme] {
                        arguments.append("--alias:" + name + "=./" + path)
                    }
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-util/index.js" }) {
                for name in ["util", "node:util"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-util/index.js")
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-util/types.cjs" }) {
                for name in ["util/types", "node:util/types"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-util/types.cjs")
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-punycode/index.js" }) {
                for name in ["punycode", "node:punycode"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-punycode/index.js")
                }
            }
            if let suppliedAsyncHooks = request.plan.files.first(where: { $0.path == MacOSNodeAsyncHooks.file.path }) {
                guard suppliedAsyncHooks.body == MacOSNodeAsyncHooks.file.body else { throw Build.Failure.project }
                for name in ["async_hooks", "node:async_hooks"] {
                    arguments.append("--alias:" + name + "=./" + MacOSNodeAsyncHooks.file.path)
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-querystring/index.js" }) {
                for name in ["querystring", "node:querystring"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-querystring/index.js")
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-os/index.js" }) {
                for name in ["os", "node:os"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-os/index.js")
                }
            }
            if let suppliedConsole = request.plan.files.first(where: { $0.path == MacOSNodeConsole.file.path }) {
                guard suppliedConsole.body == MacOSNodeConsole.file.body else { throw Build.Failure.project }
                for name in ["console", "node:console"] {
                    arguments.append("--alias:" + name + "=./" + MacOSNodeConsole.file.path)
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-process/index.js" }) {
                arguments.append("--inject:./node_modules/@keylane/node-process/globals.js")
                for name in ["process", "node:process"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-process/index.js")
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/node-url/index.js" }) {
                arguments.append("--inject:./node_modules/@keylane/node-url/globals.js")
                for name in ["url", "node:url"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/node-url/index.js")
                }
            }
            if request.plan.files.contains(where: { $0.path == "node_modules/@keylane/reviewed-assets/index.js" }) {
                for name in ["fs", "node:fs"] {
                    arguments.append("--alias:" + name + "=./node_modules/@keylane/reviewed-assets/index.js")
                    arguments.append("--alias:" + name + "/promises=./node_modules/@keylane/reviewed-assets/promises.js")
                }
            }
            let metadataURL = scratch.appendingPathComponent(meta)
            func bundle() throws -> (inputs: [String: Any], missing: Set<String>) {
                try compile(arguments)
                let size = try metadataURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
                guard size <= 8 * 1024 * 1024 else { throw Build.Failure.limit }
                guard let metadata = try JSONSerialization.jsonObject(with: Data(contentsOf: metadataURL)) as? [String: Any],
                      let inputs = metadata["inputs"] as? [String: Any],
                      let outputs = metadata["outputs"] as? [String: [String: Any]], outputs.count == 1,
                      let output = outputs[out], let imports = output["imports"] as? [[String: Any]] else { throw Build.Failure.response }
                #if KEYLANE_LOCAL_STORE_TEST
                if compilerEntry != entry {
                    guard output["entryPoint"] as? String == compilerEntry, inputs[entry] != nil,
                          inputs[compilerEntry] != nil else { throw Build.Failure.response }
                }
                #endif
                guard Set(inputs.keys).isSubset(of: Set(request.plan.files.map(\.path))) else {
#if M1_FIXTURE
                    outsideInputRead = true
#endif
                    throw Build.Failure.response
                }
                let missing = try imports.map { item -> String in
                    guard item["kind"] as? String == "require-call", item["external"] as? Bool == true,
                          let id = item["path"] as? String else { throw Build.Failure.response }
                    return id
                }
                return (inputs, Set(missing))
            }
            let first = try bundle()
            if !first.missing.isEmpty {
                try DynamicRequire.retryOptional(inputs: first.inputs, missing: first.missing, scratch: scratch, compiler: compiler, compile: compile) {
                    guard try bundle().missing.isEmpty else { throw Build.Failure.response }
                }
            }
            let outputURL = scratch.appendingPathComponent(out)
            guard (try outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= 4 * 1024 * 1024 else { throw Build.Failure.limit }
            let body = try Data(contentsOf: outputURL)
            guard body.count <= 12 * 1024 * 1024 - outputBytes else { throw Build.Failure.limit }
            outputBytes += body.count; commands.append(.init(path: entry, body: body))
            try FileManager.default.removeItem(at: outputURL)
            try FileManager.default.removeItem(at: metadataURL)
        }
        try verify()
        if supervisor.isStopped { throw CancellationError() }
        let reply = try Build.Reply(id: request.id, recipeDigest: request.recipe.digest, projectDigest: request.plan.digest, commands: commands)
        _ = try Build.Artifact(request: request, reply: reply)
        try FileHandle.standardOutput.write(contentsOf: Build.encode(reply))
    }
}
