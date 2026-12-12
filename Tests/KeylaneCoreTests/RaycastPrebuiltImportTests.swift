import Foundation
import XCTest
import Darwin
@testable import KeylaneCore

final class RaycastPrebuiltImportTests: XCTestCase {
    private let fm = FileManager.default
    private let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
    private var output: URL { root.appendingPathComponent("output") }

    override func setUpWithError() throws {
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: root)
    }

    private func write(_ url: URL, _ text: String) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @discardableResult
    private func fixture(_ path: String, _ name: String, command: String = "show",
                         platforms: [String]? = nil, built: Bool = true) throws -> URL {
        let source = root.appendingPathComponent(path)
        var manifest: [String: Any] = [
            "name": name, "title": "Demo", "author": "fixture", "version": "1.0.0",
            "commands": [command, "missing"].map { ["name": $0, "title": $0, "mode": "view"] }
        ]
        if let platforms { manifest["platforms"] = platforms }
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: manifest).write(to: source.appendingPathComponent("package.json"))
        if built { try write(source.appendingPathComponent("show.js"), "// " + path) }
        return source
    }

    func testFolderCopiesOnlyBuiltCommandsResourcesAndDependencies() throws {
        let source = try fixture("source", "demo")
        let kept = ["assets/icons/icon.png", "node_modules/demo/index.js"]
        let skipped = ["show.js.map", "node_modules/demo/index.js.map", "assets/icon.map", "src/show.tsx", "extra.js"]
        for path in kept + skipped { try write(source.appendingPathComponent(path), path) }
        let item = try RaycastPrebuiltImport.folder(source, into: output)
        XCTAssertEqual(item.name, "demo")
        XCTAssertEqual(item.commands, ["show"])
        let copy = output.appendingPathComponent("demo")
        XCTAssertTrue(fm.fileExists(atPath: copy.appendingPathComponent("package.json").path))
        for path in kept + ["show.js"] {
            XCTAssertEqual(try Data(contentsOf: copy.appendingPathComponent(path)),
                           try Data(contentsOf: source.appendingPathComponent(path)))
        }
        for path in skipped { XCTAssertFalse(fm.fileExists(atPath: copy.appendingPathComponent(path).path)) }
        try write(source.appendingPathComponent("show.js"), "changed")
        XCTAssertThrowsError(try RaycastPrebuiltImport.folder(source, into: output))
        XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("show.js"), encoding: .utf8), "// source")
    }

    func testChannelsPreferFirstValidManifestAndPreserveExistingFolders() throws {
        let first = "raycast/extensions/"
        let second = "raycast-x/extensions/"
        try fixture(first + "a", "demo", platforms: ["macOS"])
        try fixture(second + "b", "demo")
        try fixture(first + "c", "fallback", built: false)
        try fixture(second + "d", "fallback")
        try fixture(first + ".hidden", "hidden")
        try fixture(first + "windows", "windows", platforms: ["Windows"])
        try fixture(first + "empty", "empty", built: false)
        try fixture(first + "existing", "existing")
        try write(root.appendingPathComponent(first + "invalid/package.json"), "{")
        let sentinel = output.appendingPathComponent("existing/show.js")
        try write(sentinel, "original")
        let items = try RaycastPrebuiltImport.raycast(config: root, into: output)
        XCTAssertEqual(items.map(\.name).sorted(), ["demo", "fallback"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: output.path).sorted(), ["demo", "existing", "fallback"])
        for (name, path) in [("demo", first + "a"), ("fallback", second + "d")] {
            XCTAssertEqual(try String(contentsOf: output.appendingPathComponent(name + "/show.js"), encoding: .utf8),
                           "// " + path)
        }
        XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "original")
    }

    func testRejectsTraversalAndLinkedEntryWithoutPublishing() throws {
        let outside = root.appendingPathComponent("outside.js")
        try write(outside, "outside")
        let traversal = try fixture("bad-name", "../escape")
        let command = try fixture("bad-command", "command", command: "../outside", built: false)
        let link = try fixture("linked", "linked", built: false)
        try fm.createSymbolicLink(at: link.appendingPathComponent("show.js"), withDestinationURL: outside)
        for source in [traversal, command, link] {
            XCTAssertThrowsError(try RaycastPrebuiltImport.folder(source, into: output))
        }
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("escape").path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: output.path), [])
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "outside")
    }

    func testRejectsSpecialFilesAndOversizedBundles() throws {
        let outside = root.appendingPathComponent("outside")
        try write(outside, "fixture")
        _ = try PrebuiltDirectory(url: output)
        for kind in ["hard", "fifo", "oversized"] {
            let source = try fixture(kind, kind)
            let file = source.appendingPathComponent("assets/payload")
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            switch kind {
            case "hard": try fm.linkItem(at: outside, to: file)
            case "fifo": XCTAssertEqual(mkfifo(file.path, 0o600), 0)
            default:
                try Data().write(to: file)
                let handle = try FileHandle(forWritingTo: file)
                try handle.truncate(atOffset: 65 << 20)
                try handle.close()
            }
            XCTAssertThrowsError(try RaycastPrebuiltImport.folder(source, into: output))
            XCTAssertTrue(try fm.contentsOfDirectory(atPath: output.path).isEmpty)
        }
    }
}
