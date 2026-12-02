import Darwin
import Foundation

/// The model proposes a typed operation, never an executable, shell string or path.
package struct AILocalCommand: Sendable {
    package static let definition = try! AIToolDefinition(
        name: "keylane_run_local_command", title: "运行本地命令",
        description: "Run one built-in read-only command after user confirmation: macOS version, a month calendar, or a UTC timestamp conversion. Do not retry an unapproved or incomplete operation.",
        parameters: [
            .init("operation", description: "Built-in operation", kind: .choice(["macos_version", "month_calendar", "timestamp_utc"])),
            .init("month", description: "Required only for month_calendar", kind: .integer(minimum: 1, maximum: 12), required: false),
            .init("year", description: "Required only for month_calendar", kind: .integer(minimum: 1970, maximum: 2099), required: false),
            .init("timestamp", description: "Unix seconds, required only for timestamp_utc", kind: .integer(minimum: 0, maximum: 4_102_444_799), required: false)
        ])

    private let executable: String
    private let arguments: [String]
    package static let workingDirectory = "/"
    package var displayCommand: String { ([executable] + arguments).joined(separator: " ") }

    package init(_ input: [String: AIToolValue]) throws {
        try Self.definition.validate(input)
        func integer(_ key: String) throws -> String {
            guard case .number(let number) = input[key] else { throw AIToolContractError.invalidArguments }
            return String(Int(number))
        }
        switch input["operation"] {
        case .string("macos_version") where input.count == 1:
            executable = "/usr/bin/sw_vers"
            arguments = ["-productVersion"]
        case .string("month_calendar") where input.count == 3:
            executable = "/usr/bin/cal"
            arguments = try [integer("month"), integer("year")]
        case .string("timestamp_utc") where input.count == 2:
            executable = "/bin/date"
            arguments = try ["-u", "-r", integer("timestamp"), "+%Y-%m-%dT%H:%M:%SZ"]
        default:
            throw AIToolContractError.invalidArguments
        }
    }

    package func run() async throws -> AIToolResult {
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
        process.currentDirectoryURL = URL(fileURLWithPath: Self.workingDirectory, isDirectory: true)
        process.environment = ["LC_ALL": "C", "TZ": "UTC", "PATH": "/usr/bin:/bin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        try Task.checkCancellation()
        try process.run()
        try? writer.close()
        // These fixed system commands do not spawn long-lived children or trap SIGTERM.
        defer { if process.isRunning { process.terminate() } }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        let outputLimit = 4_096
        var bytes = Data(), buffer = [UInt8](repeating: 0, count: 1024)
        var truncated = false, eof = false
        while true {
            try Task.checkCancellation()
            if clock.now >= deadline {
                return try AIToolResult(text: "命令运行超时，已请求终止。不要自动重试。", isError: true)
            }
            if !eof {
                let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                if count > 0 {
                    let remaining = outputLimit - bytes.count
                    bytes.append(contentsOf: buffer.prefix(min(remaining, count)))
                    truncated = truncated || count > remaining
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
        let exitCode = process.terminationStatus
        let exitedNormally = process.terminationReason == .exit
        let suffix = truncated ? "\n（输出已截断）" : ""
        let status = exitedNormally ? "退出码：\(exitCode)" : "终止信号：\(exitCode)"
        return try AIToolResult(text: status + "\n" + String(decoding: bytes, as: UTF8.self) + suffix,
                                isError: !exitedNormally || exitCode != 0)
    }
}
