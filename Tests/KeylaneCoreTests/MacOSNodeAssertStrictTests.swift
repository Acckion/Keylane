import JavaScriptCore
import XCTest

@testable import KeylaneCore

final class MacOSNodeAssertStrictTests: XCTestCase {
    func testThrowsOverloadAndCustomMessage() throws {
        let context = try XCTUnwrap(JSContext())
        let source = try XCTUnwrap(String(data: MacOSNodeAssert.file.body, encoding: .utf8))
            .replacingOccurrences(of: "import { isDeepStrictEqual } from '@keylane/node-util/index.js';", with: "")
            .replacingOccurrences(of: "export function ", with: "function ")
            .replacingOccurrences(of: "export class ", with: "class ")
            .replacingOccurrences(of: "export default ok;", with: "")
        context.evaluateScript(source)
        XCTAssertNil(context.exception)
        let value = context.evaluateScript("""
            (() => {
                const thrown = new TypeError('same'), custom = new Error('custom');
                const block = () => { throw thrown };
                const get = f => { try { f(); } catch(e) { return e; } };
                const ambiguous = get(() => strict.throws(block, 'same'));
                let calls = 0;
                const invalid = get(() => strict.throws(() => { calls++; block(); }, 'else', undefined));
                const missing = get(() => throws(() => {}, TypeError, 'details'));
                const mismatch = get(() => throws(block, RangeError, custom));
                return JSON.stringify([ambiguous?.code, invalid?.code, calls, missing?.message,
                    mismatch?.message, mismatch?.actual === thrown, mismatch !== custom, get(() => fail(custom)) === custom]);
            })()
            """)?.toString()
        XCTAssertNil(context.exception)
        XCTAssertEqual(value, #"["ERR_AMBIGUOUS_ARGUMENT","ERR_INVALID_ARG_TYPE",1,"Missing expected exception (TypeError): details","Error: custom",true,true,true]"#)
    }

    func testStrictNamespaceAndMismatches() throws {
        let context = try XCTUnwrap(JSContext())
        let util = try XCTUnwrap(String(data: MacOSNodeUtil.file.body, encoding: .utf8)).replacingOccurrences(
            of: "export function ", with: "function "
        ).replacingOccurrences(of: "export const ", with: "const ").components(separatedBy: "\n").filter {
            !$0.hasPrefix("export default ")
        }.joined(separator: "\n")
        let source = try XCTUnwrap(String(data: MacOSNodeAssert.file.body, encoding: .utf8)).replacingOccurrences(
            of: "import { isDeepStrictEqual } from '@keylane/node-util/index.js';", with: ""
        ).replacingOccurrences(of: "export function ", with: "function ").replacingOccurrences(
            of: "export class ", with: "class "
        ).replacingOccurrences(of: "export default ok;", with: "")
        context.evaluateScript(util + "\n" + source)
        XCTAssertNil(context.exception)
        let value = context.evaluateScript(
            """
            (()=>{const result=[];result.push(ok.strict===strict,strict.strict===strict,strict.equal===strict.strictEqual,strict.notEqual===strict.notStrictEqual,strict.deepEqual===strict.deepStrictEqual,strict.notDeepEqual===strict.notDeepStrictEqual,typeof ok.notEqual);
            equal('1',1);for(const f of [()=>strict.equal('1',1),()=>strict.notEqual(1,1),()=>strict.notDeepEqual({x:1},{x:1}),()=>throws(()=>{throw Error('x')},TypeError),()=>throws(()=>{throw Error('x')},/z/)]){try{f();result.push('missing')}catch(e){result.push([e.name,e.code,e.operator])}}return JSON.stringify(result)})()
            """)?.toString()
        XCTAssertNil(context.exception)
        XCTAssertEqual(
            value,
            #"[true,true,true,true,true,true,"undefined",["AssertionError","ERR_ASSERTION","strictEqual"],["AssertionError","ERR_ASSERTION","notStrictEqual"],["AssertionError","ERR_ASSERTION","notDeepStrictEqual"],["AssertionError","ERR_ASSERTION","throws"],["AssertionError","ERR_ASSERTION","throws"]]"#
        )
    }
}
