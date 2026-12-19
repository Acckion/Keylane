import Darwin
import XCTest
import JavaScriptCore
@testable import KeylaneCore

final class MacOSNodeOSTests: XCTestCase {
    func testVirtualOSValuesInJavaScriptCore() throws {
        let context = try XCTUnwrap(JSContext())
        let source = try XCTUnwrap(String(data: MacOSNodeOS.file.body, encoding: .utf8))
        context.evaluateScript("var module={exports:{}};\n" + source + "\nvar os=module.exports;")
        XCTAssertNil(context.exception)
        let result = context.evaluateScript("""
          JSON.stringify({ platform: os.platform(), type: os.type(), endian: os.endianness(),
            arch: os.arch(), devNull: os.devNull, eol: os.EOL, home: os.homedir(), tmp: os.tmpdir(), user: os.userInfo(),
            userFresh: os.userInfo() !== os.userInfo() })
          """)?.toString()
        XCTAssertNil(context.exception)
        let data = try XCTUnwrap(result?.data(using: .utf8))
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(value["platform"] as? String, "darwin")
        XCTAssertEqual(value["type"] as? String, "Darwin")
        XCTAssertEqual(value["endian"] as? String, "LE")
        XCTAssertEqual(value["arch"] as? String, "arm64")
        XCTAssertEqual(value["devNull"] as? String, "/dev/null")
        XCTAssertEqual(value["eol"] as? String, "\n")
        XCTAssertEqual(value["home"] as? String, "/")
        XCTAssertEqual(value["tmp"] as? String, "/tmp")
        XCTAssertEqual(value["userFresh"] as? Bool, true)
        let user = try XCTUnwrap(value["user"] as? [String: Any])
        XCTAssertEqual(user["username"] as? String, "keylane")
        XCTAssertEqual(user["uid"] as? Int, -1)
        XCTAssertEqual(user["gid"] as? Int, -1)
        XCTAssertTrue(user["shell"] is NSNull)
        XCTAssertEqual(user["homedir"] as? String, "/")
    }

    func testMetricsRequireAnExplicitHostBridge() throws {
        let context = try XCTUnwrap(JSContext())
        let source = try XCTUnwrap(String(data: MacOSNodeOS.file.body, encoding: .utf8))
        context.evaluateScript("var module={exports:{}};\n" + source + "\nvar os=module.exports;")
        XCTAssertNil(context.exception)
        let names = ["release", "totalmem", "freemem", "uptime", "loadavg"]
        for name in names {
            XCTAssertEqual(context.evaluateScript(
                "(() => { try { os.\(name)() } catch (error) { return error.code } })()"
            )?.toString(), "EPERM")
        }
        let sample = #"""
        globalThis.keylane = {osMetrics(name) {
          const values = {release: 'Synthetic', totalmem: 4096, freemem: 1024, uptime: 42.5, loadavg: [0.1,0.2,0.3]};
          return JSON.stringify([values[name]]);
        }};
        JSON.stringify([os.release(),os.totalmem(),os.freemem(),os.uptime(),os.loadavg()]);
        """#
        XCTAssertEqual(context.evaluateScript(sample)?.toString(), #"["Synthetic",4096,1024,42.5,[0.1,0.2,0.3]]"#)
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("os.hostname()")?.toString(), "localhost")
        for name in ["cpus", "networkInterfaces"] {
            XCTAssertEqual(context.evaluateScript(
                "(() => { try { os.\(name)() } catch (error) { return error.code } })()"
            )?.toString(), "EPERM")
        }
    }

    func testOSBootSnapshotAndLiveQueries() throws {
        let vm = try XCTUnwrap(JSContext())
        let source = try XCTUnwrap(String(data: MacOSNodeOS.file.body, encoding: .utf8))
        vm.evaluateScript("""
            var module = {exports:{}}, sequence = 0;
            globalThis.keylane = {
              osProfile: JSON.stringify({hostname:'fixture',homedir:'/Users/lab',tmpdir:'/tmp/lab',
                username:'lab',uid:501,gid:20,shell:'/bin/zsh'}),
              osCPU: () => JSON.stringify([{times:{idle:++sequence}}]),
              osInterfaces: () => JSON.stringify([{name:'__proto__',address:'::1'},{name:'__proto__',address:'127.0.0.1'}])
            };
            """ + "\n" + source + "\nvar os=module.exports;")
        XCTAssertNil(vm.exception)
        XCTAssertEqual(vm.evaluateScript("""
            keylane.osProfile = '{}';
            os.userInfo().username = 'changed';
            [os.hostname(),os.homedir(),os.tmpdir(),os.userInfo().username,os.userInfo().uid,
             os.userInfo().gid,os.userInfo().shell,os.cpus()[0].times.idle,os.cpus()[0].times.idle].join('|')
            """)?.toString(), "fixture|/Users/lab|/tmp/lab|lab|501|20|/bin/zsh|1|2")
        XCTAssertEqual(vm.evaluateScript("""
            const result = os.networkInterfaces();
            Object.getPrototypeOf(result) === Object.prototype && result.__proto__.length === 2 &&
              !('name' in result.__proto__[0])
            """)?.toBool(), true)
        XCTAssertEqual(vm.evaluateScript("""
            keylane.osCPU = () => null;
            try { os.cpus() } catch (error) { error.code }
            """)?.toString(), "EIO")
        XCTAssertNil(vm.exception)
    }

    func testDarwinSignalConstantsDoNotGrantProcessControls() throws {
        let text = try XCTUnwrap(String(data: MacOSNodeOS.file.body, encoding: .utf8))
        func fresh() throws -> JSContext {
            let context = try XCTUnwrap(JSContext())
            context.evaluateScript("const module = { exports: {} };\n" + text)
            XCTAssertNil(context.exception)
            return context
        }
        let vm = try fresh()
        let counts = vm.evaluateScript("Object.keys(module.exports.constants.signals).length + ':' + Object.keys(module.exports.constants.errno).length")
        XCTAssertEqual(counts?.toString(), "31:0")
        let signalValues = vm.evaluateScript("const s=module.exports.constants.signals; [s.SIGABRT,s.SIGIOT,s.SIGINFO,s.SIGUSR2].join(',')")
        XCTAssertEqual(signalValues?.toString(), [SIGABRT, SIGIOT, SIGINFO, SIGUSR2].map(String.init).joined(separator: ","))
        XCTAssertEqual(vm.evaluateScript("typeof process + ':' + typeof module.exports.kill")?.toString(), "undefined:undefined")
        vm.evaluateScript("module.exports.constants.signals.SIGUSR2 = -1")
        let freshValue = try fresh().evaluateScript("module.exports.constants.signals.SIGUSR2")?.toInt32()
        XCTAssertEqual(freshValue, SIGUSR2)
    }
}
