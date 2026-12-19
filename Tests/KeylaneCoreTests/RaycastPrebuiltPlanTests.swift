#if KEYLANE_LOCAL_STORE_TEST
import Foundation
import XCTest
@testable import KeylaneCore

final class RaycastPrebuiltPlanTests: XCTestCase {
    private let fm = FileManager.default
    private let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
    private var inbox: URL { root.appendingPathComponent("inbox") }
    private var imported: URL { inbox.appendingPathComponent("demo") }

    private func write(_ base: URL, _ path: String, _ text: String) throws {
        let url = base.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func manifest(show: String = "show", install: Bool = false) throws -> String {
        var object: [String: Any] = [
            "name": "demo", "author": "fixture", "title": "Demo", "version": "1.0.0",
            "commands": [(show, "view"), ("menu", "menu-bar"), ("run", "no-view"), ("missing", "view")]
                .map { ["name": $0.0, "title": $0.0, "mode": $0.1] }
        ]
        if install { object["scripts"] = ["install": "echo fixture"] }
        return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    override func setUpWithError() throws {
        let source = root.appendingPathComponent("source")
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        try write(source, "package.json", manifest())
        for name in ["show", "menu", "run"] {
            try write(source, name + ".js", "export default () => '\(name)';")
        }
        try write(source, "assets/icons/demo.txt", "asset")
        try write(source, "node_modules/demo-lib/index.js", "module.exports = 42;")
        let item = try RaycastPrebuiltImport.folder(source, into: inbox)
        XCTAssertEqual(Set(item.commands), ["show", "menu", "run"])
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: root)
    }

    func testNoRendererFallbackForMissingOrForgedArchive() throws {
        XCTAssertThrowsError(try RaycastPrebuiltImport.buildPlan(imported))
        let archives = root.appendingPathComponent("archives")
        try write(archives, "react.tgz", "wrong digest")
        XCTAssertThrowsError(try RaycastPrebuiltImport.buildPlan(imported, rendererArchives: archives)) {
            XCTAssertEqual($0 as? RaycastStoreDependencyArchive.Failure, .integrity)
        }
    }

    func testImportedPlanOnlyWrapsBuiltViewAndMenuCommands() throws {
        guard let path = ProcessInfo.processInfo.environment["KEYLANE_TEST_RENDERER_ARCHIVES"] else {
            throw XCTSkip("Requires pinned React renderer archives")
        }
        let plan = try RaycastPrebuiltImport.buildPlan(imported, rendererArchives: URL(fileURLWithPath: path))
        XCTAssertEqual(plan.entries, ["src/menu.js", "src/run.js", "src/show.js"])
        XCTAssertEqual(plan.viewEntries, ["src/menu.js", "src/show.js"])
        XCTAssertNil(plan.timerViewEntries)
        let files = Dictionary(uniqueKeysWithValues: plan.files.map { ($0.path, $0.body) })
        for path in ["package.json", "assets/icons/demo.txt", "node_modules/demo-lib/index.js"] {
            XCTAssertEqual(files[path], try Data(contentsOf: imported.appendingPathComponent(path)))
        }
        for name in ["menu.js", "show.js", "run.js"] {
            XCTAssertEqual(files[name], try Data(contentsOf: imported.appendingPathComponent(name)))
        }
        for name in ["menu.js", "show.js"] {
            let wrapper = plan.compilerEntry("src/" + name)
            XCTAssertNotEqual(wrapper, "src/" + name)
            XCTAssertEqual(files[wrapper], MacOSExtensionBuild.viewWrapper(command: name))
        }
        XCTAssertEqual(plan.compilerEntry("src/run.js"), "src/run.js")
        XCTAssertNil(files["src/__keylane-start-run.js"])
    }

    func testRevalidatesImportedFilesBeforePlanning() throws {
        for name in ["show.js", "menu.js"] { try fm.removeItem(at: imported.appendingPathComponent(name)) }
        let plan = try RaycastPrebuiltImport.buildPlan(imported)
        XCTAssertEqual(plan.entries, ["src/run.js"])
        XCTAssertNil(plan.viewEntries)
        for (path, text) in [
            ("node_modules/@keylane/xxx/index.js", "// reserved"),
            ("node_modules/demo-lib/package.json", #"{"scripts":{"install":"echo fixture"}}"#),
            ("node_modules/demo-lib/addon.node", "fixture"),
            ("src/missing.js", "// forged")
        ] {
            try write(imported, path, text)
            XCTAssertThrowsError(try RaycastPrebuiltImport.buildPlan(imported), path)
            let cleanup = path.hasPrefix("node_modules/@keylane/") ? "node_modules/@keylane"
                : path.hasPrefix("src/") ? "src" : path
            try fm.removeItem(at: imported.appendingPathComponent(cleanup))
            _ = try RaycastPrebuiltImport.buildPlan(imported)
        }
    }

    func testRejectsInstallScriptAndEscapingCommandEvenWithOtherBuiltEntries() throws {
        for name in ["show.js", "menu.js"] { try fm.removeItem(at: imported.appendingPathComponent(name)) }
        _ = try RaycastPrebuiltImport.buildPlan(imported)
        try write(imported, "package.json", manifest(install: true))
        XCTAssertThrowsError(try RaycastPrebuiltImport.buildPlan(imported))
        try write(inbox, "outside.js", "// outside")
        try write(imported, "package.json", manifest(show: "../outside"))
        XCTAssertThrowsError(try RaycastPrebuiltImport.buildPlan(imported))
    }

    func testRejectsSymlinkInNestedResources() throws {
        for name in ["show.js", "menu.js"] { try fm.removeItem(at: imported.appendingPathComponent(name)) }
        _ = try RaycastPrebuiltImport.buildPlan(imported)
        try fm.createSymbolicLink(at: imported.appendingPathComponent("assets/icons/link.txt"),
                                  withDestinationURL: imported.appendingPathComponent("run.js"))
        XCTAssertThrowsError(try RaycastPrebuiltImport.buildPlan(imported))
    }
}
#endif
