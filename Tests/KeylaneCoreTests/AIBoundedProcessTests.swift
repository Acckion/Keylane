import XCTest
@testable import KeylaneCore

final class AIBoundedProcessTests: XCTestCase {
    func testStrictByteLimitStopsOutputRatherThanReturningPartialResponse() async throws {
        do {
            _ = try await AIBoundedProcess.run("/usr/bin/printf", ["%s", "12345"], timeout: .seconds(1),
                                               outputLimit: 4, failOnOverflow: true)
            XCTFail("An oversized response must not return partial data")
        } catch is AIBoundedProcess.Overflow {}
    }

    func testTimeoutStopsWaitingForSleepingChild() async throws {
        let clock = ContinuousClock()
        let started = clock.now
        do {
            _ = try await AIBoundedProcess.run("/bin/sleep", ["3"], timeout: .milliseconds(50), outputLimit: 128)
            XCTFail("Expected timeout")
        } catch is AIBoundedProcess.Timeout {
            XCTAssertLessThan(started.duration(to: clock.now), .seconds(2))
        }
    }
}
