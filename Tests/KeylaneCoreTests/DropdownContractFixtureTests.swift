import Foundation
import XCTest
import os

@testable import KeylaneCore

final class DropdownContractFixtureTests: XCTestCase {

    func testUnmatchedDropdownTitleIsBoundedAndCannotForgeSelection() throws {
        typealias Dropdown = MacOSReviewedViewSession.ListSnapshot.Dropdown
        func valid(_ fields: [String: String]) throws -> Bool {
            var payload: [String: Any] = fields
            payload["sections"] = [["options": [["value": "a", "title": "Alpha"]]]]
            let data = try JSONSerialization.data(withJSONObject: payload)
            return try JSONDecoder().decode(Dropdown.self, from: data).valid
        }
        XCTAssertTrue(try valid(["unmatchedTitle": "missing"]))
        XCTAssertFalse(try valid(["unmatchedTitle": "missing", "value": "a"]))
        XCTAssertFalse(try valid(["unmatchedTitle": String(repeating: "x", count: 97)]))
        XCTAssertFalse(try valid(["value": "missing"]))
    }

    func testSyntheticSessionAndBounds() throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["DROPDOWN_BUNDLE"], let helper = env["DROPDOWN_HELPER"] else {
            throw XCTSkip("fixture required")
        }
        let source = try String(contentsOfFile: bundle, encoding: .utf8)
        for kind in ["list", "grid"] {
            for mode in ["local", "remote"] {
                let mailbox = MacOSReviewedViewSession.Mailbox()
                var launch = StoreGuestLaunchContext(arguments: ["kind": kind, "mode": mode])
                launch.mode = .view
                try MacOSReviewedViewSession.run(
                    helper: URL(fileURLWithPath: helper), source: source, process: MacOSOwnedHelperProcess(),
                    timeout: .seconds(5), capabilities: ["view.render"], launch: launch, mailbox: mailbox,
                    isCurrent: { true },
                    publish: { frame, revision in
                        let dropdown = try XCTUnwrap(frame.list?.dropdown)
                        XCTAssertTrue(frame.list?.valid == true)
                        XCTAssertEqual(dropdown.sections.count, 3)
                        XCTAssertEqual(dropdown.throttle, mode == "remote")
                        XCTAssertEqual(dropdown.sections[1].options[1].keywords, ["needle", "alias"])
                        switch revision {
                        case 0:
                            XCTAssertEqual(dropdown.value, "a")
                            let e = MacOSReviewedViewSession.Event.listDropdownQuery("needle")
                            XCTAssertTrue(e.allowed(in: frame))
                            XCTAssertTrue(mailbox.submit(.action(e), revision: revision))
                        case 1:
                            let e = MacOSReviewedViewSession.Event.listDropdown("b")
                            XCTAssertTrue(e.allowed(in: frame))
                            XCTAssertFalse(MacOSReviewedViewSession.Event.listDropdown("bad").allowed(in: frame))
                            XCTAssertTrue(mailbox.submit(.action(e), revision: revision))
                        default:
                            XCTAssertEqual(dropdown.value, "b")
                            XCTAssertTrue(mailbox.submit(.finish, revision: revision))
                        }
                    })
            }
        }
    }
    func testDropdownKeywordBounds() throws {
        func valid(_ keywords: [String]) throws -> Bool {
            let data = try JSONSerialization.data(withJSONObject: ["value": "a", "title": "A", "keywords": keywords])
            return
                (try? JSONDecoder().decode(MacOSReviewedViewSession.ListSnapshot.Dropdown.Option.self, from: data).valid)
                == true
        }
        XCTAssertTrue(try valid(["needle", "alias"]))
        XCTAssertFalse(try valid(Array(repeating: "x", count: 13)))
        XCTAssertFalse(try valid([String(repeating: "x", count: 129)]))
    }
    func testQueueThroughRealSession() throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["DROPDOWN_BUNDLE"], let helper = env["DROPDOWN_HELPER"] else {
            throw XCTSkip("fixture required")
        }
        let source = try String(contentsOfFile: bundle, encoding: .utf8)
        for kind in ["list", "grid"] {
            for throttled in [false, true] {
                let mailbox = MacOSReviewedViewSession.Mailbox()
                let queue = OSAllocatedUnfairLock(initialState: DropdownSearchQueue())
                queue.withLock { q in
                    for text in ["a", "ab", "abc"] { XCTAssertTrue(q.enqueue(text, throttled: throttled)) }
                    if throttled { q.release() }
                }
                let frames = OSAllocatedUnfairLock(initialState: [String]())
                var launch = StoreGuestLaunchContext(arguments: ["kind": kind, "mode": throttled ? "remote" : "local"])
                launch.mode = .view
                try MacOSReviewedViewSession.run(
                    helper: URL(fileURLWithPath: helper), source: source, process: MacOSOwnedHelperProcess(),
                    timeout: .seconds(5), capabilities: ["view.render"], launch: launch, mailbox: mailbox,
                    isCurrent: { true },
                    publish: { frame, revision in
                        let title = frame.list?.sections.first?.rows.first?.title ?? ""
                        frames.withLock { $0.append(title) }
                        let query = queue.withLock { q -> String? in
                            let value = q.firstReady
                            if value != nil { q.removeFirst() }
                            return value
                        }
                        if let query {
                            let event = MacOSReviewedViewSession.Event.listDropdownQuery(query)
                            XCTAssertTrue(event.allowed(in: frame))
                            XCTAssertTrue(mailbox.submit(.action(event), revision: revision))
                        } else if frame.list?.dropdown?.value != "b" {
                            XCTAssertTrue(mailbox.submit(.action(.listDropdown("b")), revision: revision))
                        } else {
                            XCTAssertTrue(mailbox.submit(.finish, revision: revision))
                        }
                    })
                let final = frames.withLock { $0.last ?? "" }
                XCTAssertEqual(final, throttled ? "queries:abc changes:a,b" : "queries:a,ab,abc changes:a,b")
            }
        }
    }

}
