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
        let output: AIBoundedProcess.Output
        do {
            output = try await AIBoundedProcess.run(executable, arguments, directory: Self.workingDirectory,
                                                   timeout: .seconds(3), outputLimit: 4_096)
        } catch is AIBoundedProcess.Timeout {
            return try AIToolResult(text: "命令运行超时，已请求终止。不要自动重试。", isError: true)
        }
        let exitCode = output.status
        let exitedNormally = output.exitedNormally
        let suffix = output.truncated ? "\n（输出已截断）" : ""
        let status = exitedNormally ? "退出码：\(exitCode)" : "终止信号：\(exitCode)"
        return try AIToolResult(text: status + "\n" + String(decoding: output.bytes, as: UTF8.self) + suffix,
                                isError: !exitedNormally || exitCode != 0)
    }
}
