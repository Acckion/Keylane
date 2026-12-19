#if KEYLANE_LOCAL_STORE_TEST
import Foundation
import XCTest
@testable import KeylaneCore

final class RaycastPrebuiltLaunchTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
    private var source: URL { root.appendingPathComponent("demo") }
    private let fm = FileManager.default
    private let requiredPreference: [String: Any] = ["name": "input", "type": "textfield", "required": true]

    override func tearDownWithError() throws {
        try fm.removeItem(at: root)
    }

    private func write(_ path: String, _ text: String) throws {
        let url = source.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func command(_ name: String, mode: String = "no-view", extra: [String: Any] = [:]) -> [String: Any] {
        extra.merging(["name": name, "title": name, "mode": mode]) { _, new in new }
    }

    private func manifest(_ commands: [[String: Any]], preferences: [[String: Any]] = [], title: String = "Demo") throws {
        let object: [String: Any] = [
            "name": "demo", "author": "fixture", "title": title, "version": "1.0.0",
            "preferences": preferences, "commands": commands
        ]
        let data = try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
        try write("package.json", String(decoding: data, as: UTF8.self))
    }

    func testMixedPackagePlansOnlyEligibleCommandsWithoutRenderer() throws {
        let optional: [String: Any] = ["name": "label", "type": "textfield", "required": false]
        try manifest([
            command("show", mode: "view"), command("menu", mode: "menu-bar"),
            command("off", extra: ["disabledByDefault": true]),
            command("ask", extra: ["arguments": [["name": "query", "type": "text", "required": false] as [String: Any]]]),
            command("setup", extra: ["preferences": [requiredPreference]]),
            command("missing"), command("run"), command("other", extra: ["preferences": [optional]])
        ], preferences: [optional])
        for name in ["show", "menu", "off", "ask", "setup", "run", "other"] {
            try write(name + ".js", "module.exports = () => 1;")
        }
        let launch = try RaycastPrebuiltLaunch.prepare(source)
        XCTAssertEqual(launch.commands.map(\.name).sorted(), ["other", "run"])
        XCTAssertEqual(launch.plan.entries.sorted(), ["src/other.js", "src/run.js"])
        XCTAssertNil(launch.plan.viewEntries)
        try launch.checkCurrent()
    }

    func testRejectsPackageWithNoEligibleCommand() throws {
        try write("run.js", "module.exports = () => 1;")
        try manifest([command("run")])
        _ = try RaycastPrebuiltLaunch.prepare(source)
        try manifest([command("run")], preferences: [requiredPreference])
        XCTAssertThrowsError(try RaycastPrebuiltLaunch.prepare(source))
        for extra: [String: Any] in [
            ["preferences": [requiredPreference]], ["disabledByDefault": true],
            ["arguments": [["name": "query", "type": "text"]]]
        ] {
            try manifest([command("run", extra: extra)])
            XCTAssertThrowsError(try RaycastPrebuiltLaunch.prepare(source), String(describing: extra))
        }
        try manifest([command("run")])
        try fm.removeItem(at: source.appendingPathComponent("run.js"))
        XCTAssertThrowsError(try RaycastPrebuiltLaunch.prepare(source))
    }

    func testRechecksPackageContentsBeforeLaunch() throws {
        try manifest([command("run")])
        let files = [
            ("run.js", "module.exports = () => 1;", "module.exports = () => 2;"),
            ("assets/demo.txt", "one", "two"),
            ("node_modules/demo-lib/index.js", "module.exports = 1;", "module.exports = 2;")
        ]
        for (path, original, _) in files { try write(path, original) }
        for (path, original, replacement) in files {
            let launch = try RaycastPrebuiltLaunch.prepare(source)
            try launch.checkCurrent()
            try write(path, replacement)
            XCTAssertThrowsError(try launch.checkCurrent(), path)
            try write(path, original)
            let restored = try RaycastPrebuiltLaunch.prepare(source)
            try fm.removeItem(at: source.appendingPathComponent(path))
            XCTAssertThrowsError(try restored.checkCurrent(), path)
            try write(path, original)
        }
        let launch = try RaycastPrebuiltLaunch.prepare(source)
        try launch.checkCurrent()
        try manifest([command("run")], title: "Edit")
        XCTAssertThrowsError(try launch.checkCurrent())
        let revised = try RaycastPrebuiltLaunch.prepare(source)
        try fm.removeItem(at: source.appendingPathComponent("package.json"))
        XCTAssertThrowsError(try revised.checkCurrent())
    }
}
#endif
