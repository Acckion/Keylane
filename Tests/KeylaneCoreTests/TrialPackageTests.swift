#if KEYLANE_LOCAL_STORE_TEST
import Foundation
import XCTest
@testable import KeylaneCore

final class TrialPackageTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
    private var project: URL { root.appendingPathComponent("demo") }
    private let fm = FileManager.default

    override func setUpWithError() throws {
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    func testPersistentPlanSelectsAllModesAndRejectsIdentityMismatch() throws {
        let source = try RaycastStoreSource(slug: "demo", catalog: .init(revision: String(repeating: "a", count: 40), slugs: ["demo"]))
        let commands = ["view", "menu-bar", "no-view"].map { ["name": $0, "mode": $0, "title": $0] }
        let json: [String: Any] = ["name":"demo","author":"fixture","title":"Demo","commands":commands]
        let manifest = project.appendingPathComponent("package.json")
        try JSONSerialization.data(withJSONObject: json).write(to: manifest)
        for command in commands {
            try Data("module.exports = () => null".utf8).write(to: project.appendingPathComponent(command["name"]! + ".js"))
        }
        let package = try RaycastStoreSourcePackage(bundled: source, directory: project)
        let selection = try RaycastStoreBuildDependencies(source: package, supportedRuntimeAPIVersions: ["2.15.1"], target: .macOSArm64)
        XCTAssertEqual(selection.localEntries.count, 3)
        XCTAssertTrue(selection.localEntries.allSatisfy { $0.requiresLocalContract })
        let staging = try MacOSReviewedRaycastViewAdapter.stagingDependencies(for: source, target: .macOSArm64, selection: selection)
        XCTAssertTrue(staging.usesRenderer)
        XCTAssertThrowsError(try RaycastStoreBuildDependencies(source: package, supportedRuntimeAPIVersions: [], target: .macOSArm64))
        XCTAssertThrowsError(try RaycastStoreSourcePackage(bundled: MacOSLocalTrialSource.vscode, directory: project))
        try JSONSerialization.data(withJSONObject: json.merging(["name":"other"]) { _, new in new }).write(to: manifest)
        XCTAssertThrowsError(try RaycastStoreSourcePackage(bundled: source, directory: project))
    }

    func testCompiledMenuAndDetail() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["PREBUILT_DEBUG_PRODUCTS"], let compiler = env["PREBUILT_ESBUILD"],
              let archivePath = env["KEYLANE_TEST_RENDERER_ARCHIVES"] else { throw XCTSkip("Requires pinned runtime archives and helpers") }
        let products = URL(fileURLWithPath: path)
        let helper = root.appendingPathComponent("keylane-extension-build")
        let executable = root.appendingPathComponent("esbuild")
        try fm.copyItem(at: products.appendingPathComponent(helper.lastPathComponent), to: helper)
        try fm.copyItem(at: URL(fileURLWithPath: compiler), to: executable)
        typealias B = MacOSExtensionBuild
        let recipe = try B.Recipe(compilerSHA256: B.hash(Data(contentsOf: executable)), helperSHA256: B.hash(Data(contentsOf: helper)))
        let builder = try B.Coordinator(expected: recipe, service: RaycastPrebuiltSessionTests.Fixture(recipe: recipe, helper: helper))
        let source = try RaycastStoreSource(slug: "demo", catalog: .init(revision: String(repeating: "b", count: 40), slugs: ["demo"]))
        for scenario in ["menu-bar", "view", "grid", "handoff"] {
            let mode = scenario == "menu-bar" ? scenario : "view"
            let json: [String: Any] = ["name":"demo","author":"fixture","title":"Demo",
                                        "commands":[["name":"hello","mode":mode,"title":"Sample"]]]
            try JSONSerialization.data(withJSONObject: json).write(to: project.appendingPathComponent("package.json"))
            let component = mode == "view" ? "Detail" : "MenuBarExtra"
            let js = ["grid", "handoff"].contains(scenario) ? """
            const {Grid,List,Action,ActionPanel,open} = require('@raycast/api');
            const h = require('react').createElement;
            const fs = require('fs');
            const tool = '/Applications/Test Cleaner.app';
            const app = '/System/Applications/TextEdit.app';
            const grid = "\(scenario)" === "grid";
            const View = grid ? Grid : List;
            const onAction = async () => {
              if (grid) {
                if (!(await fs.promises.stat(app)).isDirectory()) throw Error("stat");
                await open(app);
              } else {
                await fs.promises.access(tool);
                require('child_process').exec('open -a "' + tool + '" "' + app + '"', error => { if (error) throw error; });
              }
            };
            const image = fs.existsSync(app) ? {fileIcon:app} : "missing";
            module.exports = () => h(View, {}, h(View.Item, {
              title:"TextEdit", id:"textedit", ...(grid ? {content:image} : {icon:image}),
              actions:h(ActionPanel, {}, h(Action, {title:"Open", onAction}))
            }));
            """ : """
            const path = "/Library/Application Support/Code/User/globalStorage/storage.json";
            if ("\(mode)" === "view" && (!require("fs").existsSync(path) || !require("fs").readFileSync(path,"utf8").includes("folderUri") ||
                !require("fs").existsSync(new URL("file:///Synthetic/demo")) || require("fs").existsSync("/Synthetic/other")))
              throw Error("missing read-only snapshot");
            if ("\(mode)" === "view") {
              let denied = false;
              try { require("fs").readFileSync("/Synthetic/demo"); } catch { denied = true; }
              if (!denied) throw Error("unexpected project contents");
            }
            const app = "/System/Applications/TextEdit.app";
            if ("\(mode)" === "view") {
              const fs = require("fs");
              if (!fs.existsSync(app) || !fs.statSync(app).isDirectory() || fs.existsSync("/Applications/Other.app"))
                throw Error("incorrect app directory");
              try { fs.readFileSync(app); throw Error("unexpected read"); }
              catch (e) { if (e.message === "unexpected read") throw e; }
            }
            const joined = require('path').win32.join('C:/Users', 'demo');
            const link = require('@raycast/utils').createDeeplink({ownerOrAuthorName:'fixture',extensionName:'demo',command:'hello'});
            module.exports=()=>require('react').createElement(require('@raycast/api').\(component),{title:'Fixture',markdown:joined+' '+link});
            """
            try Data(js.utf8).write(to: project.appendingPathComponent("hello.js"))
            let package = try RaycastStoreSourcePackage(bundled: source, directory: project)
            let sdk: Set<String> = ["2.15.1"]
            let selection = try RaycastStoreBuildDependencies(source: package, supportedRuntimeAPIVersions: sdk, target: .macOSArm64)
            let staging = try MacOSReviewedRaycastViewAdapter.stagingDependencies(for: source, target: .macOSArm64, selection: selection)
            XCTAssertTrue(staging.usesRenderer)
            var archives = [String: Data]()
            for node in staging.archives {
                archives[node.path] = try Data(contentsOf: URL(fileURLWithPath: archivePath).appendingPathComponent(node.name + ".tgz"))
            }
            let built = try RaycastStoreBuildProject(source: package, supportedRuntimeAPIVersions: sdk, tarballs: archives, target: .macOSArm64)
            let manifest = try RaycastExtensionManifest.readStoreManifest(package.files["package.json"]!, files: Set(package.files.keys))
            let grants = Dictionary(uniqueKeysWithValues: selection.localEntries.map { ($0.commandID, $0.capabilities) })
            let plan = try MacOSReviewedRaycastViewAdapter.installationPlan(project: built, manifest: manifest, commandGrants: grants)
            let artifact = try await builder.build(plan) { true }
            let service = CoordinatorFixtureService(manifest: manifest, versions: sdk)
            let anchor = CoordinatorFixtureAnchor()
            let storage = root.appendingPathComponent("registry-" + scenario)
            let backend = try RaycastStoreInstallCoordinator(root: storage, service: service, anchor: anchor) { _, _ in
                guard case .official = StoreInstallPreparation.current?.alternative else { throw CancellationError() }
                return built
            }
            let installed = try await StoreInstallPreparation.$current.withValue(.init(alternative: .official(owner: "fixture"))) {
                try await RaycastStoreInstaller(backend: backend).prepareAndInstall(source)
            }
            let reopened = try RaycastStoreInstallCoordinator(root: storage, service: service, anchor: anchor) { _, _ in
                XCTFail("reopening should not rebuild")
                throw CancellationError()
            }
            let restored = try await reopened.installations()
            XCTAssertEqual(restored.map(\.id), [installed.id])
            XCTAssertEqual(restored.first?.manifest.commands.first?.mode, manifest.commands.first?.mode)
            let program = String(decoding: try XCTUnwrap(artifact.commands.first).body, as: UTF8.self)
            typealias S = MacOSReviewedViewSession
            let mailbox = S.Mailbox()
            var launch = StoreGuestLaunchContext()
            if mode == "menu-bar" { launch.mode = .menuBar }
            let viewGrants: Set<String> = ["cache.write", "clipboard.paste", "clipboard.read", "clipboard.write",
                "command.launch", "feedback.toast", "files.assets.read", "oauth.authorize", "preferences.read",
                "preferences.selection.read", "runtime.short-timers", "storage.request", "view.render",
                "editor.recents.read", "desktop.applications.read", "desktop.applications.launch", "navigation.close"]
            try S.run(helper: products.appendingPathComponent("keylane-extension-run"), source: program,
                      process: MacOSOwnedHelperProcess(), timeout: .seconds(8), capabilities: mode == "view" ? viewGrants : ["view.render"],
                      launch: launch, applicationPaths: mode == "view" ? ["/System/Applications/TextEdit.app", "/Applications/Test Cleaner.app"] : [],
                      editorSnapshot: mode == "view" ? ["/Library/Application Support/Code/User/globalStorage/storage.json": #"{"backupWorkspaces":{"folders":[{"folderUri":"file:///Synthetic/demo"}]}}"#] : nil,
                      mailbox: mailbox, isCurrent: { true }, publish: { frame, revision in
                if scenario == "grid" || scenario == "handoff" {
                    let path = "/System/Applications/TextEdit.app"
                    XCTAssertEqual(frame.list?.sections.first?.rows.first?.icon?.source, "app-icon:" + path)
                    if revision == 0 {
                        let action = try XCTUnwrap(frame.actions.first)
                        XCTAssertTrue(mailbox.submit(.action(.action(action.id)), revision: revision))
                        return
                    }
                    XCTAssertTrue(frame.allowsDesktopAction)
                    let request = try XCTUnwrap(frame.dataRequests?.first)
                    XCTAssertEqual(frame.dataRequests?.count, 1)
                    XCTAssertEqual(request.method, "launchApplication")
                    let payload = try XCTUnwrap(request.url)
                    XCTAssertEqual(try JSONDecoder().decode([String].self, from: Data(payload.utf8)),
                                   scenario == "grid" ? [path] : [path, "/Applications/Test Cleaner.app"])
                } else if mode == "menu-bar" { XCTAssertEqual(frame.menu?.title, "Fixture") }
                else { XCTAssertEqual(frame.markdown, "C:\\Users\\demo raycast://extensions/fixture/demo/hello") }
                XCTAssertTrue(mailbox.submit(.finish, revision: revision))
            })
        }
    }

    func testOfflineNpmWorkspace() async throws {
        guard ProcessInfo.processInfo.environment["KEYLANE_TEST_NPM_OFFLINE"] == "1" else {
            throw XCTSkip("requires local npm and Node")
        }
        let child = project.appendingPathComponent("packages/helper")
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        let manifest = #"{"name":"demo","version":"1.0.0","title":"Demo","author":"fixture","commands":[{"name":"sample","title":"Demo","mode":"no-view"}],"workspaces":["packages/*"],"scripts":{"install":"exit 95","build":"node build.cjs"}}"#
        try Data(manifest.utf8).write(to: project.appendingPathComponent("package.json"))
        try Data("offline=true\n".utf8).write(to: project.appendingPathComponent(".npmrc"))
        try Data(#"{"name":"fixture-helper","version":"1.0.0","main":"index.js"}"#.utf8).write(to: child.appendingPathComponent("package.json"))
        try Data("module.exports='module.exports=()=>true'".utf8).write(to: child.appendingPathComponent("index.js"))
        try Data("require('fs').writeFileSync('sample.js',require('fixture-helper'))".utf8).write(to: project.appendingPathComponent("build.cjs"))
        let result = try await TrialPackageInstaller.build(project, tool: .npm, rust: false, run: TrialPackageInstaller.execute)
        let source = try RaycastStoreSource(slug: "demo", catalog: .init(revision: String(repeating: "a", count: 40), slugs: ["demo"]))
        let package = try RaycastStoreSourcePackage(bundled: source, directory: result)
        XCTAssertEqual(package.files["sample.js"], Data("module.exports=()=>true".utf8))
        XCTAssertFalse(package.files.keys.contains(where: { $0.contains("node_modules") }))
    }

    func testToolOrderRayAndScriptFallback() async throws {
        for name in ["npm", "pnpm", "yarn", "bun", "node"] {
            try fm.createSymbolicLink(atPath: root.appendingPathComponent(name).path, withDestinationPath: "/usr/bin/true")
        }
        let paths = [root.path]
        XCTAssertEqual(TrialBuildTool.available(in: paths), [.pnpm, .bun, .yarn, .npm])
        for tool in TrialBuildTool.allCases {
            let result = try await TrialPackageInstaller.build(project, tool: tool, rust: false, paths: paths) { binary,args,_,_ in
                XCTAssertEqual(binary.lastPathComponent, tool.rawValue)
                XCTAssertEqual(args, args.first == "install" ? tool.install : ["run","build"])
                if args.first == "install" { XCTAssertTrue(args.contains("--ignore-scripts")) }
            }
            XCTAssertEqual(result, project)
        }
        let bin = project.appendingPathComponent("node_modules/.bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent("ray").path, withDestinationPath: "/usr/bin/true")
        let output = try await TrialPackageInstaller.build(project, tool: .npm, rust: true, paths: paths) { binary,args,_,_ in
            if args.first != "install" {
                XCTAssertEqual(binary.lastPathComponent, "ray")
                XCTAssertEqual(Array(args.prefix(4)), ["build", "-e", "dev", "-o"])
                XCTAssertEqual(args.last, "--non-interactive")
            }
        }
        XCTAssertEqual(output.lastPathComponent, "output")
        do {
            _ = try await TrialPackageInstaller.build(project, tool: .npm, rust: false, paths: paths) { _,args,_,_ in
                XCTAssertEqual(args.first, "install")
                throw CancellationError()
            }
            XCTFail("unexpected completion")
        } catch is CancellationError {}
    }
}
#endif
