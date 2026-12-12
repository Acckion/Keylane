#if KEYLANE_LOCAL_STORE_TEST
import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSPrebuiltToastTests: XCTestCase {
    private let show = ["kind": "toast", "value": #"{"operation":"show","id":1,"title":"A","style":"SUCCESS"}"#]
    private let update = ["kind": "toast", "value": #"{"operation":"update","id":1,"title":"B","message":"C","style":"SUCCESS"}"#]
    private let hide = ["kind": "toast", "value": #"{"operation":"hide","id":1}"#]

    private func decode(_ effects: [[String: String]]) throws -> String? {
        try MacOSRestrictedNoViewDriver.decodePrebuiltReply(JSONEncoder().encode(["effects": effects]))
    }

    func testFinalToastOnly() throws {
        XCTAssertNil(try decode([]))
        XCTAssertEqual(try decode([show]), "A")
        XCTAssertEqual(try decode([show, update]), "B — C")
        XCTAssertNil(try decode([show, update, hide]))
    }

    func testRejectsEntireInvalidReply() {
        XCTAssertThrowsError(try decode([update]))
        XCTAssertThrowsError(try decode([show, hide, update]))
        XCTAssertThrowsError(try decode([show, ["kind": "copy", "value": "synthetic"]]))
        XCTAssertThrowsError(try decode([show.merging(["extra": "x"]) { _, new in new }]))
        XCTAssertThrowsError(try decode([["kind": "toast", "value": "{}"]]))
        XCTAssertThrowsError(try decode([show] + Array(repeating: update, count: 8)))
        XCTAssertThrowsError(try MacOSRestrictedNoViewDriver.decodePrebuiltReply(Data(#"{"effects":[],"cache":null}"#.utf8)))
    }
}
#endif
