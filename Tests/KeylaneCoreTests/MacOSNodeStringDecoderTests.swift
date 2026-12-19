import Foundation
import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSNodeStringDecoderTests: XCTestCase {
    func testPerChunkValues() throws {
        let c = try XCTUnwrap(JSContext())
        let url = try XCTUnwrap(MacOSNodeWebURL.files.first { $0.path.hasSuffix("/utf8.cjs") })
        let decoder = try XCTUnwrap(String(data: url.body, encoding: .utf8))
            .replacingOccurrences(of: "module.exports = URLUTF8Decoder;", with: "const UTF8Decoder = URLUTF8Decoder;")
        let source = try XCTUnwrap(String(data: MacOSNodeStringDecoder.file.body, encoding: .utf8))
            .replacingOccurrences(of: "import UTF8Decoder from '@keylane/node-url/utf8.cjs';", with: "")
            .replacingOccurrences(of: "export class ", with: "class ")
            .replacingOccurrences(of: "export default Object.freeze({ StringDecoder });", with: "")
        c.evaluateScript(decoder + "\n" + source)
        XCTAssertNil(c.exception)
        let actual = c.evaluateScript("""
          (()=>{let d=new StringDecoder();return JSON.stringify([d.write([0xe4,0xb8]),d.write([0xad]),d.end(),
           new StringDecoder('hex').write([0,255,16]),new StringDecoder('base64').write([255,254]),
           new StringDecoder('base64url').end([255,254]),new StringDecoder('ascii').write([255]),
           new StringDecoder('ucs2').write([65,0,66]),new StringDecoder('unknown').write([65])]);})()
          """)?.toString()
        XCTAssertNil(c.exception)
        XCTAssertEqual(actual, #"["�","�","","00ff10","//4=","__4","ÿ","A","A"]"#)
    }
}
