import Foundation
import XCTest
@testable import KeylaneCore

final class MetadataContractFixtureTests: XCTestCase {
    func testTwoRealMetadataEntriesAndSafeURLs() throws {
        guard let path = ProcessInfo.processInfo.environment["METADATA_FRAMES"] else {
            throw XCTSkip("Supply synthetic product frames")
        }
        typealias View = MacOSReviewedViewSession
        let source = try Data(contentsOf: URL(fileURLWithPath: path))
        let snapshots = try XCTUnwrap(JSONSerialization.jsonObject(with: source) as? [String: Any])
        for entry in ["detail", "list"] {
            let wire = try JSONSerialization.data(withJSONObject: XCTUnwrap(snapshots[entry]))
            let frame = try JSONDecoder().decode(View.Detail.self, from: wire)
            let rows = try XCTUnwrap(entry == "detail" ? frame.metadata : frame.list?.detail?.metadata)
            XCTAssertEqual(rows.map(\.kind), [.link, .link, .tags], entry)
            XCTAssertTrue(View.Document.validMetadata(rows), entry)
            let good = try XCTUnwrap(rows.first)
            XCTAssertEqual(good.title, "Docs")
            XCTAssertEqual(good.text, "Read")
            XCTAssertEqual(good.target, "https://example.test/a")
            XCTAssertEqual(View.ArtworkAccess.webLink(try XCTUnwrap(good.target))?.host, "example.test")
            XCTAssertNil(View.ArtworkAccess.webLink(try XCTUnwrap(rows[1].target)))
            let tags = try XCTUnwrap(rows.last?.tags)
            XCTAssertEqual(tags.map(\.text), ["Ready", ""])
            let iconOnly = try XCTUnwrap(tags.last)
            XCTAssertEqual(iconOnly.icon?.source, "star-16")
            if ProcessInfo.processInfo.environment["METADATA_EXPECT_DYNAMIC_COLOR"] == "1" {
                XCTAssertEqual(tags.first?.color, "#112233")
                XCTAssertEqual(tags.first?.darkColor, "#aabbcc")
            }
            XCTAssertTrue(View.Event.tag(try XCTUnwrap(iconOnly.actionID)).allowed(in: frame))
        }
    }
}
