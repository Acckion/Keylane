#if KEYLANE_LOCAL_STORE_TEST
import XCTest
@testable import KeylaneCore

final class LocalTrialPreferencesTests: XCTestCase {
    private func selected(_ fields: String, commandFields: String = "", mode: String = "view") throws
        -> (RaycastExtensionManifest, MacOSReviewedRaycastCommand.Entry) {
        let source = try RaycastStoreSource(slug: "trial-prefs",
            catalog: .init(revision: String(repeating: "b", count: 40), slugs: ["trial-prefs"]))
        let data = Data("""
        {"name":"trial-prefs","title":"Trial","author":"sample","platforms":["macOS"],
         "preferences":[\(fields)],"commands":[{"name":"run","title":"Run","mode":"\(mode)",
         "preferences":[\(commandFields)],"capabilities":["clipboard.write","network","preferences.open"]}]}
        """.utf8)
        let manifest = try MacOSReviewedRaycastCommand.manifest(data: data, files: ["src/run.ts"],
                                                                 source: source, apiVersion: "1.104.25")
        let entries = try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: "1.104.25", manifest: manifest)
        return (manifest, try XCTUnwrap(entries.first))
    }

    func testScopedSnapshotAndExactGrants() throws {
        let choice = #"{"name":"build","type":"dropdown","default":"a","data":[{"title":"A","value":"a"},{"title":"B","value":"b"}]}"#
        let toggle = #"{"name":"newWindow","type":"checkbox","required":true}"#
        for mode in ["view", "no-view"] {
            let (manifest, entry) = try selected(choice, commandFields: toggle, mode: mode)
            let id = entry.commandID
            let grants: Set<String> = mode == "view" ? ["view.render", "preferences.read", "desktop.applications.read", "desktop.applications.launch", "navigation.close", "cache.write", "oauth.authorize", "storage.request", "files.assets.read", "runtime.short-timers", "command.launch", "feedback.toast", "clipboard.write", "clipboard.read", "clipboard.paste"] : ["preferences.read", "navigation.close", "files.support.write", "oauth.authorize", "storage.request", "files.assets.read", "runtime.short-timers", "command.launch", "feedback.toast", "clipboard.write", "clipboard.read", "clipboard.paste"]
            XCTAssertEqual(entry.capabilities, grants)
            XCTAssertFalse(entry.promptsForLocalText)
            func trusted(_ permissions: Set<String>) -> RaycastStoreTrustedDescription {
                .init(extensionID: manifest.name, manifest: manifest, requiredCapabilities: permissions,
                      localArguments: [id: entry])
            }
            XCTAssertTrue(MacOSExtensionRunAdmission.supports(commandID: id, trusted: trusted(grants)))
            let previous = grants.subtracting(MacOSReviewedRaycastCommand.trialRuntimeGrants(entry.mode))
            XCTAssertTrue(MacOSExtensionRunAdmission.supports(commandID: id, trusted: trusted(previous)))
            let legacy = previous.subtracting(["oauth.authorize", "storage.request"])
            XCTAssertTrue(MacOSExtensionRunAdmission.supports(commandID: id, trusted: trusted(legacy)))
            for wrong in [grants.subtracting(["storage.request"]), grants.subtracting(["preferences.read"]), grants.union(["preferences.open"]),
                          grants.union(["files.select"]), grants.union(["clipboard.history.read"]), grants.subtracting(["clipboard.write"])] {
                XCTAssertFalse(MacOSExtensionRunAdmission.supports(commandID: id, trusted: trusted(wrong)))
            }
            func launch(_ snapshot: RaycastStorePreferenceSnapshot) throws -> StoreGuestLaunchContext {
                try MacOSExtensionRunAdmission.launchContext(commandID: id, trusted: trusted(grants), snapshot: snapshot)
            }
            let key = RaycastStorePreferenceKey(scope: .command(id), name: "newWindow")
            XCTAssertThrowsError(try launch(.init(values: [.init(scope: .command("other"), name: "newWindow"): .bool(true)])))
            let original = try launch(.init(values: [key: .bool(false)]))
            guard case .text("a")? = original.ordinaryPreferences["build"] else { return XCTFail("missing default") }
            let updated = try launch(.init(values: [key: .bool(true), .init(scope: .extensionWide, name: "build"): .string("b")]))
            guard case .text("b")? = updated.ordinaryPreferences["build"],
                  case .toggle(true)? = updated.ordinaryPreferences["newWindow"] else { return XCTFail("stale preferences") }
            XCTAssertTrue(updated.passwordValues.isEmpty)
        }
    }

    func testApplicationHintWireShapeAndGrantBoundary() throws {
        let direct = #"{"name":"editor","type":"appPicker","default":"/Synthetic/Mock Editor.app"}"#
        let keyed = #"{"name":"editor","type":"appPicker","default":{"macOS":"/Synthetic/Mock Editor.app"}}"#
        var records: [String: Any] = [:]
        for mode in ["view", "no-view"] {
            let (manifest, entry) = try selected(mode == "view" ? direct : keyed, mode: mode)
            func payload(_ grants: Set<String>, _ snapshot: RaycastStorePreferenceSnapshot = .init()) throws -> [String: Any] {
                let context = try MacOSExtensionRunAdmission.launchContext(commandID: entry.commandID,
                    trusted: .init(extensionID: manifest.name, manifest: manifest,
                                   requiredCapabilities: grants, localArguments: [entry.commandID: entry]),
                    snapshot: snapshot)
                let data = try JSONEncoder().encode(context.macOSPreferences(includeSecrets: false))
                return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            }
            for missing in ["preferences.read", "preferences.selection.read"] {
                XCTAssertNil(try payload(entry.capabilities.subtracting([missing]))["editor"])
            }
            let values = try payload(entry.capabilities)
            let app = try XCTUnwrap(values["editor"] as? [String: Any])
            XCTAssertEqual(Set(app.keys), ["name", "path", "bundleId"])
            XCTAssertTrue(app["bundleId"] is NSNull)
            XCTAssertEqual(app["path"] as? String, "/Synthetic/Mock Editor.app")
            XCTAssertEqual(app["name"] as? String, "Mock Editor")
            records[mode] = values
            let key = RaycastStorePreferenceKey(scope: .extensionWide, name: "editor")
            let picked = try XCTUnwrap(RaycastApplicationValue(
                indexedURL: URL(fileURLWithPath: "/Synthetic/Picked.app", isDirectory: false),
                localizedName: "Local", bundleId: "example.picked"))
            let saved = try payload(entry.capabilities, .init(values: [key: .application(picked)]))
            let actual = try XCTUnwrap(saved["editor"] as? [String: String])
            XCTAssertEqual(actual, ["name": "Picked", "localizedName": "Local",
                                    "path": "/Synthetic/Picked.app", "bundleId": "example.picked"])
        }
        if let path = ProcessInfo.processInfo.environment["PREFERENCE_HINT_OUTPUT"] {
            try JSONSerialization.data(withJSONObject: records).write(to: URL(fileURLWithPath: path))
        }
    }

    func testOptionalApplicationHintIsNotAStoredSelection() throws {
        for mode in ["view", "no-view"] {
            let field = #"{"name":"editor","type":"appPicker","default":{"macOS":"/Synthetic/Mock Editor.app"}}"#
            let (manifest, entry) = try selected(field, mode: mode)
            let id = entry.commandID
            func launch(_ permissions: Set<String>, _ snapshot: RaycastStorePreferenceSnapshot) throws -> StoreGuestLaunchContext {
                try MacOSExtensionRunAdmission.launchContext(commandID: id,
                    trusted: .init(extensionID: manifest.name, manifest: manifest,
                        requiredCapabilities: permissions, localArguments: [id: entry]), snapshot: snapshot)
            }
            let empty = RaycastStorePreferenceSnapshot(values: [:])
            guard case .application(let hint)? = try launch(entry.capabilities, empty).ordinaryPreferences["editor"]
                else { return XCTFail("Missing application hint") }
            XCTAssertEqual(hint.path, "/Synthetic/Mock Editor.app")
            XCTAssertEqual(hint.name, "Mock Editor")
            XCTAssertNil(hint.bundleId)
            let schema = try RaycastStorePreferenceSchema(manifest: manifest, commandID: id)
            XCTAssertNil(schema.value(for: try XCTUnwrap(schema.entries.first), snapshot: empty))
            let picked = try XCTUnwrap(RaycastApplicationValue(indexedURL: URL(fileURLWithPath: "/Synthetic/Picked.app"),
                                                              localizedName: nil, bundleId: "example.picked"))
            let key = RaycastStorePreferenceKey(scope: .extensionWide, name: "editor")
            guard case .application(let actual)? = try launch(entry.capabilities, .init(values: [key: .application(picked)])).ordinaryPreferences["editor"]
                else { return XCTFail("Missing typed selection") }
            XCTAssertEqual(actual, picked)
        }
    }

    func testTextAndExplicitApplicationSelection() throws {
        let text = #"{"name":"color","type":"textfield","default":""}"#
        let picker = #"{"name":"terminal","type":"appPicker","default":{"macOS":"example.fake","Windows":"Fake"}}"#
        let app = try XCTUnwrap(RaycastApplicationValue(indexedURL: URL(fileURLWithPath: "/Synthetic/Mock.app"),
                                                        localizedName: nil, bundleId: "example.mock"))
        for mode in ["view", "no-view"] {
            let ordinary: Set<String> = mode == "view" ? ["view.render", "preferences.read", "desktop.applications.read", "desktop.applications.launch", "navigation.close", "cache.write", "oauth.authorize", "storage.request", "files.assets.read", "runtime.short-timers", "command.launch", "feedback.toast", "clipboard.write", "clipboard.read", "clipboard.paste"] : ["preferences.read", "navigation.close", "files.support.write", "oauth.authorize", "storage.request", "files.assets.read", "runtime.short-timers", "command.launch", "feedback.toast", "clipboard.write", "clipboard.read", "clipboard.paste"]
            XCTAssertEqual(try selected(text, mode: mode).1.capabilities, ordinary)
            let (manifest, entry) = try selected(text + "," + picker, mode: mode)
            let id = entry.commandID
            let grants = ordinary.union(["preferences.selection.read"])
            XCTAssertEqual(entry.capabilities, grants)
            func trusted(_ permissions: Set<String>) -> RaycastStoreTrustedDescription {
                .init(extensionID: manifest.name, manifest: manifest, requiredCapabilities: permissions,
                      localArguments: [id: entry])
            }
            XCTAssertTrue(MacOSExtensionRunAdmission.supports(commandID: id, trusted: trusted(grants)))
            for wrong in [ordinary, grants.union(["files.select"]), grants.union(["data.sqlite.selection.read"])] {
                XCTAssertFalse(MacOSExtensionRunAdmission.supports(commandID: id, trusted: trusted(wrong)))
            }
            func launch(_ snapshot: RaycastStorePreferenceSnapshot) throws -> StoreGuestLaunchContext {
                try MacOSExtensionRunAdmission.launchContext(commandID: id, trusted: trusted(grants), snapshot: snapshot)
            }
            let key = RaycastStorePreferenceKey(scope: .extensionWide, name: "terminal")
            let color = RaycastStorePreferenceKey(scope: .extensionWide, name: "color")
            let initial = try launch(.init(values: [:]))
            XCTAssertNil(initial.ordinaryPreferences["terminal"])
            guard case .text("")? = initial.ordinaryPreferences["color"] else { return XCTFail("empty default") }
            XCTAssertNil(try launch(.init(values: [key: .string(app.path)])).ordinaryPreferences["terminal"])
            let updated = try launch(.init(values: [key: .application(app), color: .string("#123456")]))
            guard case .application(let picked)? = updated.ordinaryPreferences["terminal"],
                  case .text("#123456")? = updated.ordinaryPreferences["color"] else { return XCTFail("selection") }
            XCTAssertEqual(picked, app)
            XCTAssertThrowsError(try launch(.init(values: [color: .string(String(repeating: "x", count: 1025))])))
            for blocked in ["file", "directory", "password"] {
                XCTAssertThrowsError(try selected(picker, commandFields: #"{"name":"unsafe","type":"\#(blocked)"}"#, mode: mode))
            }
        }
    }

    func testRejectsOtherFieldsAndMalformedChoices() {
        for field in ["password", "file", "directory", "dropdown", "other"] {
            let value = #"{"name":"bad","type":"\#(field)"}"#
            XCTAssertThrowsError(try selected(value))
            XCTAssertThrowsError(try selected("", commandFields: value, mode: "no-view"))
        }
        let oversized = String(repeating: "x", count: 1025)
        for field in [#"{"name":"bad","type":"textfield","default":"\#(oversized)"}"#,
                      #"{"name":"bad","type":"textfield","default":true}"#,
                      #"{"name":"__proto__","type":"checkbox"}"#,
                      #"{"name":"bad","type":"checkbox","default":"true"}"#,
                      #"{"name":"bad","type":"dropdown","default":"b","data":[{"title":"A","value":"a"}]}"#] {
            XCTAssertThrowsError(try selected(field))
        }
    }
}
#endif
