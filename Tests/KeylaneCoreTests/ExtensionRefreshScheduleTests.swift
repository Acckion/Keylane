import XCTest
@testable import KeylaneCore

final class ExtensionRefreshScheduleTests: XCTestCase {
    func testManualRunPreemptsOnlyBackgroundAndNeverOverwritesQueue() {
        typealias Schedule = ExtensionRefreshSchedule
        XCTAssertEqual(Schedule.busyAction(input: .init(), polling: true, queued: false), .preempt)
        XCTAssertEqual(Schedule.busyAction(input: .init(), polling: true, queued: true), .ignore)
        XCTAssertEqual(Schedule.busyAction(input: .init(), polling: false, queued: false), .ignore)
        XCTAssertEqual(Schedule.busyAction(input: .init(type: .background), polling: true, queued: false), .ignore)
        XCTAssertEqual(Schedule.busyAction(input: .init(forwarded: true), polling: true, queued: false), .enqueue)
    }

    func testMenuRefreshCoalescesClicksAndRetiresPendingWork() {
        var queue = ExtensionRefreshSchedule.MenuRefresh()
        queue.request(.init(type: .background))
        queue.request(.init(forwarded: true))
        XCTAssertNil(queue.take())
        queue.request(.init())
        queue.request(.init(fallbackText: "latest"))
        queue.request(.init(type: .background))
        XCTAssertEqual(queue.take()?.fallbackText, "latest")
        XCTAssertNil(queue.take())
        queue.request(.init())
        queue = .init()
        XCTAssertNil(queue.take())
    }

    func testRuntimeOnlyEnrollsWithConsentAndNeverReplacesOnRestart() throws {
        let name = "test.startup." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = ExtensionRuntimePreference(defaults: defaults, selector: "trial")
        XCTAssertEqual(prefs.connection(confirmed: false), .idle)
        XCTAssertEqual(prefs.connection(confirmed: true), .enroll)
        let id = UUID()
        defaults.set(id.uuidString, forKey: "trial")
        XCTAssertEqual(prefs.connection(confirmed: false), .reopen(id))
        XCTAssertEqual(prefs.connection(confirmed: false, replacing: true), .idle)
        prefs.setPaused(true)
        XCTAssertEqual(prefs.connection(confirmed: false), .idle)
        XCTAssertEqual(prefs.connection(confirmed: true), .reopen(id))
        defaults.set("corrupt", forKey: "trial")
        XCTAssertEqual(prefs.connection(confirmed: true), .invalid)
        XCTAssertEqual(defaults.string(forKey: "trial"), "corrupt")
    }

    func testPauseSurvivesRecreationAndPreservesOtherProfiles() throws {
        let name = "test.runtime." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let preference = ExtensionRuntimePreference(defaults: defaults, selector: "trial")
        XCTAssertFalse(preference.shouldConnect)
        defaults.set("existing", forKey: "trial")
        defaults.set("stable", forKey: "daily")
        XCTAssertTrue(preference.shouldConnect)
        preference.setPaused(true)
        XCTAssertFalse(ExtensionRuntimePreference(defaults: defaults, selector: "trial").shouldConnect)
        XCTAssertTrue(ExtensionRuntimePreference(defaults: defaults, selector: "daily").shouldConnect)
        XCTAssertEqual(defaults.string(forKey: "trial"), "existing")
        preference.setPaused(false)
        XCTAssertTrue(preference.shouldConnect)
    }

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
