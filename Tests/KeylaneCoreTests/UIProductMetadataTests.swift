import Foundation
import XCTest
@testable import KeylaneCore

final class UIProductMetadataTests: XCTestCase {
    func testProductFrames() throws {
        guard let path = ProcessInfo.processInfo.environment["UI_PRODUCT_FRAMES"] else {
            throw XCTSkip("Run the synthetic BuildHelper projection probe to obtain UI_PRODUCT_FRAMES")
        }
        let url = URL(fileURLWithPath: path)
        let data = try Data(contentsOf: url)
        let values = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        func frame(_ name: String) throws -> MacOSReviewedViewSession.Detail {
            let value = try XCTUnwrap(values[name])
            return try JSONDecoder().decode(MacOSReviewedViewSession.Detail.self, from: JSONSerialization.data(withJSONObject: value))
        }
        let detail = try frame("detail")
        let rows = try XCTUnwrap(detail.metadata)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0].kind, .label)
        XCTAssertEqual(rows[0].text, "hello")
        XCTAssertEqual(rows[0].icon?.source, "star-16")
        XCTAssertEqual(rows[1].kind, .separator)
        XCTAssertEqual(rows[2].tags?.first?.text, "Ready")
        XCTAssertEqual(rows[2].tags?.first?.color, "raycast-blue")
        XCTAssertEqual(rows[2].tags?.first?.icon?.source, "star-16")
        let list = try XCTUnwrap(frame("section").list)
        XCTAssertTrue(list.valid)
        XCTAssertEqual(list.sections.map(\.title), ["First", "Second"])
        XCTAssertEqual(list.sections[0].subtitle, "Group")
        XCTAssertEqual(list.sections.map { $0.rows.map(\.id) }, [["a"], ["b"]])
        let rich = try frame("rich")
        XCTAssertEqual(rich.metadata?.first?.text, "Ready")
        XCTAssertEqual(rich.metadata?.first?.icon?.source, "star-16")
        XCTAssertEqual(rich.metadata?[1].text, "2020-01-02T03:04:05.000Z")
        XCTAssertEqual(rich.metadata?[2].text, "plain")
    }
}
