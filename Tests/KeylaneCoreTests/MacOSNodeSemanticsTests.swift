import XCTest
@testable import KeylaneCore

final class MacOSNodeSemanticsTests: XCTestCase {
    func testDefaultStagingRemainsByteIdentical() {
        XCTAssertEqual(MacOSNodeSemantics.node.assertionFiles, [MacOSNodeAssert.file, MacOSNodeAssert.strictFile])
        XCTAssertEqual(MacOSNodeSemantics.node.queryFile, MacOSNodeQueryString.file)
    }

    #if KEYLANE_LOCAL_STORE_TEST
    func testEnvironmentDisplayIsBoundToTheStagedProfile() throws {
        for profile in [MacOSNodeSemantics.node, .tinycast] {
            let files = MacOSReviewedRaycastAPI.files(for: profile)
                + (try MacOSReviewedRaycastViewAdapter.stagedFiles(retainingLicense: Data(), profile: profile))
            for suffix in ["@raycast/api/index.js", "@keylane/reviewed-view/index.cjs"] {
                let file = try XCTUnwrap(files.first { $0.path.hasSuffix(suffix) })
                let script = String(decoding: file.body, as: UTF8.self)
                XCTAssertEqual(script.contains(#"raycastVersion: "2.0.3""#), profile == .tinycast)
                XCTAssertEqual(script.contains(#"textSize: "medium""#), profile == .tinycast)
                XCTAssertTrue(script.contains("readAsset"))
            }
        }
    }

    func testTrialChildProcessRequiresExactAdaptersAndRegistry() throws {
        typealias Build = MacOSExtensionBuild
        let entry = "src/run.js"
        let base = [
            Build.File(path: "package.json", body: Data("{}".utf8)),
            Build.File(path: entry, body: Data("import { exec } from 'node:child_process'".utf8))
        ]
        let trial = MacOSNodeSQLiteExec.file(for: .tinycast)
        let ordinary = MacOSNodeSQLiteExec.file(for: .node)
        XCTAssertEqual(ordinary, MacOSNodeSQLiteExec.file)
        XCTAssertNotEqual(trial, ordinary)
        let registry = MacOSNodeProcess.files(for: .tinycast)
        let database = MacOSNodeSQLiteExec.databaseFile
        func plan(_ modules: [Build.File]) throws -> Build.Plan {
            try Build.Plan(files: base + modules, entries: [entry], viewEntries: nil, localSQLiteImports: true)
        }
        XCTAssertNoThrow(try plan([trial, database] + registry))
        XCTAssertNoThrow(try plan([ordinary, database]))
        XCTAssertThrowsError(try plan([trial, database]))
        XCTAssertThrowsError(try plan([trial] + registry))
        let changed = Build.File(path: trial.path, body: trial.body + Data([32]))
        XCTAssertThrowsError(try plan([changed, database] + registry))
        let noGrant = try Build.Plan(files: base + [trial, database] + registry, entries: [entry])
        XCTAssertNil(noGrant.localSQLiteImports)
    }

    func testStoreDefaultIsRestrictedToTrialEntries() {
        let key = "KEYLANE_LOCAL_NODE_SEMANTICS"
        XCTAssertEqual(MacOSNodeSemantics.storeProfile(local: true, environment: [:]), .tinycast)
        XCTAssertEqual(MacOSNodeSemantics.storeProfile(local: true, environment: [key: "node"]), .node)
        XCTAssertEqual(MacOSNodeSemantics.storeProfile(local: false, environment: [:]), .node)
        XCTAssertEqual(MacOSNodeSemantics.storeProfile(local: false, environment: [key: "tinycast"]), .node)
    }

    func testOfflineImportRequiresExplicitOptIn() {
        let optIn = ["KEYLANE_LOCAL_NODE_SEMANTICS": "tinycast"]
        XCTAssertEqual(MacOSNodeSemantics.select(local: false, environment: optIn), .node)
        XCTAssertEqual(MacOSNodeSemantics.select(local: true, environment: [:]), .node)
        XCTAssertEqual(MacOSNodeSemantics.select(local: true, environment: ["KEYLANE_LOCAL_NODE_SEMANTICS": "1"]), .node)
        let profile = MacOSNodeSemantics.select(local: true, environment: optIn)
        XCTAssertEqual(profile, .tinycast)
        XCTAssertEqual(profile.assertionFiles.map(\.path), [MacOSNodeAssert.file.path, MacOSNodeAssert.strictFile.path,
                                                        MacOSNodeAssert.root + "/standard.js"])
        XCTAssertEqual(profile.assertionFiles[1], MacOSNodeAssert.strictFile)
        XCTAssertEqual(profile.assertionFiles[2].body, Data(MacOSNodeAssert.source(util: "standard.js").utf8))
        XCTAssertEqual(MacOSNodeUtil.files(for: profile).last?.body, MacOSNodeUtil.file.body)
        XCTAssertEqual(MacOSNodeUtil.files(for: .node), [MacOSNodeUtil.file, MacOSNodeUtil.typesFile])
        XCTAssertNotEqual(MacOSNodeProcess.files(for: profile), MacOSNodeProcess.files)
        XCTAssertNotEqual(MacOSNodeStream.indexFile(for: profile), MacOSNodeStream.indexFile)
        XCTAssertNotEqual(MacOSNodeLegacyURL.file(for: profile), MacOSNodeLegacyURL.file)
        XCTAssertNotEqual(MacOSNodeZlib.file(for: profile), MacOSNodeZlib.file)
        XCTAssertEqual(MacOSNodeBuffer.file(for: .node), MacOSNodeBuffer.file)
        XCTAssertNotEqual(MacOSNodeBuffer.file(for: profile), MacOSNodeBuffer.file)
        XCTAssertNotEqual(MacOSNodeCrypto.file(for: profile), MacOSNodeCrypto.file)
        XCTAssertEqual(MacOSReviewedRaycastAssets.files(for: profile).map(\.path),
                       MacOSReviewedRaycastAssets.files.map(\.path))
        XCTAssertNotEqual(MacOSReviewedRaycastAssets.files(for: profile).first?.body,
                          MacOSReviewedRaycastAssets.files.first?.body)
        XCTAssertNotEqual(profile.assertionFiles[0].body, MacOSNodeAssert.file.body)
        XCTAssertEqual(profile.queryFile.path, MacOSNodeQueryString.file.path)
        XCTAssertNotEqual(profile.queryFile.body, MacOSNodeQueryString.file.body)
    }
    #endif
}
