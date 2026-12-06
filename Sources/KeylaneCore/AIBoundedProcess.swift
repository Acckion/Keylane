import Darwin
import Foundation

/// Shared worker for fixed system utilities. Callers construct typed, validated argv.
enum AIBoundedProcess {
    struct Timeout: Error {}
    struct Overflow: Error {}
    struct Output {
        let bytes: Data
        let status: Int32
        let exitedNormally: Bool
        let truncated: Bool
    }

    static func run(_ executable: String, _ arguments: [String], directory: String = "/",
                    timeout: Duration, outputLimit: Int, failOnOverflow: Bool = false,
                    input: Data? = nil, stopAfter: (Data) throws -> Bool = { _ in false }) async throws -> Output {
        try Task.checkCancellation()
        let process = Process()
        let output = Pipe()
        let reader = output.fileHandleForReading
        let writer = output.fileHandleForWriting
        let fd = reader.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw AIToolContractError.unavailable }
        defer { try? reader.close(); try? writer.close() }
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        process.environment = ["LC_ALL": "C", "TZ": "UTC", "PATH": "/usr/bin:/bin"]
        let stdin: FileHandle
        if let input {
            guard let temporary = tmpfile() else { throw AIToolContractError.unavailable }
            defer { fclose(temporary) }
            let copied = dup(fileno(temporary))
            guard copied >= 0 else { throw AIToolContractError.unavailable }
            stdin = FileHandle(fileDescriptor: copied, closeOnDealloc: true)
            try stdin.write(contentsOf: input)
            try stdin.seek(toOffset: 0)
        } else { stdin = .nullDevice }
        process.standardInput = stdin
        process.standardOutput = output
        process.standardError = output
        try Task.checkCancellation()
        try process.run()
        try? writer.close()
        // These fixed system commands do not spawn long-lived children or trap SIGTERM.
        defer { if process.isRunning { process.terminate() } }

        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var bytes = Data(), buffer = [UInt8](repeating: 0, count: 1024)
        var truncated = false, eof = false
        while true {
            try Task.checkCancellation()
            if clock.now >= deadline {
                throw Timeout()
            }
            if !eof {
                let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                if count > 0 {
                    let remaining = outputLimit - bytes.count
                    bytes.append(contentsOf: buffer.prefix(min(remaining, count)))
                    truncated = truncated || count > remaining
                    if truncated && failOnOverflow { throw Overflow() }
                    if try stopAfter(bytes) {
                        try Task.checkCancellation()
                        return .init(bytes: bytes, status: 0, exitedNormally: true, truncated: false)
                    }
                    continue
                }
                if count == 0 { eof = true }
                else if errno == EINTR { continue }
                else if errno != EAGAIN && errno != EWOULDBLOCK { throw AIToolContractError.unavailable }
            }
            if eof && !process.isRunning { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try Task.checkCancellation()
        return .init(bytes: bytes, status: process.terminationStatus,
                     exitedNormally: process.terminationReason == .exit, truncated: truncated)
    }
}
