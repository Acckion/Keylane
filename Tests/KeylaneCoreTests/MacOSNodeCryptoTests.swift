import Foundation
import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSNodeCryptoTests: XCTestCase {
    func testMissingAndFailedSecureBridgeReject() throws {
        let context = try XCTUnwrap(JSContext())
        let buffer = try XCTUnwrap(String(data: MacOSNodeBuffer.file.body, encoding: .utf8))
            .replacingOccurrences(of: "export class Buffer", with: "class Buffer")
            .components(separatedBy: "\n")
            .filter { !$0.hasPrefix("export default ") }
            .joined(separator: "\n")
        let bufferImport = "import { Buffer } from '@keylane/node-buffer/index.js';"
        let bufferBinding = "const Buffer = (() => {\n\(buffer)\nreturn Buffer;\n})();"
        let code = try XCTUnwrap(String(data: MacOSNodeCrypto.file.body, encoding: .utf8))
            .replacingOccurrences(of: bufferImport, with: bufferBinding)
            .replacingOccurrences(of: "export function ", with: "function ")
            .components(separatedBy: "\n")
            .filter { !$0.hasPrefix("export default ") }
            .joined(separator: "\n")
        context.evaluateScript(code)
        XCTAssertNil(context.exception)
        let value = context.evaluateScript("""
          (()=>{let a=false,b=false;try{randomUUID()}catch(e){a=true};
            globalThis.keylane={randomUUID:()=>null};try{randomUUID()}catch(e){b=true};return JSON.stringify([a,b]);})()
          """)?.toString()
        XCTAssertNil(context.exception)
        XCTAssertEqual(value, "[true,true]")
        let windows = context.evaluateScript("""
          (() => {
            const storage = new Uint8Array([9, 9, 9, 9]);
            const view = new DataView(storage.buffer, 1, 2);
            Object.defineProperty(view, 'byteOffset', { get() { throw Error('shadow'); } });
            globalThis.keylane.secureRandomBase64 = () => 'AQI=';
            if (randomFillSync(view) !== view || storage.join() !== '9,1,2,9') return false;
            if (timingSafeEqual(storage, view) || timingSafeEqual(view, storage)) return false;
            try { timingSafeEqual(view, view); return false; }
            catch (error) { return error.message === 'Secure comparison unavailable'; }
          })()
          """)
        XCTAssertNil(context.exception, context.exception?.toString() ?? "")
        XCTAssertEqual(windows?.toBool(), true)
        let comparisons = context.evaluateScript("""
          (() => {
            let calls = 0;
            globalThis.keylane.timingSafeEqualBytes = (a, b) => {
              calls++;
              if (a.join() !== '228,184,173' || b.join() !== a.join()) throw Error('wrong bytes');
              return 1;
            };
            const bytes = [228, -72, 429];
            if (!timingSafeEqual('中', {type:'Buffer', data:bytes})) return false;
            if (!timingSafeEqual(bytes, new Uint8Array([1,228,184,173,2]).subarray(1,4))) return false;
            if (timingSafeEqual('中', [])) return false;
            for (const input of [new Array(262145), '中'.repeat(87382)]) {
              try { timingSafeEqual([], input); return false; }
              catch (error) { if (error.code !== 'ERR_OUT_OF_RANGE') return false; }
            }
            delete globalThis.keylane.timingSafeEqualBytes;
            return calls === 2;
          })()
          """)
        XCTAssertNil(context.exception, context.exception?.toString() ?? "")
        XCTAssertEqual(comparisons?.toBool(), true)
        let digest = context.evaluateScript("""
          (() => {
            globalThis.keylane.digestHex = (_, bytes) => bytes;
            const h = createHash("sha-256").update([1, 257, -1]).update({type:"Buffer",data:[2]});
            const first = h.digest("hex");
            const next = h.update([3]).digest("hex");
            const invalid = createHash("unsupported");
            try { invalid.digest() } catch (e) { return [first,next,e.code].join("/") }
          })()
          """)?.toString()
        XCTAssertNil(context.exception)
        XCTAssertEqual(digest, "0101ff02/0101ff0203/ENOSYS")
    }
}
