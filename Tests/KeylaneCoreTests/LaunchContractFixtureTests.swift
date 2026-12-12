import Darwin
import Foundation
import XCTest
import os

@testable import KeylaneCore

final class LaunchContractFixtureTests: XCTestCase {
  func testRealViewSessionArguments() throws {
    let e = ProcessInfo.processInfo.environment
    guard let path = e["LIFE_VIEW_BUNDLE"], let helper = e["LIFE_HELPER"] else {
      throw XCTSkip("synthetic fixture required")
    }
    let source = try String(contentsOfFile: path, encoding: .utf8)
    let mailbox = MacOSReviewedViewSession.Mailbox()
    var launch = StoreGuestLaunchContext(arguments: ["filter": "0", "empty": "", "unicode": "示例"])
    launch.mode = .view
    launch.invocation = .init(
      type: .userInitiated, context: #"{"number":7,"nested":{"x":true}}"#,
      fallbackText: "Synthetic Search")
    try MacOSReviewedViewSession.run(
      helper: URL(fileURLWithPath: helper), source: source, process: MacOSOwnedHelperProcess(),
      timeout: .seconds(5), capabilities: ["view.render"], launch: launch, mailbox: mailbox,
      isCurrent: { true },
      publish: { frame, revision in
        XCTAssertEqual(frame.markdown, "view-args-ok")
        XCTAssertTrue((frame.effects ?? []).isEmpty && (frame.dataRequests ?? []).isEmpty)
        XCTAssertTrue(mailbox.submit(.finish, revision: revision))
      })
  }
  @MainActor func testRevocationStopsOwnedHelperAndRejectsCommit() throws {
    let e = ProcessInfo.processInfo.environment
    guard let path = e["LIFE_WAIT_BUNDLE"], let helper = e["LIFE_HELPER"] else {
      throw XCTSkip("synthetic fixture required")
    }
    let source = try String(contentsOfFile: path, encoding: .utf8)
    let input = try JSONSerialization.data(withJSONObject: [
      "source": source, "arguments": [:], "invocation": ["type": "userInitiated"],
      "preferences": [:], "toast": false, "clipboard": false, "shortTimers": true,
    ])
    let lease = OSAllocatedUnfairLock(initialState: true)
    let started = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    let pidBox = OSAllocatedUnfairLock(initialState: pid_t(0))
    let outcome = OSAllocatedUnfairLock(initialState: false)
    let process = MacOSOwnedHelperProcess()
    let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
    let receipt = StoreRuntimeBridge.Receipt(
      provenance: .init(
        installation: installation, entry: "src/wait.js", projectDigest: "", runtimeDigest: ""),
      artifactDigest: "")
    let ticket = StoreGuestRunTicket(
      id: UUID(), profileID: UUID(), installation: installation, receipt: receipt,
      commandID: "fixture", capabilities: ["clipboard.write"], launchContext: .init(),
      macOSLease: lease, liveLease: { lease.withLock { $0 } })
    XCTAssertTrue(ticket.consumeForStart())
    DispatchQueue.global().async {
      do {
        _ = try process.run(
          helper: URL(fileURLWithPath: helper), input: input, timeout: .seconds(5),
          outputLimit: 192 * 1024,
          didStart: { pid in
            pidBox.withLock { $0 = pid }
            started.signal()
          })
      } catch { outcome.withLock { $0 = true } }
      finished.signal()
    }
    XCTAssertEqual(started.wait(timeout: .now() + 3), .success)
    lease.withLock { $0 = false }
    process.cancel()
    XCTAssertEqual(finished.wait(timeout: .now() + 4), .success)
    XCTAssertTrue(outcome.withLock { $0 })
    XCTAssertFalse(ticket.isCurrent())
    var effects = 0
    XCTAssertThrowsError(try ticket.commitMacOSEffects(["clipboard.write"]) { effects += 1 })
    XCTAssertEqual(effects, 0)
    let pid = pidBox.withLock { $0 }
    XCTAssertGreaterThan(pid, 0)
    XCTAssertEqual(kill(pid, 0), -1)
    XCTAssertEqual(errno, ESRCH)
  }
}
