import XCTest

@testable import KeylaneCore

final class DropdownSearchQueueTests: XCTestCase {
    func testOrderedImmediateAndBounded() {
        var q = DropdownSearchQueue()
        for text in ["a", "ab", "abc"] { XCTAssertTrue(q.enqueue(text, throttled: false)) }
        for expected in ["a", "ab", "abc"] {
            XCTAssertEqual(q.firstReady, expected)
            q.removeFirst()
        }
        XCTAssertNil(q.firstReady)
        for i in 0..<DropdownSearchQueue.limit { XCTAssertTrue(q.enqueue(String(i), throttled: false)) }
        XCTAssertFalse(q.enqueue("overflow", throttled: false))
        XCTAssertEqual(q.firstReady, "0")
        for i in 0..<(DropdownSearchQueue.limit - 1) {
            XCTAssertEqual(q.firstReady, String(i))
            q.removeFirst()
        }
        XCTAssertEqual(q.firstReady, "overflow")
    }
    func testLatestOnlyAndRetirement() {
        var q = DropdownSearchQueue()
        for text in ["a", "ab", "abc"] {
            XCTAssertTrue(q.enqueue(text, throttled: true))
            XCTAssertNil(q.firstReady)
        }
        q.release()
        XCTAssertEqual(q.firstReady, "abc")
        q.removeFirst()
        XCTAssertNil(q.firstReady)
        XCTAssertTrue(q.enqueue("pending", throttled: true))
        q.clear()
        q.release()
        XCTAssertNil(q.firstReady)
        XCTAssertTrue(q.enqueue("old", throttled: true))
        q.clear()
        XCTAssertTrue(q.enqueue("new", throttled: false))
        XCTAssertEqual(q.firstReady, "new")
    }
}
