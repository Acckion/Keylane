import Darwin
import os
import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSReviewedLinkTests: XCTestCase {
    func testApprovedLinkMetadataOnly() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        try Data([1]).write(to: root.appendingPathComponent("file"))
        for (child, target) in [("live", "file"), ("broken", "missing"), ("other", "file")] {
            try fm.createSymbolicLink(atPath: root.appendingPathComponent(child).path, withDestinationPath: target)
        }
        var state = MacOSReviewedFileSelection()
        let token = try XCTUnwrap(state.replace(field: "folder", picks: [root])?.first?.token)
        let alias = try XCTUnwrap(state.directoryAlias("/demo", token: token, linkNames: ["live", "broken"], authorized: { true }))
        let lease = OSAllocatedUnfairLock(initialState: true)
        let revocable = try XCTUnwrap(state.directoryAlias("/demo", token: token, linkNames: ["live"],
                                                           authorized: { lease.withLock { $0 } }))
        XCTAssertNotNil(revocable.loadLinks())
        lease.withLock { $0 = false }
        XCTAssertNil(revocable.loadLinks())
        let snapshot = try XCTUnwrap(alias.loadLinks())
        XCTAssertEqual(Set(snapshot.keys), ["/demo/live", "/demo/broken"])
        for (key, size) in [("/demo/live", 4.0), ("/demo/broken", 7.0)] {
            let metadata = try XCTUnwrap(snapshot[key])
            XCTAssertEqual(Set(metadata.keys), ["size", "mode", "uid", "gid", "atimeMs", "mtimeMs", "ctimeMs", "birthtimeMs"])
            XCTAssertEqual(metadata["size"], size)
            XCTAssertEqual(mode_t(try XCTUnwrap(metadata["mode"])) & S_IFMT, S_IFLNK)
        }
        for bad in ["file", "missing"] {
            let mixed = try XCTUnwrap(state.directoryAlias("/demo", token: token, linkNames: ["live", bad], authorized: { true }))
            XCTAssertNil(mixed.loadLinks())
        }
        try fm.removeItem(at: root.appendingPathComponent("broken"))
        XCTAssertNil(alias.loadLinks())
        XCTAssertEqual(snapshot.count, 2)
        state.retire()
        XCTAssertNil(state.directoryAlias("/demo", token: token, linkNames: ["live"], authorized: { true }))
    }

    func testLinkComponentsAndPinnedDirectory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("folder")
        let moved = root.appendingPathComponent("moved")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createSymbolicLink(atPath: folder.appendingPathComponent("x").path, withDestinationPath: "missing")
        var state = MacOSReviewedFileSelection()
        let token = try XCTUnwrap(state.replace(field: "folder", picks: [folder])?.first?.token)
        for names in [[""], ["."], [".."], ["a/b"], ["a\\b"], ["x\n"], ["a\u{0}b"], ["x", "x"],
                      [String(repeating: "x", count: 1023)], (0...16).map({ String($0) })] {
            XCTAssertNil(state.directoryAlias("/a", token: token, linkNames: names, authorized: { true }))
        }
        let empty = try XCTUnwrap(state.directoryAlias("/a", token: token))
        let alias = try XCTUnwrap(state.directoryAlias("/a", token: token, linkNames: ["x"], authorized: { true }))
        XCTAssertFalse(empty.hasLinks)
        XCTAssertTrue(alias.hasLinks)
        XCTAssertNotNil(alias.loadLinks())
        try fm.moveItem(at: folder, to: moved)
        XCTAssertEqual(empty.loadLinks(), [:])
        try fm.createSymbolicLink(at: folder, withDestinationURL: moved)
        XCTAssertNil(alias.loadLinks())
        try fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try fm.createSymbolicLink(atPath: folder.appendingPathComponent("x").path, withDestinationPath: "missing")
        XCTAssertNil(alias.loadLinks())
    }

    func testLinkViewSession() throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["KEYLANE_LINK_BUNDLE"], let helper = env["KEYLANE_SOCKET_HELPER"] else {
            throw XCTSkip("Build the synthetic local-node-links.mjs view and supply the run helper")
        }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        try Data([42]).write(to: folder.appendingPathComponent("private"))
        for name in ["live", "dangling", "hidden"] {
            try fm.createSymbolicLink(atPath: folder.appendingPathComponent(name).path,
                                      withDestinationPath: name == "dangling" ? "absent" : "private")
        }
        var state = MacOSReviewedFileSelection()
        let token = try XCTUnwrap(state.replace(field: "fixture", picks: [folder])?.first?.token)
        let alias = try XCTUnwrap(state.directoryAlias("/project", token: token, linkNames: ["live", "dangling"], authorized: { true }))
        let source = try String(contentsOfFile: bundle, encoding: .utf8)
        func exercise(_ grants: Set<String>, current: Bool = true) throws {
            let mailbox = MacOSReviewedViewSession.Mailbox()
            var launch = StoreGuestLaunchContext()
            launch.mode = .view
            try MacOSReviewedViewSession.run(helper: URL(fileURLWithPath: helper), source: source,
                process: MacOSOwnedHelperProcess(), timeout: .seconds(6), capabilities: grants,
                launch: launch, directoryAliases: [alias], mailbox: mailbox, isCurrent: { current },
                publish: { frame, revision in
                    if frame.markdown != "pending" {
                        XCTAssertEqual(frame.markdown, "ok")
                        XCTAssertTrue(mailbox.submit(.finish, revision: revision))
                    }
                })
        }
        let grants: Set<String> = ["view.render", "files.select", "files.selection.read"]
        XCTAssertThrowsError(try exercise(grants.subtracting(["files.select"])))
        XCTAssertThrowsError(try exercise(grants.subtracting(["files.selection.read"])))
        XCTAssertThrowsError(try exercise(grants, current: false))
        try exercise(grants)
    }
}
