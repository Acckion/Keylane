import Foundation
import JavaScriptCore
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

    func testPathPreservesEmptyQueryButIgnoresFragmentQuestionMark() throws {
        let context = try XCTUnwrap(JSContext())
        let source = String(decoding: MacOSNodeLegacyURL.file.body, as: UTF8.self)
            .components(separatedBy: "\n").filter { !$0.hasPrefix("import ") }.joined(separator: "\n")
            .replacingOccurrences(of: "export function ", with: "function ")
        // Model WHATWG URL.search, which is empty for both absent and empty queries.
        context.evaluateScript("""
            const core = { URL: class {
                constructor(href) { this.href = href; this.pathname = '/b'; this.search = ''; }
            }};
            \(source)
            """)
        XCTAssertNil(context.exception)
        for (suffix, path) in [("?", "/b?"), ("?#f", "/b?"), ("#?", "/b"), ("", "/b")] {
            let result = context.evaluateScript("parse('https://example.test/b\(suffix)').path")
            XCTAssertEqual(result?.toString(), path, suffix)
        }
    }
}
