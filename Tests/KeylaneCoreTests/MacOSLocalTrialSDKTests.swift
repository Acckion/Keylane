import XCTest
@testable import KeylaneCore

final class MacOSLocalTrialSDKTests: XCTestCase {
    func testScriptUtilitiesStayInTrialAdapters() {
        for symbol in ["export const runAppleScript", "export async function runPowerShellScript"] {
            #if KEYLANE_LOCAL_STORE_TEST
            XCTAssertTrue(MacOSReviewedRaycastDataAPI.source.contains(symbol))
            #else
            XCTAssertFalse(MacOSReviewedRaycastDataAPI.source.contains(symbol))
            #endif
        }
    }

    func testTrialSDKIsExactAndConfersNoGuestPrivileges() throws {
        let source = try RaycastStoreSource(slug: "trial-sdk",
            catalog: .init(revision: String(repeating: "c", count: 40), slugs: ["trial-sdk"]))
        let files: Set<String> = ["package.json", "src/show.tsx", "src/quiet.ts", "src/off.ts"]
        let manifest = Data(#"""
        {"name":"trial-sdk","title":"Trial","author":"fixture","platforms":["macOS"],
         "dependencies":{"@raycast/api":"^2.15.1"},"commands":[
          {"name":"show","title":"Show","mode":"view","capabilities":["network"]},
          {"name":"quiet","title":"Quiet","mode":"no-view","capabilities":["clipboard.write"]},
          {"name":"off","title":"Off","mode":"view","disabledByDefault":true}]}
        """#.utf8)
        func entries(_ version: String) throws -> [MacOSReviewedRaycastCommand.Entry] {
            let parsed = try MacOSReviewedRaycastCommand.manifest(data: manifest, files: files,
                source: source, apiVersion: version)
            return try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: version, manifest: parsed)
        }

        let api = "2.15.1"
        let production = MacOSBuildProfile.productionRuntimeSDKVersions
        XCTAssertFalse(production.contains(api))
        XCTAssertThrowsError(try entries("2.15.2"))
        XCTAssertThrowsError(try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: api))
        XCTAssertThrowsError(try MacOSReviewedRaycastCommand.buildEntries(
            for: MacOSReviewedDeveloperExamples.source, apiVersion: api))
        #if KEYLANE_LOCAL_STORE_TEST
        XCTAssertEqual(MacOSBuildProfile.qualifiedRuntimeSDKVersions, production.union([api]))
        XCTAssertTrue(MacOSBuildProfile.previousQualifiedRuntimeSDKVersions.contains(production))
        let selected = try entries(api)
        XCTAssertEqual(selected.map(\.mode), [.view, .noView])
        XCTAssertEqual(selected.map(\.capabilities), [[MacOSReviewedViewSession.capability, "desktop.applications.read", "desktop.applications.launch", "navigation.close", "cache.write", "oauth.authorize", "storage.request", "files.assets.read", "runtime.short-timers", "command.launch", "feedback.toast", "clipboard.write", "clipboard.read", "clipboard.paste"], ["navigation.close", "files.support.write", "oauth.authorize", "storage.request", "files.assets.read", "runtime.short-timers", "command.launch", "feedback.toast", "clipboard.write", "clipboard.read", "clipboard.paste"]])
        XCTAssertTrue(selected.allSatisfy { $0.apiVersion == api && $0.networkHosts.isEmpty })
        #else
        XCTAssertEqual(MacOSBuildProfile.qualifiedRuntimeSDKVersions, production)
        XCTAssertThrowsError(try entries(api))
        #endif
    }
}
