import Foundation
import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSNodeCryptoTests: XCTestCase {
    func testEmptyKeyOnlyUsesUnkeyedDigestInTinycastProfile() throws {
        var profiles: [MacOSNodeSemantics] = [.node]
        #if KEYLANE_LOCAL_STORE_TEST
        profiles.append(.tinycast)
        #endif
        for profile in profiles {
            let context = try XCTUnwrap(JSContext())
            func script(_ data: Data) -> String {
                String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
                    .filter { !$0.hasPrefix("import ") && !$0.hasPrefix("export default ") }
                    .joined(separator: "\n").replacingOccurrences(of: "export ", with: "")
            }
            let buffer = script(MacOSNodeBuffer.file(for: profile).body)
            let crypto = script(MacOSNodeCrypto.file(for: profile).body)
            let result = context.evaluateScript("""
                const Buffer = (() => { \(buffer)
                  return Buffer; })();
                // This standalone JSContext lacks the helper's encoder. Keys here are ASCII.
                class TextEncoder { encode(s) { return Uint8Array.from(s, c => c.charCodeAt(0)); } }
                const keylane = {digestHex: () => "ab", hmacHex: () => "cd"};
                globalThis.keylane = keylane;
                \(crypto)
                ["", new Uint8Array(0), "k"].map(k => createHmac("sha256", k).digest("hex")).join();
                """)
            XCTAssertNil(context.exception)
            XCTAssertEqual(result?.toString(), profile == .node ? "cd,cd,cd" : "ab,ab,cd")
        }
    }

    func testNoViewCipherBridgeWithSyntheticBlock() throws {
        guard let helper = ProcessInfo.processInfo.environment["KEYLANE_CRYPTO_HELPER"] else {
            throw XCTSkip("Set KEYLANE_CRYPTO_HELPER to the built run helper")
        }
        let source = """
          globalThis.__keylaneCommandExports = { default() {
            const zero = 'AAAAAAAAAAAAAAAAAAAAAA==';
            const request = {key: zero, data: zero, iv: '', aad: '', mode: 'ecb', decrypt: false, padding: false};
            const run = () => JSON.parse(keylane.aesCipher(JSON.stringify(request))).data;
            request.data = run();
            if (request.data !== 'ZulL1O+KLDuITPpZyjQrLg==') throw Error('wrong ciphertext');
            request.decrypt = true;
            if (run() !== zero) throw Error('wrong plaintext');
          }};
          """
        let input = try JSONSerialization.data(withJSONObject: [
            "source": source, "preferences": [:], "toast": false, "clipboard": false,
            "arguments": ["fixture": "required"]
        ] as [String: Any])
        let output = try MacOSOwnedHelperProcess().run(helper: URL(fileURLWithPath: helper),
            input: input, timeout: .seconds(5), outputLimit: 4096)
        let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: output) as? [String: Any])
        XCTAssertEqual((reply["effects"] as? [Any])?.count, 0)
    }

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
            const words = new Uint16Array([9, 0, 0, 9]);
            globalThis.keylane.secureRandomBase64 = count => count === 4 ? 'AQIDBA==' : null;
            const middle = words.subarray(1, 3);
            if (randomFillSync(middle) !== middle || words[0] !== 9 || words[3] !== 9 ||
                new Uint8Array(words.buffer, 2, 4).join() !== '1,2,3,4') return false;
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
            const custom = [0];
            custom[Symbol.iterator] = function* () { yield 228; yield -72; yield 429; };
            const ordered = [{valueOf() { ordered[1] = 0; return 228; }}, 184, 173];
            if (!timingSafeEqual({type:'Buffer', data:custom}, ordered)) return false;
            let closed = false;
            custom[Symbol.iterator] = function* () {
              try { for (let i = 0; i < 262146; i++) yield i; }
              finally { closed = true; }
            };
            try { timingSafeEqual([], custom); return false; }
            catch (error) { if (!closed || error.code !== 'ERR_OUT_OF_RANGE') return false; }
            delete globalThis.keylane.timingSafeEqualBytes;
            return calls === 3;
          })()
          """)
        XCTAssertNil(context.exception, context.exception?.toString() ?? "")
        XCTAssertEqual(comparisons?.toBool(), true)
        let inputs = context.evaluateScript("""
          (() => {
            let calls = 0;
            globalThis.keylane.pbkdf2Hex = (algorithm, pass, salt, iterations, length) => {
              calls++;
              if (algorithm !== 'sha256' || pass !== '00ff' || salt !== '0102' ||
                  iterations !== 2 || length !== 1) throw Error('invalid input window');
              return 'ab';
            };
            const pass = new Uint8Array([3,0,255,4]).subarray(1,3);
            Object.defineProperty(pass, 'byteOffset', {get() { throw Error('shadow offset'); }});
            const salt = {type:'Buffer', get data() { pass[0] = 7; return [257,2]; }};
            if (pbkdf2Sync(pass, salt, 2, 1, 'sha256')[0] !== 171) return false;
            const oversized = new Array(65537);
            Object.defineProperty(oversized, 0, {get() { throw Error('read before bound'); }});
            try { pbkdf2Sync(oversized, [], 1, 1, 'sha256'); return false; }
            catch (error) { if (!(error instanceof RangeError)) return false; }
            if (calls !== 1) return false;
            const cipher = createCipheriv('aes-128-gcm', new Array(16).fill(0),
              {type:'Buffer', data:new Array(12).fill(0)});
            return cipher.setAAD([1]).update({type:'Buffer', data:[2]}).length === 0;
          })()
          """)
        XCTAssertNil(context.exception, context.exception?.toString() ?? "")
        XCTAssertEqual(inputs?.toBool(), true)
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
