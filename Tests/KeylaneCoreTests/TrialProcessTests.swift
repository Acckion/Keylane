#if KEYLANE_LOCAL_STORE_TEST
import XCTest
@testable import KeylaneCore

final class TrialProcessTests: XCTestCase {
    func testLeaseAndChildIsolation() throws {
        var active = false
        let host = TrialProcessSession { active }
        func send(_ request: [String:Any]) throws -> [String:Any] {
            host.reply(try JSONSerialization.data(withJSONObject: request))
        }
        let start: [String:Any] = ["op":"start","file":"/bin/sleep","args":["2"]]
        XCTAssertEqual(try send(start)["error"] as? String, "EACCES")
        active = true
        let id = try XCTUnwrap(send(start)["id"] as? Int)
        XCTAssertEqual(try send(["op":"kill","id":999,"signal":15])["error"] as? String, "ESRCH")
        XCTAssertEqual(try send(["op":"kill","id":id,"signal":9]).count, 0)
        var result: [String:Any] = [:]
        for _ in 0..<100 where result["status"] == nil { result = try send(["op":"read","id":id]) }
        XCTAssertEqual(result["signal"] as? Int32, 9)
        active = false
        XCTAssertEqual(try send(start)["error"] as? String, "EACCES")
    }

    func testExplicitSignalsUseCurrentLeaseAndProtectHost() throws {
        let owner = TrialProcessSession { true }
        let start = try owner.reply(JSONSerialization.data(withJSONObject: [
            "op":"start", "file":"/bin/sleep", "args":["4"]
        ]))
        let pid = try XCTUnwrap(start["pid"] as? Int32)
        var active = true
        let sender = TrialProcessSession(helper: 123456789) { active }
        func signal(_ target: Int32, _ number: Int32) throws -> String? {
            let data = try JSONSerialization.data(withJSONObject: ["op":"signal", "id":target, "signal":number])
            return sender.reply(data)["error"] as? String
        }
        for target: Int32 in [0, 1, -1, getpid(), -getpgrp(), 123456789, -123456789] {
            XCTAssertEqual(try signal(target, 0), "EPERM")
        }
        XCTAssertEqual(try signal(pid, 999), "EINVAL")
        XCTAssertNil(try signal(pid, 0))
        active = false
        XCTAssertEqual(try signal(pid, 0), "EACCES")
        active = true
        XCTAssertNil(try signal(-pid, SIGTERM))
        let read = try JSONSerialization.data(withJSONObject: ["op":"read", "id":try XCTUnwrap(start["id"])])
        var result: [String:Any] = [:]
        for _ in 0..<100 where result["status"] == nil { result = owner.reply(read) }
        XCTAssertEqual(result["signal"] as? Int32, SIGTERM)
    }

    func testTrialHelper() throws {
        let env = ProcessInfo.processInfo.environment
        guard let compiler = env["TEST_ESBUILD"], let helper = env["TEST_RUN_HELPER"] else {
            throw XCTSkip("Requires built trial helper and esbuild")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = MacOSNodeWebURL.files + RaycastStoreBuildProject.sharedModules(.tinycast, reviewed: []) +
            [MacOSNodeSQLiteExec.file(for:.tinycast),MacOSNodeSQLiteExec.databaseFile]
        for file in files {
            let url = dir.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try file.body.write(to:url)
        }
        try "export function executeSQL(){throw Error()}".write(to:dir.appendingPathComponent("utils.js"),atomically:true,encoding:.utf8)
        let fixture = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Integration/trial-process.mjs")
        try FileManager.default.copyItem(at:fixture,to:dir.appendingPathComponent("check.js"))
        let build = Process()
        build.executableURL = URL(fileURLWithPath:compiler)
        build.currentDirectoryURL = dir
        build.arguments = ["check.js","--bundle","--platform=neutral","--global-name=__keylaneCommandExports",
                           "--format=iife","--outfile=result.js","--alias:@raycast/utils=./utils.js",
                           "--alias:child_process=./"+MacOSNodeSQLiteExec.file.path,
                           "--alias:node:process=./"+MacOSNodeProcess.root+"/index.js"]
        try build.run()
        build.waitUntilExit()
        XCTAssertEqual(build.terminationStatus,0)
        let source = try String(contentsOf:dir.appendingPathComponent("result.js"),encoding:.utf8)
        for enabled in [false,true] {
            let process = MacOSOwnedHelperProcess()
            process.processLease = { enabled }
            let request = try MacOSRestrictedNoViewDriver.prebuiltRequest(source:source)
            let reply = try process.run(helper:URL(fileURLWithPath:helper),input:request,timeout:.seconds(5),outputLimit:192*1024)
            let effects = try XCTUnwrap((JSONSerialization.jsonObject(with:reply) as? [String:Any])?["effects"] as? [[String:String]])
            XCTAssertEqual(effects.first?["value"],enabled ? "PASS" : "DENIED")
            for menu in [false,true] {
                var launch = StoreGuestLaunchContext()
                launch.mode = menu ? .menuBar : .view
                let mailbox = MacOSReviewedViewSession.Mailbox()
                let runtime = MacOSOwnedHelperProcess()
                runtime.processLease = { enabled }
                try MacOSReviewedViewSession.run(helper: URL(fileURLWithPath:helper),
                    source: "globalThis.menuTest = \(menu);\n" + source, process: runtime,
                    timeout: .seconds(6), capabilities: ["view.render"], launch: launch,
                    mailbox: mailbox, isCurrent: {true}, publish: { detail, revision in
                        XCTAssertEqual(detail.menu?.title ?? detail.markdown, enabled ? "PASS" : "DENIED")
                        XCTAssertTrue(mailbox.submit(.finish,revision:revision))
                    })
            }
        }
    }
}
#endif
