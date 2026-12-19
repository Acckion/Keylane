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

    func testListSearchMatchesOnlyRowsAndPreservesVisibleSections() throws {
        let list = try XCTUnwrap(decode(fixture).list)
        XCTAssertTrue(list.valid)
        XCTAssertEqual(list.matchingSections("  ＣＡＦＥ 文稿").flatMap(\.rows).map(\.id), ["one"])
        XCTAssertEqual(list.matchingSections("dcmnt").compactMap(\.title), ["Other"])
        XCTAssertTrue(list.matchingSections("project 第二项").isEmpty)
        let unfiltered = try XCTUnwrap(decode(fixture.replacingOccurrences(of: "\"filtering\":true", with: "\"filtering\":false")).list)
        XCTAssertEqual(unfiltered.matchingSections("unrelated").flatMap(\.rows).count, 2)
    }

    func testEmptyListSectionsAreNotPresentedInEitherFilteringMode() throws {
        for filters in [true, false] {
            let withEmpty = fixture
                .replacingOccurrences(of: "\"sections\":[\n", with: #""sections":[{"title":"Empty","subtitle":"Not shown","rows":[]},"#)
                .replacingOccurrences(of: "\"filtering\":true", with: "\"filtering\":\(filters)")
            let list = try XCTUnwrap(decode(withEmpty).list)
            XCTAssertTrue(list.valid)
            XCTAssertEqual(list.matchingSections("").compactMap(\.title), ["Local", "Other"])
            XCTAssertEqual(list.matchingSections("dcmnt").compactMap(\.title), filters ? ["Other"] : ["Local", "Other"])
        }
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

    func testMetadataLabelColorAndDateStayWithinLabelContract() throws {
        func row(_ json: String) throws -> View.Metadata {
            try JSONDecoder().decode(View.Metadata.self, from: Data(json.utf8))
        }
        let date = try row(#"{"kind":"label","title":"Date","text":"2020-01-02T03:04:05.000Z","dateMilliseconds":1577934245000}"#)
        XCTAssertTrue(date.valid)
        XCTAssertEqual(date.labelDate?.timeIntervalSince1970, 1_577_934_245)
        let color = try row(##"{"kind":"label","title":"Color","text":"Value","color":"raycast-blue","darkColor":"#704010"}"##)
        XCTAssertTrue(color.valid)
        XCTAssertEqual(color.darkColor, "#704010")
        XCTAssertNil(color.labelDate)
        let iconOnly = try row(#"{"kind":"label","title":"Icon","icon":{"source":"star-16"}}"#)
        XCTAssertTrue(iconOnly.valid)
        for json in [
            #"{"kind":"label","title":"Invalid date","text":"Value","dateMilliseconds":9e16}"#,
            #"{"kind":"label","title":"Only color","color":"red"}"#,
            #"{"kind":"separator","color":"raycast-blue"}"#,
            #"{"kind":"link","title":"Link","target":"https://example.invalid","text":"Value","dateMilliseconds":0}"#
        ] { XCTAssertFalse(try row(json).valid) }
    }

    func testMetadataTagAcceptsAnIconWithoutTextButNotAnEmptyItem() throws {
        func row(_ tag: String) throws -> View.Metadata {
            try JSONDecoder().decode(View.Metadata.self, from: Data(
                "{\"kind\":\"tags\",\"title\":\"Fixture\",\"tags\":[\(tag)]}".utf8
            ))
        }
        let iconOnly = try row(##"{"text":"","icon":{"source":"star-16"},"actionID":"icon-tag","color":"#112233","darkColor":"#aabbcc"}"##)
        XCTAssertTrue(iconOnly.valid)
        XCTAssertEqual(iconOnly.tags?.first?.actionID, "icon-tag")
        XCTAssertEqual(iconOnly.tags?.first?.color, "#112233")
        XCTAssertEqual(iconOnly.tags?.first?.darkColor, "#aabbcc")
        XCTAssertFalse(try row(#"{"text":"","actionID":"empty-tag"}"#).valid)
        XCTAssertFalse(try row(#"{"text":"","icon":{"source":""}}"#).valid)
    }

    func testExternalLinksRejectFileAndOtherSchemes() {
        XCTAssertNotNil(View.ArtworkAccess.webLink("https://example.com/doc#link"))
        for input in ["file:///private/Users", "javascript:alert(1)", "keylane://launcher", "https:relative",
                      "https://name:token@example.com/", "https://example.com\\@invalid.org", "https://\nexample.com"] {
            XCTAssertNil(View.ArtworkAccess.webLink(input), input)
        }
    }
}
