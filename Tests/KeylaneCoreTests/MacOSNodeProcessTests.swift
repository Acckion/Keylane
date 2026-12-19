import XCTest
import JavaScriptCore
@testable import KeylaneCore

final class MacOSNodeProcessTests: XCTestCase {
    func testVirtualProcessAndMonotonicClock() throws {
        let source = try XCTUnwrap(MacOSNodeProcess.files.first { $0.path.hasSuffix("/index.js") })
        let text = try XCTUnwrap(String(data: source.body, encoding: .utf8))
            .replacingOccurrences(of: "export const ", with: "const ")
            .replacingOccurrences(of: "export function ", with: "function ")
            .replacingOccurrences(of: "export default virtualProcess;", with: "globalThis.virtualProcess = virtualProcess;")
        func fresh(support: Bool = false) throws -> JSContext {
            let context = try XCTUnwrap(JSContext())
            var ticks: Double = 0
            let clock: @convention(block) () -> Double = { ticks += 1_500_000_000; return ticks }
            context.setObject(clock, forKeyedSubscript: "__keylaneMonotonicNS" as NSString)
            if support {
                context.evaluateScript("globalThis.keylane = {readSupport(){throw Error('unexpected read')}};")
            }
            context.evaluateScript(text)
            XCTAssertNil(context.exception)
            return context
        }
        let context = try fresh()
        XCTAssertEqual(context.evaluateScript("[virtualProcess.platform,virtualProcess.arch,virtualProcess.cwd(),typeof virtualProcess.env.HOME,typeof __keylaneMonotonicNS].join('|')")?.toString(), "darwin|arm64|/|undefined|undefined")
        XCTAssertEqual(context.evaluateScript("virtualProcess.env.TEST = 42; virtualProcess.env.TEST")?.toString(), "42")
        XCTAssertEqual(context.evaluateScript("JSON.stringify(virtualProcess.hrtime())")?.toString(), "[1,500000000]")
        XCTAssertEqual(context.evaluateScript("JSON.stringify(virtualProcess.hrtime([1,750000000]))")?.toString(), "[1,250000000]")
        XCTAssertEqual(context.evaluateScript("virtualProcess.hrtime.bigint().toString()")?.toString(), "4500000000")
        XCTAssertEqual(context.evaluateScript("virtualProcess.uptime()")?.toDouble(), 6)
        XCTAssertEqual(context.evaluateScript("(()=>{try{virtualProcess.hrtime(null)}catch(e){return e.code}})()")?.toString(), "ERR_INVALID_ARG_TYPE")
        XCTAssertEqual(context.evaluateScript("(()=>{try{virtualProcess.hrtime([])}catch(e){return e.code}})()")?.toString(), "ERR_OUT_OF_RANGE")
        XCTAssertEqual(context.evaluateScript("[virtualProcess.pid,virtualProcess.ppid,virtualProcess.execPath,typeof virtualProcess.exit,typeof virtualProcess.kill].join('|')")?.toString(), "1|0||undefined|undefined")
        let warnings = context.evaluateScript("""
            (() => {
              const messages = [];
              const previous = console.warn;
              try {
                console.warn = (...args) => messages.push(args);
                virtualProcess.emitWarning(new Error('synthetic'));
                virtualProcess.emitWarning(0);
                return JSON.stringify(messages);
              } finally { console.warn = previous; }
            })()
            """)
        XCTAssertEqual(warnings?.toString(), #"[["Error: synthetic"],["0"]]"#)
        let output = context.evaluateScript(#"""
            (() => {
              const traces = [], previous = [console.log, console.error];
              try {
                console.log = text => traces.push(['log', text]);
                console.error = text => traces.push(['error', text]);
                virtualProcess.stdout.write('one\n\n');
                virtualProcess.stderr.write('two\n');
                return JSON.stringify([traces, virtualProcess.stderr.isTTY, virtualProcess.stdout.columns]);
              } finally { [console.log, console.error] = previous; }
            })()
            """#)?.toString()
        XCTAssertEqual(output, #"[[["log","one\n"],["error","two"]],false,80]"#)
        XCTAssertNil(context.exception)
        let authorized = try fresh(support: true)
        XCTAssertEqual(authorized.evaluateScript("virtualProcess.cwd()")?.toString(), "/support")
        XCTAssertEqual(authorized.evaluateScript("typeof virtualProcess.env.HOME")?.toString(), "undefined")
        let checkMetadata = #"""
            (() => {
              const p = virtualProcess;
              if (p.version !== 'v22.0.0' || p.versions.node !== '22.0.0' || p.versions.v8 !== '12.0.0'
                  || p.versions.tinycast !== '1' || p.title !== 'keylane-extension' || p.argv0 !== 'node'
                  || JSON.stringify(p.argv) !== '["node","extension"]' || JSON.stringify(p.execArgv) !== '[]') return false;
              let calls = 0;
              if (p.stdin.isTTY !== false || 'fd' in p.stdin || 'read' in p.stdin
                  || p.stdin.on('data', () => calls++) !== undefined
                  || p.stdin.resume() !== undefined || p.stdin.pause() !== undefined || calls) return false;
              const first = p.memoryUsage();
              first.rss = 99;
              const snapshot = p.memoryUsage();
              return Object.keys(snapshot).length === 5 &&
                ['rss', 'heapTotal', 'heapUsed', 'external', 'arrayBuffers'].every(k => snapshot[k] === 0);
            })()
            """#
        XCTAssertEqual(context.evaluateScript(checkMetadata)?.toBool(), true)
        context.evaluateScript("virtualProcess.argv.push('probe'); virtualProcess.execArgv.push('probe'); virtualProcess.title = 'probe'; virtualProcess.versions.node = 'probe'; virtualProcess.stdin.isTTY = true")
        XCTAssertNil(context.exception)
        let other = try fresh()
        XCTAssertEqual(other.evaluateScript(checkMetadata)?.toBool(), true)
        XCTAssertNil(other.exception)
        XCTAssertEqual(other.evaluateScript("typeof virtualProcess.env.TEST")?.toString(), "undefined")
    }
}
