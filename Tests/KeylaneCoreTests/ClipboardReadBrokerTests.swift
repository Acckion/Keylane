import Foundation
import XCTest
import os

@testable import KeylaneCore

final class ClipboardReadBrokerTests: XCTestCase {
  func testSyntheticSessionMockAndRetirement() throws {
    let env = ProcessInfo.processInfo.environment
    guard let bundle = env["CLIPBOARD_READ_BUNDLE"], let helper = env["CLIPBOARD_READ_HELPER"]
    else { throw XCTSkip("synthetic helper fixture required") }
    let source = try String(contentsOfFile: bundle, encoding: .utf8)
    for title in ["Read", "History", "Clear"] {
      for outcome in ["success", "revoked"] {
        let broker = MacOSReviewedDataBroker(transport: nil, authorized: { false })
        defer { broker.stop() }
        let mailbox = MacOSReviewedViewSession.Mailbox()
        let alive = OSAllocatedUnfairLock(initialState: true)
        let frames = OSAllocatedUnfairLock(initialState: [MacOSReviewedViewSession.Detail]())
        let hits = OSAllocatedUnfairLock(initialState: 0)
        var launch = StoreGuestLaunchContext()
        launch.mode = .view
        let caps: Set<String> = [
          "view.render", "clipboard.read", "clipboard.history.read", "clipboard.clear",
        ]
        do {
          try MacOSReviewedViewSession.run(
            helper: URL(fileURLWithPath: helper), source: source,
            process: MacOSOwnedHelperProcess(), timeout: .seconds(5), capabilities: caps,
            launch: launch, broker: broker, mailbox: mailbox, isCurrent: { alive.withLock { $0 } },
            publish: { detail, revision in
              frames.withLock { $0.append(detail) }
              if revision == 0 {
                let action = try XCTUnwrap(detail.actions.first { $0.title == title })
                XCTAssertTrue(mailbox.submit(.action(.action(action.id)), revision: revision))
              } else if let requests = detail.dataRequests, !requests.isEmpty {
                XCTAssertTrue(detail.allowsDesktopAction)
                try broker.accept(
                  requests,
                  interaction: { request in
                    guard
                      let parsed = MacOSReviewedDesktopAction.Interaction(
                        method: request.method, payload: request.url),
                      caps.contains(parsed.capability)
                    else { return nil }
                    return {
                      hits.withLock { $0 += 1 }
                      if outcome == "revoked" { alive.withLock { $0 = false } }
                      let payload = title == "History" ? #"{"text":"old"}"# : "{}"
                      return .init(
                        id: request.id, status: 200, headers: [:], body: Data(payload.utf8),
                        url: "desktop")
                    }
                  },
                  desktop: { request in
                    guard request.method == "clipboard", caps.contains("clipboard.read") else {
                      return .init(id: request.id, error: "denied")
                    }
                    hits.withLock { $0 += 1 }
                    if outcome == "revoked" { alive.withLock { $0 = false } }
                    return .init(
                      id: request.id, status: 200, headers: [:],
                      body: Data(#"{"text":"synthetic"}"#.utf8), url: "desktop")
                  })
              } else {
                XCTAssertTrue(mailbox.submit(.finish, revision: revision))
              }
            })
          if outcome == "revoked" { XCTFail("retired session must stop") }
        } catch {
          guard outcome == "revoked", let failure = error as? MacOSReviewedViewSession.Failure,
            case .retired = failure
          else { throw error }
        }
        XCTAssertEqual(hits.withLock { $0 }, 1)
        let result = frames.withLock { $0.last?.markdown }
        if outcome == "success" {
          XCTAssertTrue(result?.contains(#""ok":true"#) == true, "\(title): \(result ?? "nil")")
        } else {
          XCTAssertEqual(result, "idle")
        }
      }
    }
  }
  func testSyntheticTicketAuthorizationAndRetirement() {
    let current = OSAllocatedUnfairLock(initialState: true)
    let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
    let receipt = StoreRuntimeBridge.Receipt(
      provenance: .init(
        installation: installation, entry: "synthetic.js", projectDigest: "", runtimeDigest: ""),
      artifactDigest: "")
    let ticket = StoreGuestRunTicket(
      id: UUID(), profileID: UUID(), installation: installation, receipt: receipt,
      commandID: "fixture", capabilities: ["clipboard.read", "clipboard.clear"],
      launchContext: .init(), liveLease: { current.withLock { $0 } })
    XCTAssertFalse(ticket.allowsEffect("clipboard.read"))
    XCTAssertTrue(ticket.consumeForStart())
    XCTAssertTrue(ticket.allowsEffect("clipboard.read"))
    XCTAssertTrue(ticket.allowsEffect("clipboard.clear"))
    XCTAssertFalse(ticket.allowsEffect("clipboard.history.read"))
    XCTAssertFalse(ticket.allowsEffect("clipboard.text.read"))
    current.withLock { $0 = false }
    XCTAssertFalse(ticket.isCurrent())
    XCTAssertFalse(ticket.allowsEffect("clipboard.read"))
    XCTAssertFalse(ticket.allowsEffect("clipboard.clear"))
  }
  func testInteractionCapabilityAndOffsets() {
    typealias I = MacOSReviewedDesktopAction.Interaction
    XCTAssertEqual(I(method: "query", payload: "clipboard")?.capability, "clipboard.read")
    XCTAssertEqual(I(method: "query", payload: "clipboardText")?.capability, "clipboard.text.read")
    for n in 1...5 {
      XCTAssertEqual(
        I(method: "clipboardHistory", payload: String(n))?.capability, "clipboard.history.read")
    }
    for bad in ["0", "6", "-1", "01", "x"] {
      XCTAssertNil(I(method: "clipboardHistory", payload: bad))
    }
    XCTAssertEqual(
      I(method: "operation", payload: #"{"kind":"clear"}"#)?.capability, "clipboard.clear")
    XCTAssertNil(I(method: "operation", payload: #"{"kind":"clear","text":"not allowed"}"#))
  }
}
