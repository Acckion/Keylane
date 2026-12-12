import Foundation
import XCTest
import os

@testable import KeylaneCore

final class CopyActionSessionFixtureTests: XCTestCase {
    func testSyntheticBrokerRoundTrips() throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["COPY_BUNDLE"], let helper = env["COPY_HELPER"] else {
            throw XCTSkip("fixture required")
        }
        let source = try String(contentsOfFile: bundle, encoding: .utf8)
        for (mode, outcome) in [
            ("action", "success"), ("action", "error"), ("action", "checked-error"), ("direct", "success"),
            ("wrapped", "blocked"), ("action", "denied"),
        ] {
            let broker = MacOSReviewedDataBroker(transport: nil, authorized: { false })
            defer { broker.stop() }
            let mailbox = MacOSReviewedViewSession.Mailbox()
            let frames = OSAllocatedUnfairLock(initialState: [MacOSReviewedViewSession.Detail]())
            var launch = StoreGuestLaunchContext(arguments: ["mode": mode])
            launch.mode = .view
            let caps: Set<String> = outcome == "denied" ? ["view.render"] : ["view.render", "clipboard.write"]
            try MacOSReviewedViewSession.run(
                helper: URL(fileURLWithPath: helper), source: source, process: MacOSOwnedHelperProcess(),
                timeout: .seconds(5), capabilities: caps, launch: launch, broker: broker, mailbox: mailbox,
                isCurrent: { true },
                publish: { detail, revision in
                    frames.withLock { $0.append(detail) }
                    if revision == 0 {
                        let action = try XCTUnwrap(detail.actions.first)
                        XCTAssertEqual(action.copyAction == true, mode == "action")
                        XCTAssertTrue(mailbox.submit(.action(.action(action.id)), revision: revision))
                    } else if let requests = detail.dataRequests, !requests.isEmpty {
                        XCTAssertEqual(detail.allowsCopyAction, mode == "action")
                        let allowed = detail.allowsCopyAction
                        try broker.accept(
                            requests,
                            interaction: { request -> (@Sendable () async -> MacOSReviewedDataBroker.Reply)? in
                                if case .operation(let operation)? = MacOSReviewedDesktopAction.Interaction(
                                    method: request.method, payload: request.url),
                                    operation.copyAction == true && !allowed
                                {
                                    return nil
                                }
                                return {
                                    if outcome == "error" {
                                        return MacOSReviewedDataBroker.Reply(id: request.id, error: "unavailable")
                                    }
                                    if outcome == "checked-error" {
                                        return MacOSReviewedDataBroker.Reply(
                                            id: request.id, status: 200, headers: [:], body: Data("{}".utf8),
                                            url: "desktop", publication: { false })
                                    }
                                    return MacOSReviewedDataBroker.Reply(
                                        id: request.id, status: 200, headers: [:],
                                        body: Data(#"{"receipt":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}"#.utf8),
                                        url: "desktop")
                                }
                            })
                    } else {
                        XCTAssertTrue(mailbox.submit(.finish, revision: revision))
                    }
                })
            let f = frames.withLock { $0 }
            let expected = mode == "action" && outcome == "success"
            XCTAssertEqual(f.last?.copyActionReceipt != nil, expected, "\(mode):\(outcome)")
            XCTAssertEqual(f.last?.markdown, outcome == "success" ? "callback 1" : "callback 0")
            if outcome != "denied" { XCTAssertFalse(f.last?.allowsCopyAction ?? true) }
        }
    }
}
