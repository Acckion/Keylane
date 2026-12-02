import XCTest
@testable import KeylaneCore

final class AILocalCommandTests: XCTestCase {
    func testRejectsInvalidOrExtraneousParameters() {
        for invalid: [String: AIToolValue] in [
            ["operation": .string("shell")],
            ["operation": .string("macos_version"), "month": .number(1)],
            ["operation": .string("month_calendar"), "year": .number(2000)],
            ["operation": .string("month_calendar"), "month": .number(13), "year": .number(2000)],
            ["operation": .string("timestamp_utc"), "timestamp": .number(0.5)],
            ["operation": .string("timestamp_utc"), "timestamp": .string("0; id")]
        ] {
            XCTAssertThrowsError(try AILocalCommand(invalid))
        }
    }

    func testBuiltInCommandsReturnSuccessfulResults() async throws {
        let version = try await AILocalCommand(["operation": .string("macos_version")]).run()
        XCTAssertFalse(version.isError)
        XCTAssertTrue(version.text.hasPrefix("退出码：0\n"))
        let calendar = try await AILocalCommand(["operation": .string("month_calendar"), "month": .number(2), "year": .number(2000)]).run()
        XCTAssertFalse(calendar.isError)
        XCTAssertTrue(calendar.text.contains("February 2000"))
        XCTAssertTrue(calendar.text.contains("29"))
    }

    func testPreCancelledInvocationDoesNotRun() async throws {
        let command = try AILocalCommand(["operation": .string("macos_version")])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await command.run()
        }
        do {
            _ = try await task.value
            XCTFail("A cancelled invocation returned a result")
        } catch is CancellationError {}
    }
}
