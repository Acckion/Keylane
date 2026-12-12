import Foundation
import XCTest
@testable import KeylaneCore

final class GridSectionFixtureTests: XCTestCase {
    func testActualFramesGroupingOverridesAndStringRatios() throws {
        guard let path = ProcessInfo.processInfo.environment["GRID_SECTION_FRAMES"] else {
            throw XCTSkip("Offline Grid Section frames not supplied")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        func decode(_ name: String) throws -> MacOSReviewedViewSession.Detail {
            let object = try XCTUnwrap(raw[name])
            let bytes = try JSONSerialization.data(withJSONObject: object)
            return try JSONDecoder().decode(MacOSReviewedViewSession.Detail.self, from: bytes)
        }
        let layout = try XCTUnwrap(decode("numeric").list)
        XCTAssertTrue(layout.valid)
        XCTAssertEqual(layout.grid?.columns, 4)
        XCTAssertEqual(layout.grid?.inset, "sm")
        XCTAssertEqual(layout.grid?.fit, "contain")
        XCTAssertEqual(layout.grid?.aspectRatio, 1.5)
        XCTAssertEqual(layout.sections.map { $0.rows.map(\.id) }, [["bare1"], ["one"], [], ["bare2"], ["two"]])
        let override = try XCTUnwrap(layout.sections.first { $0.title == "First" })
        XCTAssertEqual(override.subtitle, "Detail")
        XCTAssertEqual(override.grid?.columns, 2)
        XCTAssertEqual(override.grid?.inset, "lg")
        XCTAssertEqual(override.grid?.fit, "fill")
        XCTAssertEqual(override.grid?.aspectRatio, 0.75)
        XCTAssertEqual(layout.sections.last?.grid, layout.grid)
        XCTAssertEqual(layout.matchingSections("").map { $0.rows.map(\.id) }, [["bare1"], ["one"], ["bare2"], ["two"]])

        let defaults = try XCTUnwrap(decode("defaults").list?.grid)
        XCTAssertEqual(defaults.columns, 5)
        XCTAssertEqual(defaults.inset, "md")
        XCTAssertEqual(defaults.fit, "contain")
        XCTAssertEqual(defaults.aspectRatio, 1)

        let ratios = try XCTUnwrap(decode("strings").list)
        XCTAssertTrue(ratios.valid)
        XCTAssertEqual(try XCTUnwrap(ratios.grid).aspectRatio, 16.0 / 9, accuracy: 1e-9)
        let groupRatio = try XCTUnwrap(ratios.sections.first?.grid?.aspectRatio)
        XCTAssertEqual(groupRatio, 1.5, accuracy: 1e-9)
    }
}
