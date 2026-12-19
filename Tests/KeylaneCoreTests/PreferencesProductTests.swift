import Foundation
import XCTest

@testable import KeylaneCore

final class PreferencesProductTests: XCTestCase {
  func testSyntheticScopesDefaultsRequiredAndTypedLaunch() throws {
    typealias M = RaycastExtensionManifest
    func field(_ text: String) throws -> M.Field {
      try JSONDecoder().decode(M.Field.self, from: Data(text.utf8))
    }
    let shared = try field(#"{"name":"same","type":"textfield","required":true}"#)
    let flag = try field(#"{"name":"flag","type":"checkbox","required":true,"default":false}"#)
    let choice = try field(
      #"{"name":"choice","type":"dropdown","default":"one","data":[{"title":"One","value":"one"},{"title":"Two","value":"two"}]}"#
    )
    let file = try field(#"{"name":"file","type":"file"}"#)
    let directory = try field(#"{"name":"dir","type":"directory"}"#)
    let app = try field(#"{"name":"app","type":"appPicker"}"#)
    let override = try field(
      #"{"name":"same","type":"textfield","required":true,"default":"command-default"}"#)
    let own = try field(#"{"name":"own","type":"textfield","default":"own-default"}"#)
    let a = M.Command(
      id: "fixture:a", name: "a", title: "A", description: nil, mode: .view, entry: "src/a.tsx",
      icon: nil, keywords: [], arguments: [], preferences: [override, own],
      disabledByDefault: false, backgroundIntervalSeconds: nil)
    let b = M.Command(
      id: "fixture:b", name: "b", title: "B", description: nil, mode: .noView, entry: "src/b.ts",
      icon: nil, keywords: [], arguments: [], preferences: [], disabledByDefault: false,
      backgroundIntervalSeconds: nil)
    let unset = try ["checkbox", "textfield", "dropdown", "password"].map { type in
      try field(#"{"name":"empty_\#(type)","type":"\#(type)","data":[{"title":"A","value":"a"}]}"#)
    }
    let manifest = M(
      author: "fixture", name: "synthetic", title: "Synthetic", description: nil, icon: nil,
      platforms: nil, preferences: [shared, flag, choice, file, directory, app] + unset, commands: [a, b])
    let trusted = RaycastStoreTrustedDescription(
      extensionID: "fixture", manifest: manifest, requiredCapabilities: ["preferences.read"])
    let first = try MacOSExtensionRunAdmission.launchContext(
      commandID: a.id, trusted: trusted, snapshot: .init())
    let firstJSON = try JSONEncoder().encode(first.macOSPreferences(includeSecrets: false))
    let firstValues = try XCTUnwrap(JSONSerialization.jsonObject(with: firstJSON) as? [String: Any])
    XCTAssertEqual(firstValues["empty_checkbox"] as? Bool, false)
    for key in ["file", "dir", "empty_textfield", "empty_dropdown"] {
      XCTAssertEqual(firstValues[key] as? String, "")
    }
    XCTAssertNil(firstValues["app"])
    XCTAssertNil(firstValues["empty_password"])
    guard case .text("")? = try first.macOSPreferences(includeSecrets: true)["empty_password"]
      else { return XCTFail("Unset secret must remain gated") }
    XCTAssertEqual(firstValues["same"] as? String, "command-default")
    XCTAssertEqual(firstValues["flag"] as? Bool, false)
    XCTAssertEqual(firstValues["choice"] as? String, "one")
    XCTAssertEqual(firstValues["own"] as? String, "own-default")
    XCTAssertThrowsError(
      try MacOSExtensionRunAdmission.launchContext(
        commandID: b.id, trusted: trusted, snapshot: .init()))
    let global = RaycastStorePreferenceKey(scope: .extensionWide, name: "same")
    let command = RaycastStorePreferenceKey(scope: .command(a.id), name: "same")
    let choiceKey = RaycastStorePreferenceKey(scope: .extensionWide, name: "choice")
    XCTAssertThrowsError(
      try MacOSExtensionRunAdmission.launchContext(
        commandID: b.id, trusted: trusted, snapshot: .init(values: [global: .string("  ")])))
    XCTAssertThrowsError(
      try MacOSExtensionRunAdmission.launchContext(
        commandID: b.id, trusted: trusted, snapshot: .init(values: [global: .bool(false)])))
    XCTAssertThrowsError(
      try MacOSExtensionRunAdmission.launchContext(
        commandID: a.id, trusted: trusted, snapshot: .init(values: [command: .string("  ")])))
    let fileKey = RaycastStorePreferenceKey(scope: .extensionWide, name: "file")
    let dirKey = RaycastStorePreferenceKey(scope: .extensionWide, name: "dir")
    let appKey = RaycastStorePreferenceKey(scope: .extensionWide, name: "app")
    let fakeApp = try JSONDecoder().decode(
      RaycastApplicationValue.self,
      from: Data(
        #"{"name":"Synthetic","path":"/private/tmp/Synthetic.app","bundleId":"example.synthetic"}"#
          .utf8))
    let saved = RaycastStorePreferenceSnapshot(values: [
      global: .string("global-value"), command: .string("command-value"), choiceKey: .string("two"),
      fileKey: .string("/private/tmp/synthetic-file"),
      dirKey: .string("/private/tmp/synthetic-dir"), appKey: .application(fakeApp),
    ])
    let av = try MacOSExtensionRunAdmission.launchContext(
      commandID: a.id, trusted: trusted, snapshot: saved
    ).macOSPreferences(includeSecrets: false)
    let bv = try MacOSExtensionRunAdmission.launchContext(
      commandID: b.id, trusted: trusted, snapshot: saved
    ).macOSPreferences(includeSecrets: false)
    let ad = try JSONEncoder().encode(av)
    let bd = try JSONEncoder().encode(bv)
    let aj = try XCTUnwrap(JSONSerialization.jsonObject(with: ad) as? [String: Any])
    let bj = try XCTUnwrap(JSONSerialization.jsonObject(with: bd) as? [String: Any])
    XCTAssertEqual(aj["same"] as? String, "command-value")
    XCTAssertEqual(bj["same"] as? String, "global-value")
    XCTAssertEqual(bj["choice"] as? String, "two")
    XCTAssertNil(bj["own"])
    XCTAssertEqual(bj["file"] as? String, "/private/tmp/synthetic-file")
    XCTAssertEqual(bj["dir"] as? String, "/private/tmp/synthetic-dir")
    XCTAssertEqual((bj["app"] as? [String: Any])?["path"] as? String, "/private/tmp/Synthetic.app")
    let secretField = try field(#"{"name":"same","type":"password","required":true}"#)
    let secretGlobal = M(
      author: "fixture", name: "synthetic", title: "Synthetic", description: nil, icon: nil,
      platforms: nil, preferences: [secretField], commands: [a])
    let secretTrusted = RaycastStoreTrustedDescription(
      extensionID: "fixture", manifest: secretGlobal, requiredCapabilities: ["preferences.read"])
    var secretSnapshot = RaycastStorePreferenceSnapshot(storedSecretKeys: [global])
    secretSnapshot.launchSecrets[global] = "synthetic-should-not-leak"
    let replaced = try MacOSExtensionRunAdmission.launchContext(
      commandID: a.id, trusted: secretTrusted, snapshot: secretSnapshot)
    XCTAssertNil(replaced.passwordValues["same"])
    XCTAssertEqual(
      try JSONSerialization.jsonObject(
        with: JSONEncoder().encode(replaced.macOSPreferences(includeSecrets: true)))
        as? [String: String], ["same": "command-default", "own": "own-default"])
    let secretCommand = M.Command(
      id: "fixture:s", name: "s", title: "S", description: nil, mode: .noView, entry: "src/s.ts",
      icon: nil, keywords: [], arguments: [], preferences: [secretField], disabledByDefault: false,
      backgroundIntervalSeconds: nil)
    let secretOverride = M(
      author: "fixture", name: "synthetic", title: "Synthetic", description: nil, icon: nil,
      platforms: nil, preferences: [shared], commands: [secretCommand])
    let secretOverrideTrusted = RaycastStoreTrustedDescription(
      extensionID: "fixture", manifest: secretOverride, requiredCapabilities: ["preferences.read"])
    let secretKey = RaycastStorePreferenceKey(scope: .command(secretCommand.id), name: "same")
    var onlyCommandSecret = RaycastStorePreferenceSnapshot(
      values: [global: .string("global-do-not-use")], storedSecretKeys: [secretKey])
    onlyCommandSecret.launchSecrets[secretKey] = "synthetic-command-secret"
    let resolvedSecret = try MacOSExtensionRunAdmission.launchContext(
      commandID: secretCommand.id, trusted: secretOverrideTrusted, snapshot: onlyCommandSecret)
    XCTAssertNil(resolvedSecret.ordinaryPreferences["same"])
    XCTAssertEqual(resolvedSecret.passwordValues["same"], "synthetic-command-secret")
    XCTAssertNil(try resolvedSecret.macOSPreferences(includeSecrets: false)["same"])
    if let path = ProcessInfo.processInfo.environment["PREFERENCES_PRODUCT_INPUT"] {
      let combined: [String: Any] = ["default": firstValues, "view": aj, "noView": bj]
      try JSONSerialization.data(withJSONObject: combined, options: [.sortedKeys]).write(
        to: URL(fileURLWithPath: path))
    }
  }
}
