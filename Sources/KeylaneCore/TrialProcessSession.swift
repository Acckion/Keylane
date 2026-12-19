#if KEYLANE_LOCAL_STORE_TEST
import Darwin
import Foundation

package enum TrialProcesses {
    private static let permission = TrialPermission(key: "extensions.trial.allowHostProcesses.v1")
    package static var enabled: Bool {
        get { permission.enabled }
        set { permission.enabled = newValue }
    }
    static func lease(_ ticket: StoreGuestRunTicket) -> (@Sendable () -> Bool)? {
        permission.lease(ticket)
    }
}

// Keep supervised child handles distinct from explicitly addressed system PIDs.
final class TrialProcessSession {
    struct Request: Decodable {
        let op: String
        let id, signal, timeout: Int?
        let file, cwd: String?
        let args: [String]?
        let env: [String:String]?
        let input: Data?
    }
    private var children = [Int: Child]()
    private var next = 0
    private let allowed: () -> Bool
    private let helper: pid_t?
    init(helper: pid_t? = nil, allowed: @escaping () -> Bool) {
        self.helper = helper
        self.allowed = allowed
    }
    deinit { children.removeAll() }

    // One supervisor thread owns each child until it is reaped. Keep the pipes
    // nonblocking so a full stderr or an unread stdin cannot stall cancellation.
    private final class Child {
        let pid: pid_t
        let out = Pipe(), err = Pipe(), stdin = Pipe()
        let deadline: ContinuousClock.Instant
        var input: Data
        var status: Int32?
        var timedOut = false
        var stdout = Data(), stderr = Data()
        init(_ request: Request, allowed: () -> Bool) throws {
            guard let file = request.file, !file.isEmpty else { throw POSIXError(.EINVAL) }
            let args = [file] + (request.args ?? [])
            var env = ["PATH":"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                       "HOME": NSHomeDirectory(), "LANG":"en_US.UTF-8", "TMPDIR":NSTemporaryDirectory()]
            for (k,v) in request.env ?? [:] {
                guard !k.isEmpty, !k.contains("=") else { throw POSIXError(.EINVAL) }
                env[k] = v
            }
            let cwd = request.cwd ?? NSHomeDirectory()
            guard cwd.hasPrefix("/"), !cwd.utf8.contains(0), args.count <= 256,
                  !(args + Array(env.keys) + Array(env.values)).contains(where: { $0.utf8.contains(0) }) else { throw POSIXError(.EINVAL) }
            let executable = file.contains("/") ? file : env["PATH"]!.split(separator: ":").map { "\($0)/\(file)" }
                .first { $0.hasPrefix("/") && access($0, X_OK) == 0 } ?? ""
            guard !executable.isEmpty else { throw POSIXError(.ENOENT) }
            input = request.input ?? Data()
            let timeout = request.timeout ?? 0
            deadline = .now + .milliseconds(timeout > 0 ? min(4000, timeout) : 4000)
            var actions: posix_spawn_file_actions_t?, attrs: posix_spawnattr_t?
            func check(_ code: Int32) throws {
                if code != 0 { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            }
            try check(posix_spawn_file_actions_init(&actions))
            defer { posix_spawn_file_actions_destroy(&actions) }
            try check(posix_spawnattr_init(&attrs))
            defer { posix_spawnattr_destroy(&attrs) }
            try check(posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP)))
            try check(posix_spawnattr_setpgroup(&attrs, 0))
            try check(posix_spawn_file_actions_addchdir_np(&actions, cwd))
            for (i,h) in [stdin.fileHandleForReading, out.fileHandleForWriting, err.fileHandleForWriting].enumerated() {
                try check(posix_spawn_file_actions_adddup2(&actions, h.fileDescriptor, Int32(i)))
            }
            for h in [out.fileHandleForReading, err.fileHandleForReading, stdin.fileHandleForWriting] {
                guard fcntl(h.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else { throw POSIXError(.EIO) }
            }
            guard fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw POSIXError(.EIO) }
            let argv = args.map { strdup($0) } + [nil], envp = env.map { strdup("\($0)=\($1)") } + [nil]
            defer { (argv + envp).forEach { free($0) } }
            var child: pid_t = 0
            guard allowed() else { throw POSIXError(.EACCES) }
            try check(argv.withUnsafeBufferPointer { a in envp.withUnsafeBufferPointer { e in
                posix_spawn(&child, executable, &actions, &attrs, a.baseAddress!, e.baseAddress!)
            } })
            pid = child
            try? stdin.fileHandleForReading.close()
            try? out.fileHandleForWriting.close()
            try? err.fileHandleForWriting.close()
        }
        func stop() {
            guard status == nil else { return }
            Darwin.kill(-pid, SIGKILL)
            Darwin.kill(pid, SIGKILL)
            var value: Int32 = 0
            while waitpid(pid, &value, 0) < 0 && errno == EINTR {}
            status = value
        }
        deinit { stop() }
        func pump() {
            guard status == nil else { return }
            if ContinuousClock.now >= deadline { timedOut = true; stop(); return }
            let writer = stdin.fileHandleForWriting
            if !input.isEmpty {
                let n = input.withUnsafeBytes { Darwin.write(writer.fileDescriptor, $0.baseAddress!, $0.count) }
                if n > 0 { input.removeFirst(n) }
                if n < 0 && errno == EPIPE { input.removeAll() }
            }
            if input.isEmpty { try? writer.close() }
            func drain(_ pipe: Pipe, _ bytes: inout Data) {
                var buf = [UInt8](repeating: 0, count: 8192)
                while bytes.count < 262144 {
                    let n = Darwin.read(pipe.fileHandleForReading.fileDescriptor, &buf, buf.count)
                    if n <= 0 { break }
                    bytes.append(contentsOf: buf.prefix(n))
                }
            }
            drain(out, &stdout); drain(err, &stderr)
            var value: Int32 = 0
            let waited = waitpid(pid, &value, WNOHANG)
            if waited < 0 && errno == ECHILD {
                // No longer owned: never signal a potentially recycled PID.
                status = 1 << 8
            } else if waited == pid {
                status = value
                drain(out, &stdout); drain(err, &stderr)
            }
        }
    }
    func reply(_ data: Data) -> [String:Any] {
        guard allowed(), let r = try? JSONDecoder().decode(Request.self, from: data) else { return ["error":"EACCES"] }
        if r.op == "signal" {
            guard let id = r.id, let target = pid_t(exactly: id), target != Int32.min,
                  let n = r.signal, (0..<Int(NSIG)).contains(n) else { return ["error":"EINVAL"] }
            // The helper starts in a fresh group whose ID equals its PID.
            guard abs(target) > 1, target != getpid(), target != -getpgrp(),
                  abs(target) != helper else { return ["error":"EPERM"] }
            guard allowed() else { return ["error":"EACCES"] }
            if Darwin.kill(target, Int32(n)) == 0 { return [:] }
            switch errno {
            case EPERM: return ["error":"EPERM"]
            case ESRCH: return ["error":"ESRCH"]
            case EINVAL: return ["error":"EINVAL"]
            default: return ["error":"EIO"]
            }
        }
        if r.op == "start" {
            guard next < 64, children.count < 8 else { return ["error":"EAGAIN"] }
            do {
                let child = try Child(r, allowed: allowed)
                next += 1
                children[next] = child
                return ["id":next, "pid":child.pid]
            } catch let e as POSIXError {
                let codes: [POSIXErrorCode:String] = [.ENOENT:"ENOENT", .EACCES:"EACCES", .EINVAL:"EINVAL", .ENOTDIR:"ENOTDIR", .ENOEXEC:"ENOEXEC"]
                return ["error":codes[e.code] ?? "EIO"]
            }
            catch { return ["error":"EIO"] }
        }
        guard let id = r.id, let child = children[id] else { return ["error":"ESRCH"] }
        if r.op == "kill" {
            guard let n = r.signal, (0..<Int(NSIG)).contains(n), child.status == nil,
                  Darwin.kill(-child.pid, Int32(n)) == 0 else { return ["error":"ESRCH"] }
            return [:]
        }
        guard r.op == "read" else { return ["error":"EINVAL"] }
        child.pump()
        if child.status == nil && child.stdout.isEmpty && child.stderr.isEmpty {
            usleep(2000)
            child.pump()
        }
        guard allowed() else { return ["error":"EACCES"] }
        func take(_ data: inout Data) -> String {
            let chunk = data.prefix(8192)
            data.removeFirst(chunk.count)
            return chunk.base64EncodedString()
        }
        var result: [String:Any] = ["out":take(&child.stdout), "err":take(&child.stderr)]
        if let status = child.status, child.stdout.isEmpty && child.stderr.isEmpty {
            children[id] = nil
            result["status"] = (status >> 8) & 255
            result["signal"] = status & 127
            if child.timedOut { result["error"] = "ETIMEDOUT" }
        }
        return result
    }
    func serve(_ fd: Int32) {
        defer { close(fd); children.removeAll() }
        var buffer = Data(), bytes = [UInt8](repeating: 0, count: 8192)
        while allowed() {
            for child in children.values { child.pump() }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&p, 1, children.isEmpty ? 100 : 10)
            if ready == 0 { continue }
            guard ready > 0 else { return }
            let n = Darwin.read(fd, &bytes, bytes.count)
            guard n > 0, n + buffer.count <= 65536 else { return }
            buffer.append(contentsOf: bytes.prefix(n))
            guard buffer.last == 10 else { continue }
            guard let encoded = try? JSONSerialization.data(withJSONObject: reply(buffer)) else { return }
            buffer.removeAll(keepingCapacity: true)
            let frame = encoded + Data([10])
            guard frame.withUnsafeBytes({ Darwin.write(fd, $0.baseAddress!, $0.count) }) == frame.count else { return }
        }
    }
}
#endif
