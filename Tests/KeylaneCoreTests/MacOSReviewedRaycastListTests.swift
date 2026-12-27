import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSReviewedRaycastListTests: XCTestCase {
    typealias View = MacOSReviewedViewSession

    private func decode(_ input: String) throws -> View.Detail {
        try JSONDecoder().decode(View.Detail.self, from: Data(input.utf8))
    }

    private let fixture = """
    {"pageID":1,"markdown":"","actions":[],"list":{
      "sections":[
        {"title":"Local","rows":[{"id":"one","title":"Café 文稿","keywords":["project"]}]},
        {"title":"Other","rows":[{"id":"two","title":"中文 第二项","keywords":["documentation"]}]}
      ],
      "selectedID":"one","filtering":true,"observesQuery":true,"hasMore":true,"pageSize":2,
      "dropdown":{"sections":[{"title":"Types","options":[{"value":"all","title":"All"}]}],"value":"all"},
      "showsDetail":true,
      "detail":{"markdown":"First row","metadata":[{"kind":"tags","title":"Tags","tags":[{"text":"Active","actionID":"row-tag-0-0"}]}]}
    }}
    """

    func testGridAcceptsPublicStringRatiosAndLegacyNumbersForGridAndSection() throws {
        func grid(_ value: String, _ sectionValue: String = #""3/4""#) throws -> View.ListSnapshot {
            let input = """
                {"pageID":1,"markdown":"","actions":[],"list":{
                  "grid":{"columns":3,"inset":"md","fit":"contain","aspectRatio":\(value)},
                  "sections":[{"title":"Tiles","grid":{"columns":2,"inset":"lg","fit":"fill","aspectRatio":\(sectionValue)},
                               "rows":[{"id":"tile","title":"Tile"}]}],
                  "filtering":true,"observesQuery":false,"showsDetail":false,"hasMore":false
                }}
                """
            let detail = try decode(input)
            return try XCTUnwrap(detail.list)
        }

        let ratios: [(String, Double)] = [
            (#""1""#, 1), (#""3/2""#, 3.0 / 2), (#""2/3""#, 2.0 / 3),
            (#""4/3""#, 4.0 / 3), (#""3/4""#, 3.0 / 4),
            (#""16/9""#, 16.0 / 9), (#""9/16""#, 9.0 / 16), ("1.5", 1.5)
        ]
        for (literal, expected) in ratios {
            let list = try grid(literal)
            XCTAssertTrue(list.valid)
            XCTAssertEqual(list.grid?.aspectRatio, expected)
            XCTAssertEqual(list.sections.first?.grid?.aspectRatio, 0.75)
            XCTAssertEqual(list.sections.first?.grid?.fit, "fill")
            XCTAssertEqual(list.sections.first?.grid?.columns, 2)
        }
        for invalid in [#""1/0""#, #""xyz""#, #""1.25""#, "null", "true"] {
            XCTAssertThrowsError(try grid(invalid))
            XCTAssertThrowsError(try grid("1", invalid))
        }
        XCTAssertFalse(try grid("5").valid)
        XCTAssertFalse(try grid("1", "-1").valid)
    }

    func testListSearchMatchesOnlyRowsAndPreservesVisibleSections() throws {
        let list = try XCTUnwrap(decode(fixture).list)
        XCTAssertTrue(list.valid)
        XCTAssertEqual(list.matchingSections("  ＣＡＦＥ 文稿").flatMap(\.rows).map(\.id), ["one"])
        XCTAssertEqual(list.matchingSections("dcmnt").compactMap(\.title), ["Other"])
        XCTAssertTrue(list.matchingSections("project 第二项").isEmpty)
        let unfiltered = try XCTUnwrap(decode(fixture.replacingOccurrences(of: "\"filtering\":true", with: "\"filtering\":false")).list)
        XCTAssertEqual(unfiltered.matchingSections("unrelated").flatMap(\.rows).count, 2)
    }

    func testInteractiveEventsAreBoundToCurrentVisibleFrame() throws {
        let snapshot = try decode(fixture)
        XCTAssertTrue(View.Event.listSelect("two").allowed(in: snapshot))
        XCTAssertTrue(View.Event.listSelect(nil).allowed(in: snapshot))
        XCTAssertFalse(View.Event.listSelect("missing").allowed(in: snapshot))
        XCTAssertTrue(View.Event.listDropdown("all").allowed(in: snapshot))
        XCTAssertFalse(View.Event.listDropdown("missing").allowed(in: snapshot))
        XCTAssertTrue(View.Event.listQuery("中文").allowed(in: snapshot))
        XCTAssertFalse(View.Event.listQuery(String(repeating: "中", count: 86)).allowed(in: snapshot))
        XCTAssertTrue(View.Event.listMore.allowed(in: snapshot))
        XCTAssertTrue(View.Event.tag("row-tag-0-0").allowed(in: snapshot))
        XCTAssertFalse(View.Event.tag("hidden-row-tag").allowed(in: snapshot))
        let modal = try decode(fixture.replacingOccurrences(of: "\"pageID\":1",
            with: #""pageID":1,"confirmation":{"title":"Modal","acceptTitle":"OK"}"#))
        XCTAssertTrue(View.Event.confirm.allowed(in: modal))
        XCTAssertFalse(View.Event.listQuery("text").allowed(in: modal))
        XCTAssertFalse(View.Event.tag("row-tag-0-0").allowed(in: modal))
        let loading = try decode(fixture.replacingOccurrences(of: "\"pageID\":1", with: "\"pageID\":1,\"isLoading\":true"))
        XCTAssertFalse(View.Event.listMore.allowed(in: loading))
    }

    func testRejectsDuplicateIDsAndUnavailableSelection() throws {
        for bad in [
            fixture.replacingOccurrences(of: #""id":"two""#, with: #""id":"one""#),
            fixture.replacingOccurrences(of: #""selectedID":"one""#, with: #""selectedID":"missing""#),
            fixture.replacingOccurrences(of: #""showsDetail":true"#, with: #""showsDetail":false"#),
            fixture.replacingOccurrences(of: #""pageSize":2"#, with: #""pageSize":31"#),
            fixture.replacingOccurrences(of: #""value":"all"}"#, with: #""value":"missing"}"#)
        ] { XCTAssertEqual(try decode(bad).list?.valid, false) }
    }

    func testExternalLinksRejectFileAndOtherSchemes() {
        XCTAssertNotNil(View.ArtworkAccess.webLink("https://example.com/doc#link"))
        for input in ["file:///private/Users", "javascript:alert(1)", "keylane://launcher", "https:relative",
                      "https://name:token@example.com/", "https://example.com\\@invalid.org", "https://\nexample.com"] {
            XCTAssertNil(View.ArtworkAccess.webLink(input), input)
        }
    }
}
