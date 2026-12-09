import XCTest
@testable import KeylaneCore

final class MacOSReviewedStoreToolConfirmationTests: XCTestCase {
    func testSafeAdvisoryProjectsOnlyBoundedText() throws {
        XCTAssertNil(try MacOSReviewedStoreTool.confirmationText("null"))
        XCTAssertNil(try MacOSReviewedStoreTool.confirmationText(#"{"info":[{"name":"optional"}]}"#))
        XCTAssertEqual(try MacOSReviewedStoreTool.confirmationText(
            #"{"style":"destructive","message":"测试","info":[{"name":"Fixture","value":"value"}]}"#), "测试\nFixture · value")
    }

    func testRejectsUnknownFieldsControlsAndOversizedText() {
        for json in [#"{"image":"https://fixture.invalid"}"#, #"{"message":"test\u202EUI"}"#,
                     #"{"info":[{"name":"Fixture","value":1}]}"#, #"{"style":"unknown"}"#,
                     "{\"message\":\"" + String(repeating: "x", count: 513) + "\"}", "true"] {
            XCTAssertThrowsError(try MacOSReviewedStoreTool.confirmationText(json))
        }
    }
}
