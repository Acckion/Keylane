import Foundation
import XCTest
@testable import KeylaneCore

final class ListAccessoryMatchingTests: XCTestCase {
    func testSubtitleJoinsTitleAndKeywordsInLocalSearch() throws {
        let value = """
            {"sections":[{"rows":[{"id":"a","title":"Title","subtitle":"Résumé","keywords":["alternate"]},
                                    {"id":"b","title":"Other"}]}],"filtering":true,"observesQuery":false,"showsDetail":false,"hasMore":false}
            """
        let snapshot = try JSONDecoder().decode(MacOSReviewedViewSession.ListSnapshot.self, from: Data(value.utf8))
        XCTAssertTrue(snapshot.valid)
        for query in ["Title", "resume", "alternate", "resume alternate"] {
            XCTAssertEqual(snapshot.matchingSections(query).flatMap(\.rows).map(\.id), ["a"])
        }
        XCTAssertEqual(snapshot.matchingSections("other").flatMap(\.rows).map(\.id), ["b"])
    }
}
