import XCTest
import JavaScriptCore
@testable import KeylaneCore

final class MacOSNodeUtilTests: XCTestCase {
    func testPromisifyInJavaScriptCore() throws {
        let context = try XCTUnwrap(JSContext())
        let js = try XCTUnwrap(String(data: MacOSNodeUtil.file.body, encoding: .utf8))
            .replacingOccurrences(of: "export function ", with: "function ")
            .replacingOccurrences(of: "export const ", with: "const ")
            .components(separatedBy: "\n")
            .filter { !$0.hasPrefix("export default ") }
            .joined(separator: "\n")
        context.evaluateScript(js)
        XCTAssertNil(context.exception)
        context.evaluateScript("""
        globalThis.done = null;
        const owner = { base: 10, callback(n, cb) { cb(null, this.base + n, 'ignored'); } };
        const wrapped = promisify(owner.callback);
        const marker = new Error('failure');
        const rejected = promisify(cb => cb(marker))().catch(e => e === marker);
        const syncError = promisify(() => { throw marker; })().catch(e => e === marker);
        const sample = function() {};
        const customFn = async () => ({ stdout: 'out', stderr: 'err' });
        sample[promisify.custom] = customFn;
        Promise.all([wrapped.call(owner, 4), rejected, syncError, promisify(sample)()]).then(values => {
          globalThis.done = JSON.stringify([values[0], values[1], values[2], values[3],
            promisify(sample) === customFn, promisify.custom === Symbol.for('nodejs.util.promisify.custom'),
            wrapped[promisify.custom] === wrapped]);
        });
        """)
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.objectForKeyedSubscript("done")?.toString(), #"[14,true,true,{"stdout":"out","stderr":"err"},true,true,true]"#)
        XCTAssertEqual(context.evaluateScript("(()=>{try {promisify(3)} catch(e){return e.name + ':' + e.code}})()")?.toString(), "TypeError:ERR_INVALID_ARG_TYPE")
        XCTAssertEqual(context.evaluateScript("(()=>{const f=()=>{};f[promisify.custom]=3;try {promisify(f)} catch(e){return e.name + ':' + e.code}})()")?.toString(), "TypeError:ERR_INVALID_ARG_TYPE")
    }
    func testNonSharedConstructorAliasDoesNotCreateSharedBrand() throws {
        let context = try XCTUnwrap(JSContext())
        let source = try XCTUnwrap(String(data: MacOSNodeUtil.file.body, encoding: .utf8))
            .replacingOccurrences(of: "export function ", with: "function ")
            .replacingOccurrences(of: "export const ", with: "const ")
            .components(separatedBy: "\n")
            .filter { !$0.hasPrefix("export default ") }
            .joined(separator: "\n")
        context.evaluateScript("globalThis.SharedArrayBuffer = ArrayBuffer;\n" + source)
        XCTAssertNil(context.exception)
        let brand = context.evaluateScript("""
            (() => {
              const buffer = new SharedArrayBuffer(8);
              return JSON.stringify([types.isArrayBuffer(buffer), types.isAnyArrayBuffer(buffer), types.isSharedArrayBuffer(buffer)]);
            })()
            """)?.toString()
        XCTAssertNil(context.exception)
        XCTAssertEqual(brand, "[true,true,false]")
    }

    func testDeepEqualityAndLimitsInJavaScriptCore() throws {
        let context = try XCTUnwrap(JSContext())
        let source = try XCTUnwrap(String(data: MacOSNodeUtil.file.body, encoding: .utf8))
            .replacingOccurrences(of: "export function ", with: "function ")
            .replacingOccurrences(of: "export const ", with: "const ")
            .components(separatedBy: "\n")
            .filter { !$0.hasPrefix("export default ") }
            .joined(separator: "\n")
        context.evaluateScript(source)
        XCTAssertNil(context.exception)
        let result = context.evaluateScript("""
          (() => {
            const eq = isDeepStrictEqual;
            const a = { workspace: { configPath: 'file:///project.code-workspace' }, remoteAuthority: 'ssh', label: 'Work' };
            const b = { label: 'Work', remoteAuthority: 'ssh', workspace: { configPath: 'file:///project.code-workspace' } };
            const cycle = {}; cycle.self = cycle;
            const sameShape = {}; sameShape.self = sameShape;
            const otherShape = { self: {} };
            const circular = eq(cycle, sameShape), differentCycle = eq(cycle, otherShape);
            const maps = eq(new Map([[{ x: 1 }, 2], [{x: 3}, 4]]), new Map([[{x: 3}, 4], [{x: 1}, 2]]));
            let exotic = false, bytesBounded = false;
            try { eq(/a/, /a/); } catch(e) { exotic = e instanceof TypeError; }
            try { eq(new Uint8Array(65537), new Uint8Array(65537)); } catch(e) { bytesBounded = e instanceof RangeError; }
            return JSON.stringify([eq(a,b), eq(a,{...b,label:'Other'}),
              eq({folderUri:'file:///a'},{folderUri:'file:///a'}),
              eq({fileUri:'file:///a'},{folderUri:'file:///a'}),
              eq([1,2],[2,1]), eq({x:null},{x:null}), eq({x:{}},{x:'text'}), eq({x:undefined},{x:undefined}), eq({x:undefined},{}), eq(0,-0), eq(NaN,NaN), circular, differentCycle, maps, exotic, bytesBounded]);
          })()
          """)?.toString()
        XCTAssertNil(context.exception)
        XCTAssertEqual(result, "[true,false,true,false,false,true,false,true,false,false,true,true,false,true,true,true]")
    }

}
