import Foundation
import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class ViewExceptionTests: XCTestCase {
    private typealias Session = MacOSReviewedViewSession
    private let grant = MacOSNoViewCapabilities.diagnostics

    #if KEYLANE_LOCAL_STORE_TEST
    func testTrialExceptionConsoleDoesNotForwardExceptionDetails() throws {
        for view in [false, true] {
            let file = view
                ? MacOSReviewedRaycastViewAdapter.files(for: .tinycast).first { $0.path == MacOSReviewedRaycastViewAdapter.modulePath }
                : MacOSReviewedRaycastAPI.files(for: .tinycast).first { $0.path == "node_modules/@raycast/api/index.js" }
            let js = String(decoding: try XCTUnwrap(file).body, as: UTF8.self)
            let start = try XCTUnwrap(js.range(of: view ? "const grants = new Set(" : "function captureException("))
            let end = try XCTUnwrap(js.range(of: view ? "const virtualSQLiteEnabled" : "export function captureMemorySnapshot",
                                             range: start.upperBound..<js.endIndex))
            let context = try XCTUnwrap(JSContext())
            let result = context.evaluateScript("""
            const messages = [], samples = [];
            globalThis.console = {error: value => messages.push(value)};
            globalThis.keylane = {captureExceptionCategory: value => samples.push(value)};
            globalThis.__keylaneViewCapabilities = ["diagnostics.capture"];
            \(js[start.lowerBound..<end.lowerBound])
            const e = new Error("fallback"); e.stack = "synthetic stack";
            captureException(e); e.stack = ""; captureException(e); captureException(42);
            captureException({toString() { throw new Error("trapped"); }});
            JSON.stringify([messages, \(view ? "takeExceptionCategories()" : "samples")])
            """)
            XCTAssertNil(context.exception)
            XCTAssertEqual(result?.toString(), #"[["synthetic stack","fallback","42"],["object","object","number","object"]]"#)
        }
    }

    func testTrialSpecialNamesStayLocal() throws {
        let js = String(decoding: MacOSNodeSemantics.tinycast.queryFile.body, as: UTF8.self)
        let context = try XCTUnwrap(JSContext())
        let result = context.evaluateScript("""
        const module = {}, require = () => ({});
        \(js)
        const fields = module.exports.parse("constructor=a&%63onstructor=b&toString=c&__proto__=x&__proto__=y");
        Object.getPrototypeOf(fields) === null && fields.constructor[0] === Object &&
          fields.toString[0] === Object.prototype.toString && fields.__proto__[0] === Object.prototype &&
          fields.__proto__.slice(1).join() === "x,y" && Object.keys(fields).join() === "constructor,toString" &&
          fields.constructor.slice(1).join() === "a,b" && Object.prototype.x === undefined
        """)
        XCTAssertNil(context.exception)
        XCTAssertEqual(result?.toBool(), true)
    }
    #endif

    func testProjection() throws {
        let files = MacOSReviewedRaycastViewAdapter.files
        let renderer = try XCTUnwrap(files.first { $0.path == MacOSReviewedRaycastViewAdapter.modulePath })
        let api = try XCTUnwrap(files.first { $0.path == "node_modules/@raycast/api/index.js" })
        let swift = String(decoding: renderer.body, as: UTF8.self)
        let start = try XCTUnwrap(swift.range(of: "const grants = new Set("))
        let end = try XCTUnwrap(swift.range(of: "const virtualSQLiteEnabled", range: start.upperBound..<swift.endIndex))
        XCTAssertTrue(String(decoding: api.body, as: UTF8.self).contains("export const { AI, captureException,"))
        XCTAssertTrue(swift.contains("module.exports = { AI, captureException,"))
        for allowed in [false, true] {
            let context = try XCTUnwrap(JSContext())
            context.setObject(allowed ? [grant] : [], forKeyedSubscript: "__keylaneViewCapabilities" as NSString)
            let result = context.evaluateScript("""
            \(swift[start.lowerBound..<end.lowerBound])
            (() => {
              const trap = () => { throw Error("read"); };
              if (captureException(new Proxy({}, { get: trap })) !== undefined) throw Error("return");
              for (const item of ["secret", 1, true, undefined, Symbol(), 1n, trap]) captureException(item);
              const first = takeExceptionCategories() ?? [];
              for (let i = 0; i < 20; ++i) captureException(null);
              return [first.join(","), (takeExceptionCategories() ?? []).length,
                      takeExceptionCategories() === undefined].join("|");
            })()
            """)
            XCTAssertNil(context.exception)
            XCTAssertEqual(result?.toString(), allowed ? "object,string,number,boolean,undefined,symbol,bigint,function|8|true" : "|0|true")
        }
    }

    func testFrameBudgetAndAdmission() throws {
        XCTAssertTrue(Session.canRun([Session.capability, grant]))
        XCTAssertFalse(Session.canRun([grant]))
        XCTAssertFalse(Session.canRun([Session.capability, grant, "diagnostics.upload"]))
        var budget = Session.ExceptionBudget()
        XCTAssertThrowsError(try budget.consume([.object], capabilities: [Session.capability]))
        XCTAssertThrowsError(try JSONDecoder().decode(Session.Detail.self, from:
            Data(#"{"markdown":"","actions":[],"exceptionCategories":["private"]}"#.utf8)))
        let frame = try JSONDecoder().decode(Session.Detail.self, from:
            Data(#"{"markdown":"","actions":[],"exceptionCategories":["object"]}"#.utf8))
        let samples = try budget.consume(frame.exceptionCategories, capabilities: [grant])
        XCTAssertEqual(samples.first?.exceptionCategory, .object)
        XCTAssertNil(samples.first?.peakResidentBytes)
        XCTAssertThrowsError(try budget.consume(Array(repeating: .string, count: 16), capabilities: [grant]))
        XCTAssertEqual(try budget.consume(Array(repeating: .string, count: 15), capabilities: [grant]).count, 15)
        XCTAssertThrowsError(try budget.consume([.string], capabilities: [grant]))
        XCTAssertTrue(try budget.consume(nil, capabilities: []).isEmpty)
    }
}
