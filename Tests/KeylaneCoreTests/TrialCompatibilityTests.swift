#if KEYLANE_LOCAL_STORE_TEST
import XCTest
import SQLite3
@testable import KeylaneCore

final class TrialCompatibilityTests: XCTestCase {
    func testApplicationHandoffRequiresLiteralBundles() {
        typealias Interaction = MacOSReviewedDesktopAction.Interaction
        let tool = "/Applications/Example.app"
        let target = "/System/Applications/TextEdit.app"
        func request(_ paths: [String]) throws -> Interaction? {
            Interaction(method: "launchApplication", payload: String(decoding: try JSONEncoder().encode(paths), as: UTF8.self))
        }
        XCTAssertEqual(try request([target])?.capability, "desktop.applications.launch")
        XCTAssertNotNil(try request([target, tool]))
        for paths in [[], [target, target], ["/Applications/../tmp/Bad.app"], ["/tmp/Fake.app"],
                      ["/Applications/file.txt", tool], [target, tool, "/Applications/Third.app"]] {
            XCTAssertNil(try request(paths))
        }
    }

    func testInitialCatalogueScope() {
        var launch = StoreGuestLaunchContext()
        launch.mode = .view
        let allowed = MacOSRestrictedNoViewDriver.allowsInitialCatalogue
        XCTAssertFalse(allowed(launch, .applications, nil))
        launch.isLocalTrialCommand = true
        XCTAssertTrue(allowed(launch, .applications, nil))
        XCTAssertFalse(allowed(launch, .frontmostApplication, nil))
        XCTAssertFalse(allowed(launch, .applications, "file"))
        XCTAssertFalse(allowed(launch, .clipboard, nil))
        launch.invocation = .init(type: .background)
        XCTAssertFalse(allowed(launch, .applications, nil))
        launch.mode = .menuBar
        launch.invocation = .init()
        XCTAssertFalse(allowed(launch, .applications, nil))
    }

    func testEditorRecentsProjection() throws {
        // NOFOLLOW also rejects the /var -> /private/var alias used by temporaryDirectory.
        let root = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(root) }
        let file = URL(fileURLWithPath: String(cString: root)).appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertNil(TrialEditorRecents.read(file))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        let sql = """
        CREATE TABLE ItemTable(key TEXT PRIMARY KEY, value TEXT);
        INSERT INTO ItemTable VALUES ('other', 'private');
        INSERT INTO ItemTable VALUES ('recently.opened', '{"entries":[{"folderUri":"file:///Synthetic/demo","label":"private"},{"fileUri":"https://example.invalid"}]}');
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        XCTAssertNil(TrialEditorRecents.read(file, exists: { _ in false }))
        let data = try XCTUnwrap(TrialEditorRecents.read(file, exists: { $0 == "/Synthetic/demo" }))
        XCTAssertEqual(data, #"{"backupWorkspaces":{"folders":[{"folderUri":"file:///Synthetic/demo"}]}}"#)
    }

    func testCelebrationAndPackagedAudioEffects() throws {
        guard let helper = ProcessInfo.processInfo.environment["TEST_RUN_HELPER"] else {
            throw XCTSkip("Requires built trial helper")
        }
        let api = try XCTUnwrap(MacOSReviewedRaycastAPI.files(for: .tinycast).first { $0.path.hasSuffix("/api/index.js") })
        let source = String(decoding: api.body, as: UTF8.self)
        let open = try XCTUnwrap(source.range(of: "async function open(target")).lowerBound
        let end = try XCTUnwrap(source.range(of: "export async function showInFinder")).lowerBound
        let module = String(decoding: MacOSNodeSQLiteExec.file(for: .tinycast).body, as: UTF8.self)
        let start = try XCTUnwrap(module.range(of: "function invalid()")).lowerBound
        let finish = try XCTUnwrap(module.range(of: "function execFile(file", range: start..<module.endIndex)).lowerBound
        let js = """
        const register = () => () => {}, run = () => { throw Error('unexpected query'); };
        \(source[open..<end])
        \(module[start..<finish])
        var __keylaneCommandExports = {default: async () => {
          await open("raycast://confetti");
          await exec('afplay "/assets/demo.wav"', {windowsHide:true});
          if (!keylane.closeWindow("false")) throw Error("navigation unavailable");
        }};
        """
        let data = try MacOSRestrictedNoViewDriver.prebuiltRequest(source: js)
        var input = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String:Any])
        input["closeWindow"] = true
        let output = try MacOSOwnedHelperProcess().run(helper: URL(fileURLWithPath: helper),
            input: JSONSerialization.data(withJSONObject: input), timeout: .seconds(5), outputLimit: 64 * 1024)
        let result = try JSONDecoder().decode(MacOSNoViewCapabilities.Response.self, from: output)
        XCTAssertEqual(result.effects.map(\.kind), [.celebrate, .playAsset, .close])
        XCTAssertEqual(result.effects.map(\.value), ["", "demo.wav", "false"])
    }

    func testPackagedWaveOnly() throws {
        let bytes = Data("RIFF1234WAVE".utf8) + Data(repeating: 0, count: 32)
        let assets = ["/assets/demo.wav": bytes, "/assets/../demo.wav": bytes, "/assets/fake.wav": Data(repeating: 0, count: 44)]
        XCTAssertEqual(MacOSNoViewCapabilities.packagedWave("demo.wav", assets: assets), bytes)
        for name in ["../demo.wav", "fake.wav", "/demo.wav", "missing.wav"] {
            XCTAssertNil(MacOSNoViewCapabilities.packagedWave(name, assets: assets))
        }
    }

    func testTrialFormCacheAndExistingSeals() throws {
        let source = try RaycastStoreSource(slug: "form-fixture",
            catalog: .init(revision: String(repeating: "f", count: 40), slugs: ["form-fixture"]))
        let data = Data(#"""
        {"name":"form-fixture","title":"Form","author":"fixture","platforms":["macOS"],"commands":[
          {"name":"edit","title":"Edit","mode":"view"}]}
        """#.utf8)
        let manifest = try MacOSReviewedRaycastCommand.manifest(data: data, files: ["src/edit.tsx"],
            source: source, apiVersion: "1.104.24")
        let entry = try XCTUnwrap(MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: "1.104.24", manifest: manifest).first)
        XCTAssertTrue(entry.capabilities.contains("cache.write"))
        for grants in [entry.capabilities, entry.capabilities.subtracting(["desktop.applications.launch", "navigation.close"]),
                       entry.capabilities.subtracting(["desktop.applications.launch", "navigation.close", "desktop.applications.read"]),
                       entry.capabilities.subtracting(["desktop.applications.launch", "navigation.close", "desktop.applications.read", "cache.write"])] {
            XCTAssertTrue(MacOSExtensionRunAdmission.supports(command: manifest.commands[0], manifest: manifest,
                capabilities: grants, localEntry: entry))
        }
    }

    func testScheduledCommandsAndMenuRemainDistinct() throws {
        let source = try RaycastStoreSource(slug: "scheduled",
            catalog: .init(revision: String(repeating: "f", count: 40), slugs: ["scheduled"]))
        let data = Data(#"""
        {"name":"scheduled","title":"Scheduled","author":"fixture","platforms":["macOS"],"commands":[
          {"name":"poll","title":"Poll","mode":"no-view","interval":"5m"},
          {"name":"status","title":"Status","mode":"menu-bar","interval":"10m"}]}
        """#.utf8)
        let manifest = try MacOSReviewedRaycastCommand.manifest(data: data, files: ["src/poll.ts","src/status.tsx"],
            source: source, apiVersion: "1.104.24")
        let entries = try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: "1.104.24", manifest: manifest)
        XCTAssertEqual(entries.map(\.mode), [.noView, .menuBar])
        XCTAssertEqual(manifest.commands.map(\.backgroundIntervalSeconds), [300,600])
        for (command, entry) in zip(manifest.commands, entries) {
            XCTAssertTrue(MacOSExtensionRunAdmission.supports(command: command, manifest: manifest,
                capabilities: entry.capabilities, localEntry: entry))
        }
        let menu = try XCTUnwrap(entries.last)
        XCTAssertTrue(MacOSReviewedViewSession.canRun(menu.capabilities))
        XCTAssertFalse(menu.capabilities.contains(MacOSNoViewCapabilities.timers))
        XCTAssertFalse(menu.capabilities.contains("clipboard.read"))
    }

    func testWasmLargeModuleAndStreamingInputs() throws {
        guard let helper = ProcessInfo.processInfo.environment["TEST_RUN_HELPER"] else {
            throw XCTSkip("Requires built trial helper")
        }
        let check = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Integration/local-webassembly.mjs")
        let suite = try String(contentsOf: check, encoding: .utf8).replacingOccurrences(of: "export async", with: "async")
        let source = """
        \(suite)
        var __keylaneCommandExports = {default: async () => {
          await check(true);
          const header = [0,97,115,109,1,0,0,0];
          const W = WebAssembly, reply = bytes => ({arrayBuffer: () => bytes});
          // Valid custom section with a zero-length name and 2 MiB payload.
          const bytes = new Uint8Array(13 + 2097152);
          bytes.set([...header,0,128,128,128,1]);
          const compiled = await W.compile(bytes);
          await W.instantiate(compiled);
          await W.instantiateStreaming(reply(header));
          await W.compileStreaming(reply(Object.assign({length:8}, header)));
          await W.compileStreaming(reply((function*(){ yield* header; })()));
          for (const input of [{length: 2**32}, new Uint8Array(16*1024*1024+1)]) {
            try { await W.compileStreaming(reply(input)); throw Error('missing bound'); }
            catch (e) { if (!(e instanceof RangeError)) throw e; }
          }
          keylane.toast("PASS");
        }};
        """
        let reply = try MacOSOwnedHelperProcess().run(helper: URL(fileURLWithPath: helper),
            input: MacOSRestrictedNoViewDriver.prebuiltRequest(source: source), timeout: .seconds(6), outputLimit: 192*1024)
        let effects = try XCTUnwrap((JSONSerialization.jsonObject(with: reply) as? [String:Any])?["effects"] as? [[String:String]])
        XCTAssertEqual(effects.first?["value"], "PASS")
    }

    func testInteractiveToastInNoViewHelper() throws {
        guard let helper = ProcessInfo.processInfo.environment["TEST_RUN_HELPER"] else {
            throw XCTSkip("Requires built trial helper")
        }
        let file = try XCTUnwrap(MacOSReviewedRaycastAPI.files(for: .tinycast).first { $0.path.hasSuffix("/api/index.js") })
        let api = String(decoding: file.body, as: UTF8.self)
        let start = try XCTUnwrap(api.range(of: "function toastOptions(")).lowerBound
        let end = try XCTUnwrap(api.range(of: "function closeOptions(")).lowerBound
        let source = """
        const ToastStyle = { Success: "SUCCESS" };
        let nextToastID = 1, visibleToast;
        \(api[start..<end].replacingOccurrences(of: "export ", with: ""))
        var __keylaneCommandExports = { default: async function() {
          const action = title => ({title, onAction: async toast => {
            await showToast({ title: title + "-" + toast.title });
          }});
          const first = await showToast({title:"obsolete", primaryAction:action("stale")});
          await first.hide();
          const second = await showToast({title:"start",primaryAction:action("one"),secondaryAction:action("two")});
          second.title = "ready";
        }};
        """
        var request = try XCTUnwrap(JSONSerialization.jsonObject(with: MacOSRestrictedNoViewDriver.prebuiltRequest(source: source)) as? [String: Any])
        request["desktopGrants"] = ["feedback.toast"]
        for slot in [0, 1, 2] {
            var frames = 0
            _ = try MacOSOwnedHelperProcess().run(helper: URL(fileURLWithPath: helper),
                input: JSONSerialization.data(withJSONObject: request) + Data([10]), timeout: .seconds(6),
                outputLimit: 192*1024, arguments: ["--reviewed-no-view-desktop"], nextFrame: { data in
                    frames += 1
                    let frame = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String:Any])
                    if let result = frame["result"] as? [String:Any] {
                        let effects = try XCTUnwrap(result["effects"] as? [[String:String]])
                        XCTAssertEqual(effects.count, slot == 0 ? 0 : 1)
                        if slot != 0 {
                            var state = RaycastStoreToastState()
                            XCTAssertEqual(try state.apply(XCTUnwrap(effects.first?["value"]), from: UUID()).title,
                                           slot == 1 ? "one-ready" : "two-ready")
                        }
                        return .finish
                    }
                    XCTAssertEqual(frame["method"] as? String, "toastAction")
                    let offer = try TrialToastOffer(XCTUnwrap(frame["payload"] as? String), owner: UUID())
                    XCTAssertEqual(offer.toast.title, "ready")
                    XCTAssertEqual(offer.primary, "one")
                    XCTAssertEqual(offer.secondary, "two")
                    XCTAssertEqual(offer.accepted(3), 0)
                    return .send(Data("\"\(offer.accepted(slot))\"\n".utf8))
                })
            XCTAssertEqual(frames, 2)
        }
    }

    func testTrialTimerPolicy() {
        var launch = StoreGuestLaunchContext()
        XCTAssertNil(launch.timerWindowSeconds)
        launch.isLocalTrialCommand = true
        XCTAssertEqual(launch.timerWindowSeconds, 120)
        launch.invocation = .init(type: .background)
        for (interval, expected) in [(10,15), (45,45), (600,120)] {
            launch.refreshIntervalSeconds = interval
            XCTAssertEqual(launch.timerWindowSeconds, expected)
        }
        launch.mode = .menuBar
        XCTAssertNil(launch.timerWindowSeconds)
    }

    func testRetiringNoViewCancelsPendingTimer() throws {
        guard let helper = ProcessInfo.processInfo.environment["TEST_RUN_HELPER"] else {
            throw XCTSkip("Requires built trial helper")
        }
        let source = """
        var __keylaneCommandExports = {default: async () => {
          await new Promise(done => setTimeout(done, 12000));
          keylane.toast("stale");
        }};
        """
        let data = try MacOSRestrictedNoViewDriver.prebuiltRequest(source: source)
        var input = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String:Any])
        input["shortTimers"] = true
        input["timerWindowSeconds"] = 15
        let runner = MacOSOwnedHelperProcess()
        let start = ContinuousClock.now
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { runner.cancel() }
        XCTAssertThrowsError(try runner.run(helper: URL(fileURLWithPath: helper),
            input: JSONSerialization.data(withJSONObject: input), timeout: .seconds(18), outputLimit: 192 * 1024)) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertLessThan(start.duration(to: .now), .seconds(5))
    }

    func testRemovalAndTimersInNoViewHelper() throws {
        let env = ProcessInfo.processInfo.environment
        guard let helper = env["TEST_RUN_HELPER"], let compiler = env["TEST_ESBUILD"],
              let modules = env["TEST_NODE_URL_MODULES"] else {
            throw XCTSkip("Requires built trial helper and esbuild plus staged node-url dependencies")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var files = MacOSNodeWebURL.files + RaycastStoreBuildProject.sharedModules(.tinycast, reviewed: []) + MacOSNodeTimers.files
        files += MacOSReviewedRaycastAssets.files(for: .tinycast).map { .init(path: $0.path, body: $0.body) }
        for file in files {
            let url = dir.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.body.write(to: url)
        }
        try "export function __keylaneReadCacheIndex(){}".write(to: dir.appendingPathComponent("stub.js"), atomically: true, encoding: .utf8)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: modules),
            to: dir.appendingPathComponent(MacOSNodeWebURL.root + "/node_modules"))
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Integration")
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent("local-node-removal.mjs"),
                                         to: dir.appendingPathComponent("removal.mjs"))
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent("local-node-directories.mjs"),
                                         to: dir.appendingPathComponent("directories.mjs"))
        let script = """
        import {check as directories} from "./directories.mjs";
        import {check} from "./removal.mjs";
        import * as fs from "@keylane/reviewed-assets/index.js";
        import * as fsp from "@keylane/reviewed-assets/promises.js";
        import {setTimeout, setImmediate, setInterval, clearInterval} from "./\(MacOSNodeTimers.root)/index.js";
        import {setTimeout as delay} from "./\(MacOSNodeTimers.root)/promises.js";

        export default async function run() {
          await directories();
          await check();
          for (const method of ["rm", "rmdir"]) {
            fs[method+"Sync"]("/support/"+method+"1");
            await new Promise((resolve, reject) => fs[method]("/support/"+method+"2", e => e ? reject(e) : resolve()));
            await fsp[method]("/support/"+method+"3");
          }
          fs.rmSync("/support/missing", {force:true});
          await fsp.rmdir("/support/file");
          try { fs.rmdirSync("/support/missing"); throw Error("missing accepted"); }
          catch(e) { if (e.code !== "ENOENT") throw e; }
          for (const path of ["/support", "/assets/b", "/support/../private"]) {
            try { fs.rmSync(path, {force:true}); throw Error("unexpected removal"); }
            catch(e) { if (e.code !== "EACCES") throw e; }
          }
          await new Promise(done => setImmediate(done));
          await new Promise(done => setTimeout(done, 1));
          await new Promise(done => {const id = setInterval(() => {clearInterval(id);done()}, 1)});
          let cancelled = true;
          const long = setTimeout(() => { cancelled = false; }, 10000);
          clearTimeout(long);
          const immediate = setImmediate(() => { cancelled = false; });
          clearImmediate(immediate);
          let refused = false;
          try { setTimeout(() => {}, 16000); } catch(e) { refused = e instanceof RangeError; }
          if (!refused) throw Error("timer limit");
          for (let i = 0; i < 40; i++) await new Promise(done => setImmediate(done));
          let ticks = 0;
          await new Promise(done => {
            const id = setInterval(() => { if (++ticks === 40) { clearInterval(id); done(); } }, 2);
          });
          await new Promise(done => setTimeout(done, 2600));
          const value = await delay(2700,"ok");
          if (!cancelled || ticks !== 40) throw Error("late callback");
          keylane.toast(value);
        }
        """
        try script.write(to: dir.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        let build = Process()
        build.executableURL = URL(fileURLWithPath: compiler)
        build.currentDirectoryURL = dir
        build.arguments = ["main.js","--bundle","--platform=neutral","--main-fields=main","--global-name=__keylaneCommandExports",
            "--format=iife","--outfile=out.js","--alias:@raycast/api=./stub.js",
            "--inject:./node_modules/@keylane/node-url/globals.js", "--inject:./node_modules/@keylane/node-buffer/index.js",
            "--alias:node:url=@keylane/node-url/index.js", "--alias:node:fs=@keylane/reviewed-assets/index.js", "--alias:node:fs/promises=@keylane/reviewed-assets/promises.js"]
        try build.run()
        build.waitUntilExit()
        XCTAssertEqual(build.terminationStatus, 0)
        let source = try String(contentsOf: dir.appendingPathComponent("out.js"), encoding: .utf8)
        let data = try MacOSRestrictedNoViewDriver.prebuiltRequest(source: source)
        var input = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String:Any])
        var tree = ["/support/keep":"YQ==", "/support/file":"YQ=="]
        for name in ["rm","rmdir"] {
            for i in 1...3 { tree["/support/\(name)\(i)/child"] = "YQ==" }
        }
        input["supportFiles"] = tree
        input["shortTimers"] = true
        input["timerWindowSeconds"] = 15
        let output = try MacOSOwnedHelperProcess().run(helper: URL(fileURLWithPath: helper),
            input: JSONSerialization.data(withJSONObject: input), timeout: .seconds(20), outputLimit: 192 * 1024)
        let reply = try JSONDecoder().decode(MacOSNoViewCapabilities.Response.self, from: output)
        XCTAssertEqual(reply.effects.first?.value, "ok")
        XCTAssertEqual(try JSONDecoder().decode([String:String].self, from: XCTUnwrap(reply.supportFiles)), ["/support/keep":"YQ=="])
    }
}
#endif
