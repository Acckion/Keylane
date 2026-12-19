import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSNodePunycodeTests: XCTestCase {
    func testLicensePreservedAndUnsafeNoticeRejected() throws {
        let file = try MacOSNodePunycode.file(retainingLicense: Data("Synthetic license".utf8))
        XCTAssertEqual(file.path, "node_modules/@keylane/node-punycode/index.js")
        let js = try XCTUnwrap(String(data: file.body, encoding: .utf8))
        XCTAssertTrue(js.hasPrefix("/*!\nSynthetic license\n*/\n"))
        XCTAssertTrue(js.contains("@keylane/node-url/node_modules/punycode/punycode.es6.js"))
        XCTAssertThrowsError(try MacOSNodePunycode.file(retainingLicense: Data("*/ injected".utf8)))
        XCTAssertThrowsError(try MacOSNodePunycode.file(retainingLicense: Data()))
        XCTAssertThrowsError(try MacOSNodePunycode.file(retainingLicense: Data([0xff])))
    }
}
