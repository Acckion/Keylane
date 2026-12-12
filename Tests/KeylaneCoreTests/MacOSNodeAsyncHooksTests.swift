import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSNodeAsyncHooksTests: XCTestCase {
    func testFallbackPreservesCallbackResultWithoutStoringContext() throws {
        let context = try XCTUnwrap(JSContext())
        let source = try XCTUnwrap(String(data: MacOSNodeAsyncHooks.file.body, encoding: .utf8))
            .replacingOccurrences(of: "export class ", with: "class ")
            .replacingOccurrences(of: "export default", with: "globalThis.asyncHooks =")
        context.evaluateScript(source)
        XCTAssertNil(context.exception)
        let result = context.evaluateScript("""
            (() => {
              'use strict';
              const { AsyncLocalStorage, AsyncResource } = asyncHooks;
              const local = new AsyncLocalStorage(), second = new AsyncLocalStorage();
              const resource = new AsyncResource('fixture'), receiver = Object.freeze({ tag: 'receiver' });
              function pick() { return this.tag; }
              const sentinel = Object.freeze({});
              let calls = 0, sameError = false;
              const result = local.run(sentinel, function (...args) {
                if (this !== undefined || args.length !== 0 || local.getStore() !== undefined ||
                    second.getStore() !== undefined) throw new Error('unexpected context');
                calls++;
                return sentinel;
              }, 'unused');
              try { local.run(sentinel, () => { throw sentinel; }); } catch (error) { sameError = error === sentinel; }
              return [calls, result === sentinel, sameError, local.getStore() === undefined,
                      resource.runInAsyncScope(pick, receiver),
                      resource.bind(pick, receiver)(), resource.asyncId(), resource.triggerAsyncId()].join('|');
            })()
            """)
        XCTAssertNil(context.exception)
        XCTAssertEqual(result?.toString(), "1|true|true|true|receiver|receiver|0|0")
    }
}
