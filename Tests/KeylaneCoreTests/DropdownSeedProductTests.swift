import Foundation
import XCTest
@testable import KeylaneCore

final class DropdownSeedProductTests: XCTestCase {
    func testActualViewFramesDecode() throws {
        guard let path = ProcessInfo.processInfo.environment["DROPDOWN_PRODUCT_FRAMES"] else {
            throw XCTSkip("Run the synthetic dropdown helper probe to obtain frames")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let dictionary = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]])
        XCTAssertEqual(dictionary.count, 12)
        var count = 0
        for (_, frames) in dictionary {
            XCTAssertEqual(frames.count, 4)
            for frame in frames {
                let bytes = try JSONSerialization.data(withJSONObject: frame)
                let detail = try JSONDecoder().decode(MacOSReviewedViewSession.Detail.self, from: bytes)
                let list = try XCTUnwrap(detail.list)
                XCTAssertTrue(list.valid)
                XCTAssertNotNil(list.dropdown?.value)
                count += 1
            }
        }
        XCTAssertEqual(count, 48)
    }
}
