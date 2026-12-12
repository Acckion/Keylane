import Foundation
import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSNodeAssertTests: XCTestCase {
    func testAssertionsInJavaScriptCore() throws {
        let c = try XCTUnwrap(JSContext())
        let util = try XCTUnwrap(String(data: MacOSNodeUtil.file.body, encoding: .utf8))
            .replacingOccurrences(of: "export function ", with: "function ")
            .replacingOccurrences(of: "export const ", with: "const ")
            .components(separatedBy: "\n")
            .filter { !$0.hasPrefix("export default ") }
            .joined(separator: "\n")
        let source = try XCTUnwrap(String(data: MacOSNodeAssert.file.body, encoding: .utf8))
            .replacingOccurrences(of: "import { isDeepStrictEqual } from '@keylane/node-util/index.js';", with: "")
            .replacingOccurrences(of: "export class ", with: "class ")
            .replacingOccurrences(of: "export function ", with: "function ")
            .replacingOccurrences(of: "export default ok;", with: "")
        c.evaluateScript(util + "\n" + source)
        XCTAssertNil(c.exception)
        let actual = c.evaluateScript("""
        (() => { let out=[];const error=(f)=>{try{f();return 'none'}catch(e){return [e.name,e.code,e.operator,e.generatedMessage,e.actual,e.expected]}};
          for (const fn of [ok, strict, fail]) {
            try { fn(); return 'missing assertion'; }
            catch (e) {
              const expected = fn === fail ? 'Failed' : 'No value argument passed to `assert.ok()`';
              if (e.message !== expected || !e.generatedMessage || e.code !== 'ERR_ASSERTION') return 'incorrect diagnostic';
            }
          }
          if (!error(() => ok(false, null))[3]) return 'null should generate a message';
          equal(NaN, NaN);
          for (const compare of [equal, strictEqual, notStrictEqual, deepStrictEqual, notDeepStrictEqual]) {
            for (const args of [[], [1]]) {
              const result = error(() => compare(...args));
              if (result[0] !== "TypeError" || result[1] !== "ERR_MISSING_ARGS") return "missing argument accepted";
            }
          }
          strictEqual(undefined, undefined);
          ok(1);equal('1',1);strictEqual(NaN,NaN);notStrictEqual(0,-0);
          deepStrictEqual({a:1,b:[2]}, {b:[2],a:1});throws(()=>{throw new TypeError('x')},TypeError);throws(()=>{throw Error('match')},/match/);
          out.push(error(()=>ok(false)),error(()=>equal(1,2)),error(()=>strictEqual(0,-0)),error(()=>notStrictEqual(1,1)),error(()=>deepStrictEqual({a:1},{a:2})),error(()=>fail('fail')),error(()=>throws(()=>{})));
          out.push(typeof ok.rejects,ok.ok===ok);return JSON.stringify(out); })()
        """)?.toString()
        XCTAssertNil(c.exception)
        XCTAssertEqual(actual, #"[["AssertionError","ERR_ASSERTION","==",true,false,true],["AssertionError","ERR_ASSERTION","==",true,1,2],["AssertionError","ERR_ASSERTION","strictEqual",true,0,0],["AssertionError","ERR_ASSERTION","notStrictEqual",true,1,1],["AssertionError","ERR_ASSERTION","deepStrictEqual",true,{"a":1},{"a":2}],["AssertionError","ERR_ASSERTION","fail",false,null,null],["AssertionError","ERR_ASSERTION","throws",false,null,null],"undefined",true]"#)
    }
}
