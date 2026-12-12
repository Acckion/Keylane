import Foundation
import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSNodeBufferTests: XCTestCase {
    func testFactoryDiscoveryUnsignedAliasesAndOverlappingWindows() throws {
        let context = try XCTUnwrap(JSContext())
        let source = String(decoding: MacOSNodeBuffer.file.body, as: UTF8.self)
            .replacingOccurrences(of: "export class Buffer", with: "class Buffer")
            .components(separatedBy: "\n").filter { !$0.hasPrefix("export default ") }.joined(separator: "\n")
        context.evaluateScript(source)
        XCTAssertNil(context.exception)
        let result = context.evaluateScript("""
        (() => {
          const copy = Object.assign({}, Buffer);
          const value = copy.alloc(6);
          for (const suffix of ['8','16BE','16LE','32BE','32LE','BE','LE']) {
            for (const op of ['read','write']) {
              const alias = value[op+'Uint'+suffix];
              if (typeof alias !== 'function' || alias !== value[op+'UInt'+suffix]) return false;
            }
          }
          const b = copy.from([1,2,3,4,5]);
          b.fill(b.subarray(0,2),1);
          if (b.join() !== '1,1,2,1,2' || b.copy(value,7) !== 0) return false;
          value.fill('4142','hex');
          if (value.join() !== '65,66,65,66,65,66') return false;
          value.writeUint32BE(0xff001122,1);
          return value.readUint32BE(1) === 0xff001122 && value[0] === 65 && value[5] === 66;
        })()
        """)
        XCTAssertNil(context.exception, context.exception?.toString() ?? "")
        XCTAssertEqual(result?.toBool(), true)
    }
}
