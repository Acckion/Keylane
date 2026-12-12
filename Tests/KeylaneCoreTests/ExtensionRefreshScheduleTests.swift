import XCTest
@testable import KeylaneCore

final class ExtensionRefreshScheduleTests: XCTestCase {
    func testRefreshIntervals() {
        typealias Schedule = ExtensionRefreshSchedule
        for invalid in [nil, Int.min, -1, 0, 9] as [Int?] {
            XCTAssertTrue(Schedule(kind: .menuBar, commandID: "test", intervalSeconds: invalid) == nil)
        }
        var menu = Schedule(kind: .menuBar, commandID: "test", intervalSeconds: 10)!
        for expected in [10, 20, 40, 80] {
            XCTAssertTrue(menu.delaySeconds == expected)
            menu.record(success: false)
        }
        menu.record(success: true)
        XCTAssertTrue(menu.delaySeconds == 10)
        var phases = Set<Int>()
        for index in 0..<100 {
            let id = "合成-\(index)"
            var schedule = Schedule(kind: .noView, commandID: id, intervalSeconds: 10)!
            let initial = schedule.delaySeconds
            XCTAssertTrue((60..<66).contains(initial))
            phases.insert(initial)
            XCTAssertTrue(initial == Schedule(kind: .noView, commandID: id, intervalSeconds: 60)!.delaySeconds)
            schedule.record(success: false)
            XCTAssertTrue(schedule.delaySeconds == initial + 60)
            for _ in 0..<100 { schedule.record(success: false) }
            XCTAssertTrue(schedule.delaySeconds == 86400)
            schedule.record(success: true)
            XCTAssertTrue(schedule.delaySeconds == initial)
            let long = Schedule(kind: .menuBar, commandID: id, intervalSeconds: 7200)!
            XCTAssertTrue((7200..<7500).contains(long.delaySeconds))
        }
        XCTAssertTrue(phases.count == 6)
        XCTAssertTrue(Schedule(kind: .noView, commandID: "long", intervalSeconds: .max)!.delaySeconds == Int.max)
    }
}
