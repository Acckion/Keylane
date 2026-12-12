import Foundation
import XCTest
import os

@testable import KeylaneCore

final class ListItemDetailFixtureTests: XCTestCase {
    func testSelectionAndSafeLinkGate() throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["LIST_DETAIL_BUNDLE"], let helper = env["LIST_DETAIL_HELPER"] else {
            throw XCTSkip("synthetic fixture required")
        }
        let source = try String(contentsOfFile: bundle, encoding: .utf8)
        for mode in ["shown", "hidden"] {
            let mailbox = MacOSReviewedViewSession.Mailbox()
            let frames = OSAllocatedUnfairLock(initialState: [MacOSReviewedViewSession.Detail]())
            var launch = StoreGuestLaunchContext(arguments: ["mode": mode])
            launch.mode = .view
            try MacOSReviewedViewSession.run(
                helper: URL(fileURLWithPath: helper), source: source, process: MacOSOwnedHelperProcess(),
                timeout: .seconds(5), capabilities: ["view.render"], launch: launch, mailbox: mailbox,
                isCurrent: { true },
                publish: { frame, revision in
                    frames.withLock { $0.append(frame) }
                    let list = try XCTUnwrap(frame.list)
                    XCTAssertTrue(list.valid)
                    switch revision {
                    case 0, 1, 2, 3:
                        let next = ["b", "c", "d", "a"][revision]
                        let e = MacOSReviewedViewSession.Event.listSelect(next)
                        XCTAssertTrue(e.allowed(in: frame))
                        XCTAssertFalse(MacOSReviewedViewSession.Event.listSelect("unknown").allowed(in: frame))
                        XCTAssertTrue(mailbox.submit(.action(e), revision: revision))
                    default: XCTAssertTrue(mailbox.submit(.finish, revision: revision))
                    }
                })
            let result = frames.withLock { $0 }
            XCTAssertEqual(result.count, 5)
            XCTAssertEqual(result.map { $0.list?.selectedID }, ["a", "b", "c", "d", "a"])
            if mode == "shown" {
                XCTAssertEqual(result.map { $0.list?.detail?.markdown }, ["# Alpha", "# Beta", nil, "", "# Alpha"])
                XCTAssertEqual(result[1].list?.detail?.isLoading, true)
                XCTAssertEqual(result[3].list?.detail?.isLoading, true)
                XCTAssertEqual(result[3].list?.detail?.metadata.first?.title, "Only metadata")
                XCTAssertEqual(result[0].list?.detail?.metadata.map(\.title), ["Name", "Web", "Bad"])
                let rows = try XCTUnwrap(result[0].list?.detail?.metadata)
                XCTAssertNotNil(MacOSReviewedViewSession.ArtworkAccess.webLink(try XCTUnwrap(rows[1].target)))
                XCTAssertNil(MacOSReviewedViewSession.ArtworkAccess.webLink(try XCTUnwrap(rows[2].target)))
            } else {
                XCTAssertTrue(result.allSatisfy { $0.list?.detail == nil })
            }
            XCTAssertTrue(result.allSatisfy { ($0.effects ?? []).isEmpty && ($0.dataRequests ?? []).isEmpty })
        }
        for target in [
            "javascript:alert(1)", "https://user:pass@example.com", "https://example.com/\nfoo",
            "file:///tmp/synthetic",
        ] { XCTAssertNil(MacOSReviewedViewSession.ArtworkAccess.webLink(target)) }
    }
}
