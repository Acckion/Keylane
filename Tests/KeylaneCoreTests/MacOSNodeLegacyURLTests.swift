import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSNodeLegacyURLTests: XCTestCase {
    func testProjectionUsesExistingPrivateURLCore() throws {
        let file = MacOSNodeLegacyURL.file
        XCTAssertEqual(file.path, "node_modules/@keylane/node-url/legacy.js")
        let source = try XCTUnwrap(String(data: file.body, encoding: .utf8))
        XCTAssertTrue(source.contains("import core from './core.cjs'"))
        for name in ["parse", "format", "resolve"] {
            XCTAssertTrue(source.contains("export function " + name + "("))
        }
    }
}
