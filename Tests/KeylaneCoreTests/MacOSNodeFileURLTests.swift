import XCTest
import JavaScriptCore
@testable import KeylaneCore

final class MacOSNodeFileURLTests: XCTestCase {
    func testStringConversionInJavaScriptCore() throws {
        let context = try XCTUnwrap(JSContext())
        let source = try XCTUnwrap(String(data: MacOSNodeFileURL.file.body, encoding: .utf8))
            .replacingOccurrences(of: "export function fileURLToPath", with: "function fileURLToPath")
        context.evaluateScript(source)
        XCTAssertNil(context.exception)
        let cases: [(String, String)] = [
            ("file:///tmp/My%20File", "/tmp/My File"),
            ("file:///tmp/%ED%95%9C%EA%B8%80", "/tmp/한글"),
            ("file://localhost/tmp/a?ignored#fragment", "/tmp/a"),
            ("file:///tmp/a%5Cb", "/tmp/a\\b"),
            ("file:tmp/a", "/tmp/a"),
            ("file:///tmp/%2e%2e/a", "/a"),
            ("file://%6cocalhost/tmp/a", "/tmp/a"),
            ("file:///tmp//a", "/tmp//a"),
            ("file:///C:/..", "/C:/"), ("file:///a:folder/..", "/a:folder/")
        ]
        for (input, expected) in cases {
            let encoded = try String(data: JSONEncoder().encode(input), encoding: .utf8)!
            XCTAssertEqual(context.evaluateScript("fileURLToPath(\(encoded))")?.toString(), expected, input)
            XCTAssertNil(context.exception)
        }
        for (input, code) in [("file:///tmp/a%2Fb", "ERR_INVALID_FILE_URL_PATH"),
                              ("file://example.com/tmp/a", "ERR_INVALID_FILE_URL_HOST"),
                              ("https://example.com/a", "ERR_INVALID_URL_SCHEME"),
                              ("file://user@localhost/tmp/a", "ERR_INVALID_URL"),
                              ("not a URL", "ERR_INVALID_URL"),
                              ("file:///tmp/%zz", "URIError")] {
            let encoded = try String(data: JSONEncoder().encode(input), encoding: .utf8)!
            let script = "(()=>{try {fileURLToPath(\(encoded)); return 'unexpected success'} catch(e) {return e.code || e.name}})()"
            XCTAssertEqual(context.evaluateScript(script)?.toString(), code, input)
        }
        XCTAssertEqual(context.evaluateScript("(()=>{try {fileURLToPath({});return 'bad'} catch(e){return e.code}})()")?.toString(), "ERR_INVALID_ARG_TYPE")
    }
}
