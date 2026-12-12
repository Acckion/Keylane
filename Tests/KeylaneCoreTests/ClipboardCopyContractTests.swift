import Foundation
import XCTest
import os

@testable import KeylaneCore

final class ClipboardCopyContractTests: XCTestCase {
  func testViewCopyThroughSessionAndMockBroker() throws {
    let env = ProcessInfo.processInfo.environment
    guard let bundle = env["COPY_VIEW_BUNDLE"], let helper = env["COPY_HELPER"] else {
      throw XCTSkip("synthetic fixture required")
    }
    let source = try String(contentsOfFile: bundle, encoding: .utf8)
    for (kind, grant, reply) in [
      ("string", true, true), ("number", true, true), ("object", true, true),
      ("concealed", true, true), ("html", true, true), ("file", true, true),
      ("string", true, false), ("string", false, false),
    ] {
      let mailbox = MacOSReviewedViewSession.Mailbox()
      let frames = OSAllocatedUnfairLock(initialState: [MacOSReviewedViewSession.Detail]())
      let broker = MacOSReviewedDataBroker(transport: nil, authorized: { false })
      defer { broker.stop() }
      var launch = StoreGuestLaunchContext(arguments: ["kind": kind])
      launch.mode = .view
      try MacOSReviewedViewSession.run(
        helper: URL(fileURLWithPath: helper), source: source, process: MacOSOwnedHelperProcess(),
        timeout: .seconds(5),
        capabilities: grant ? ["view.render", "clipboard.write"] : ["view.render"], launch: launch,
        broker: broker, mailbox: mailbox, isCurrent: { true },
        publish: { frame, revision in
          frames.withLock { $0.append(frame) }
          XCTAssertTrue((frame.effects ?? []).isEmpty)
          if revision == 0 {
            XCTAssertTrue(
              mailbox.submit(
                .action(.action(try XCTUnwrap(frame.actions.first?.id))), revision: revision))
            return
          }
          if let requests = frame.dataRequests, !requests.isEmpty {
            XCTAssertTrue(grant)
            XCTAssertTrue(frame.allowsDesktopAction)
            XCTAssertEqual(requests.count, 1)
            let request = requests[0]
            let interaction = try XCTUnwrap(
              MacOSReviewedDesktopAction.Interaction(method: request.method, payload: request.url))
            guard case .operation(let operation) = interaction else {
              return XCTFail("expected copy")
            }
            XCTAssertEqual(operation.kind, .copy)
            XCTAssertNil(operation.copyAction)
            if kind == "number" { XCTAssertEqual(operation.text, "123") }
            if kind == "concealed" { XCTAssertEqual(operation.concealed, true) }
            if kind == "file" {
              XCTAssertTrue(MacOSReviewedFileSelection.isToken(try XCTUnwrap(operation.target)))
            }
            try broker.accept(
              requests,
              interaction: { req in
                {
                  reply
                    ? .init(
                      id: req.id, status: 200, headers: [:], body: Data("{}".utf8), url: "desktop")
                    : .init(id: req.id, error: "unavailable")
                }
              })
          } else {
            XCTAssertTrue(mailbox.submit(.finish, revision: revision))
          }
        })
      let all = frames.withLock { $0 }
      XCTAssertEqual(all.last?.markdown, grant && reply ? "ok" : "error")
      XCTAssertNil(all.last?.copyActionReceipt)
    }
    XCTAssertNil(
      MacOSReviewedDesktopAction.Interaction(
        method: "operation", payload: #"{"kind":"copy","target":"/tmp/not-authorized"}"#))
  }
}
