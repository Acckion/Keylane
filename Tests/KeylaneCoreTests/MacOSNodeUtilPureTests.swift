import Foundation
import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSNodeUtilPureTests: XCTestCase {
    private func utilityContext() throws -> JSContext {
        let c = try XCTUnwrap(JSContext())
        let source = try XCTUnwrap(String(data: MacOSNodeUtil.file.body, encoding: .utf8))
            .replacingOccurrences(of: "export function ", with: "function ")
            .replacingOccurrences(of: "export const ", with: "const ")
            .components(separatedBy: "\n")
            .filter { !$0.hasPrefix("export default ") }
            .joined(separator: "\n")
        c.evaluateScript(source)
        XCTAssertNil(c.exception)
        return c
    }

    func testGuestDebugOutputAndModuleTag() throws {
        let c = try utilityContext()
        let result = c.evaluateScript("""
          (() => {
            const output = [];
            globalThis.process = {pid: 7, env:{NODE_DEBUG:"fs*"}, stderr:{write:s=>output.push(s)}};
            const log = debuglog("Fs");
            delete process.env.NODE_DEBUG;
            log("item=%s", "test");
            debuglog("fs")("hidden");
            return output.length === 1 && output[0] === "FS 7: item=test" + String.fromCharCode(10) &&
              types.isModuleNamespaceObject({[Symbol.toStringTag]:"Module"}) &&
              !types.isModuleNamespaceObject({});
          })()
          """)
        XCTAssertNil(c.exception)
        XCTAssertEqual(result?.toBool(), true)
    }

    func testCallbacksInheritanceAndAbort() throws {
        let c = try utilityContext()
        c.evaluateScript("""
        globalThis.answer=null; (async()=>{
          let calls=[]; const one=new Promise(resolve=>callbackify(async n=>n+1)(4,(e,v)=>{calls.push([e,v]);resolve()}));
          const two=new Promise(resolve=>callbackify(()=>Promise.reject(null))(e=>{calls.push(e===null);resolve()}));
          function Parent(){}; Parent.prototype.value=7;function Child(){};inherits(Child,Parent); inherits(null,Parent);
          const child=new Child(), callbacks=[];const signal={aborted:false,addEventListener:(n,f,o)=>callbacks.push([n,f,o.once])};
          let finished=false;const pending=aborted(signal).then(()=>finished=true);callbacks[0][1]();await Promise.all([one,two,pending,aborted({aborted:true})]);
          globalThis.answer=JSON.stringify([calls,child.value,Child.super_===Parent,callbacks[0][0],callbacks[0][2],finished]);
        })();
        """)
        XCTAssertNil(c.exception)
        XCTAssertEqual(c.objectForKeyedSubscript("answer")?.toString(), #"[[[null,5],true],7,true,"abort",true,true]"#)
        let thenable = c.evaluateScript("""
        (()=>{const seen=[];function done(...args){seen.push(args);return 'returned'};
          const object={then(resolve,reject){seen.push(reject===done);seen.push(resolve(9))}};
          const result=callbackify(()=>object)(done);return JSON.stringify([result===undefined,seen]);})()
        """)?.toString()
        XCTAssertNil(c.exception)
        XCTAssertEqual(thenable, #"[true,[true,[null,9],"returned"]]"#)
    }

    func testFunctionKindsWithNestedParametersAndComputedNames() throws {
        let c = try utilityContext()
        let result = c.evaluateScript(#"""
            (() => {
              const arrow = async /* gap */ (x = (() => (1))()) => x;
              const methods = { async ["方法"]() {}, *["iter"]() {}, async *both() {}, async() {} };
              const generator = function /* gap */ *values() {};
              const spoof = function () {};
              Object.setPrototypeOf(spoof, Object.getPrototypeOf(arrow));
              const values = [arrow, methods["方法"], methods.iter, generator, methods.both,
                methods.async, spoof, arrow.bind(null), new Proxy(generator, {})];
              return values.map(value => Number(types.isAsyncFunction(value)) +
                2 * Number(types.isGeneratorFunction(value))).join(",");
            })()
            """#)
        XCTAssertNil(c.exception)
        XCTAssertEqual(result?.toString(), "1,1,2,2,3,0,0,0,0")
    }

    func testFunctionKindsWithIntermediatePrototypes() throws {
        let c = try utilityContext()
        let result = c.evaluateScript(#"""
            (() => {
              let effects = 0;
              const a = async () => { effects++; };
              const g = function* () { effects++; };
              const both = async function* () { effects++; };
              for (const fn of [a, g, both]) {
                const parent = Object.create(Object.getPrototypeOf(fn));
                Object.defineProperty(parent, Symbol.toStringTag, {get() { effects++; }});
                Object.setPrototypeOf(fn, parent);
              }
              const cyclic = async () => {};
              const loop = new Proxy({}, {getPrototypeOf() { return loop; }});
              Object.setPrototypeOf(cyclic, loop);
              const kinds = [a, g, both, cyclic, a.bind(null), new Proxy(g, {})].map(fn =>
                Number(types.isAsyncFunction(fn)) + 2 * Number(types.isGeneratorFunction(fn)));
              return kinds.concat(effects).join(",");
            })()
            """#)
        XCTAssertNil(c.exception)
        XCTAssertEqual(result?.toString(), "1,2,3,0,0,0,0")
    }

    func testPromiseLikeAndGeneratorDoNotConsumeValues() throws {
        let c = try utilityContext()
        let result = c.evaluateScript(#"""
            (() => {
              let calls = 0, reads = 0;
              const thenable = { get then() { reads++; return () => calls++; } };
              const generator = (function* () { yield 9; })();
              const fake = { [Symbol.toStringTag]: 'Generator' };
              return JSON.stringify([types.isPromise(Promise.resolve(4)), types.isPromise(thenable),
                types.isPromise(null), reads, calls, types.isGeneratorObject(generator),
                generator.next().value, types.isGeneratorObject(fake)]);
            })()
            """#)?.toString()
        XCTAssertNil(c.exception)
        XCTAssertEqual(result, "[true,true,false,1,0,true,9,false]")
    }

    func testPlainDatesUseTimestampsAndOwnDataProperties() throws {
        let c = try utilityContext()
        let result = c.evaluateScript(#"""
            (() => {
              const left = new Date(10), right = new Date(10);
              left.metadata = { n: 11 };
              right.metadata = { n: 11 };
              const same = isDeepStrictEqual(left, right);
              const otherDate = isDeepStrictEqual(left, new Date(11));
              const invalid = isDeepStrictEqual(new Date(NaN), new Date(NaN));
              right.metadata.n = 12;
              return JSON.stringify([same, otherDate, invalid, isDeepStrictEqual(left, right)]);
            })()
            """#)?.toString()
        XCTAssertNil(c.exception)
        XCTAssertEqual(result, "[true,false,true,false]")
    }

    func testStripsKnownTerminalControlsAndRetainsUnterminatedOSC() throws {
        let c = try utilityContext()
        let result = c.evaluateScript(#"""
            (() => {
              const esc = String.fromCharCode(27);
              const unfinished = (esc + ']').repeat(200000);
              return JSON.stringify([
                stripVTControlCharacters(esc + '[31m中文' + esc + '[0m'),
                stripVTControlCharacters('a' + esc + ']8;;example.test' + esc + '\\b'),
                stripVTControlCharacters(42),
                stripVTControlCharacters(esc + ']title'),
                stripVTControlCharacters(unfinished) === unfinished
              ]);
            })()
            """#)?.toString()
        XCTAssertNil(c.exception)
        XCTAssertEqual(result, #"["中文","ab","42","itle",true]"#)
    }
}
