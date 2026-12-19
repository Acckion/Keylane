import Foundation
import XCTest

@testable import KeylaneCore

final class EnvironmentContractFixtureTests: XCTestCase {
  func testActualViewAndMenuSessionIdentityAndAssets() throws {
    let env = ProcessInfo.processInfo.environment
    guard let bundle = env["ENV_BUNDLE"], let helper = env["ENV_HELPER"] else {
      throw XCTSkip("synthetic fixture required")
    }
    let source = try String(contentsOfFile: bundle, encoding: .utf8)
    let identity = [
      "ownerOrAuthorName": "synthetic-owner", "extensionName": "synthetic-extension",
      "entryPointName": "synthetic-command", "appearance": "dark", "textSize": "large",
      "raycastVersion": "1.2.3",
    ]
    for mode in [RaycastExtensionManifest.Mode.view, .menuBar] {
      for withAssets in [false, true] {
        let mailbox = MacOSReviewedViewSession.Mailbox()
        var launch = StoreGuestLaunchContext(arguments: [
          "assets": withAssets ? "yes" : "no", "support": "no",
        ])
        launch.mode = mode
        launch.invocation = .init(type: .userInitiated, context: #"{"synthetic":7}"#)
        let caps: Set<String> = withAssets ? ["view.render", "files.assets.read"] : ["view.render"]
        let assets: [String: Data]? =
          withAssets ? ["/assets/fixture.txt": Data("synthetic asset".utf8)] : nil
        try MacOSReviewedViewSession.run(
          helper: URL(fileURLWithPath: helper), source: source, process: MacOSOwnedHelperProcess(),
          timeout: .seconds(5), capabilities: caps, assets: assets, launch: launch,
          identity: identity, mailbox: mailbox, isCurrent: { true },
          publish: { frame, revision in
            if mode == .view {
              XCTAssertEqual(frame.markdown, "env-ok")
            } else {
              XCTAssertEqual(frame.menu?.title, "env-ok")
            }
            XCTAssertTrue((frame.effects ?? []).isEmpty && (frame.dataRequests ?? []).isEmpty)
            XCTAssertTrue(mailbox.submit(.finish, revision: revision))
          })
      }
    }
  }
  func testViewAssetsWithoutGrantRejected() throws {
    let env = ProcessInfo.processInfo.environment
    guard let bundle = env["ENV_BUNDLE"], let helper = env["ENV_HELPER"] else {
      throw XCTSkip("synthetic fixture required")
    }
    let source = try String(contentsOfFile: bundle, encoding: .utf8)
    var launch = StoreGuestLaunchContext(arguments: ["assets": "yes", "support": "no"])
    launch.mode = .view
    XCTAssertThrowsError(
      try MacOSReviewedViewSession.run(
        helper: URL(fileURLWithPath: helper), source: source, process: MacOSOwnedHelperProcess(),
        timeout: .seconds(5), capabilities: ["view.render"],
        assets: ["/assets/fixture.txt": Data("synthetic asset".utf8)], launch: launch,
        mailbox: .init(), isCurrent: { true },
        publish: { _, _ in XCTFail("ungranted assets must not publish") }))
  }

}
