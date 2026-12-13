#if KEYLANE_LOCAL_STORE_TEST
import XCTest
@testable import KeylaneCore

final class TrialProcessTests: XCTestCase {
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
        do {
            let process = MacOSOwnedHelperProcess()
            let request = try MacOSRestrictedNoViewDriver.prebuiltRequest(source:source)
            let reply = try process.run(helper:URL(fileURLWithPath:helper),input:request,timeout:.seconds(5),outputLimit:192*1024)
            let effects = try XCTUnwrap((JSONSerialization.jsonObject(with:reply) as? [String:Any])?["effects"] as? [[String:String]])
            XCTAssertEqual(effects.first?["value"],"DENIED")
            for menu in [false,true] {
                var launch = StoreGuestLaunchContext()
                launch.mode = menu ? .menuBar : .view
                let mailbox = MacOSReviewedViewSession.Mailbox()
                let runtime = MacOSOwnedHelperProcess()
                try MacOSReviewedViewSession.run(helper: URL(fileURLWithPath:helper),
                    source: "globalThis.menuTest = \(menu);\n" + source, process: runtime,
                    timeout: .seconds(6), capabilities: ["view.render"], launch: launch,
                    mailbox: mailbox, isCurrent: {true}, publish: { detail, revision in
                        XCTAssertEqual(detail.menu?.title ?? detail.markdown, "DENIED")
                        XCTAssertTrue(mailbox.submit(.finish,revision:revision))
                    })
            }
        }
    }
}
#endif
