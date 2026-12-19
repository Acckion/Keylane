import Foundation
import XCTest
@testable import KeylaneCore

final class AccessoryColorTests: XCTestCase {
    func testDarkColorSharesTheExistingSizeBound() throws {
        typealias Accessory = MacOSReviewedViewSession.ListSnapshot.Row.Accessory
        for length in [32, 33] {
            let data = try JSONSerialization.data(withJSONObject: [
                "text": "Tag", "darkColor": String(repeating: "x", count: length)
            ])
            let accessory = try JSONDecoder().decode(Accessory.self, from: data)
            XCTAssertEqual(accessory.valid, length == 32)
        }
    }

    func testDatesAndTagsStayDistinctAndBounded() throws {
        typealias Accessory = MacOSReviewedViewSession.ListSnapshot.Row.Accessory
        func decode(_ fields: [String: Any]) throws -> Accessory {
            let data = try JSONSerialization.data(withJSONObject: fields)
            return try JSONDecoder().decode(Accessory.self, from: data)
        }
        let accessory = try decode([
            "text": "Ordinary", "tagDateMilliseconds": 86400000,
            "dateMilliseconds": 0, "tagColor": "#121212", "tagDarkColor": "#eeeeee"
        ])
        XCTAssertTrue(accessory.valid)
        XCTAssertEqual(accessory.tagDate, Date(timeIntervalSince1970: 86400))
        XCTAssertEqual(accessory.date, Date(timeIntervalSince1970: 0))
        XCTAssertFalse(try decode(["dateMilliseconds": 8.65e15]).valid)
        XCTAssertFalse(try decode(["tag": "Mixed", "tagDateMilliseconds": 0]).valid)
        XCTAssertFalse(try decode(["tagDarkColor": String(repeating: "x", count: 33)]).valid)
    }

    func testActualHelperFramePreservesBothColorsAndRowAction() throws {
        guard let path = ProcessInfo.processInfo.environment["ACCESSORY_FRAMES"] else {
            throw XCTSkip("Run the accessory fixture to obtain actual helper frames")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let frames = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let raw = try JSONSerialization.data(withJSONObject: try XCTUnwrap(frames.first))
        let frame = try JSONDecoder().decode(MacOSReviewedViewSession.Detail.self, from: raw)
        let list = try XCTUnwrap(frame.list)
        XCTAssertTrue(list.valid)
        let items = try XCTUnwrap(list.rows.first?.accessories)
        guard items.count == 3 else { XCTFail("Expected dynamic color, tag, and plain accessories"); return }
        XCTAssertEqual(items[0].text, "Dynamic")
        XCTAssertEqual(items[0].color, "#112233")
        XCTAssertEqual(items[0].darkColor, "#aabbcc")
        XCTAssertEqual(items[0].tooltip, "Hint")
        XCTAssertNil(items[1].text)
        XCTAssertEqual(items[1].tag, "Tag")
        XCTAssertEqual(items[1].tagColor, "#123456")
        XCTAssertNil(items[1].darkColor)
        XCTAssertEqual(items[2].text, "Plain")
        XCTAssertNil(items[2].darkColor)
        let action = try XCTUnwrap(frame.actions.first)
        XCTAssertTrue(MacOSReviewedViewSession.Event.action(action.id).allowed(in: frame))
    }
}
