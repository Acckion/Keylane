import XCTest
@testable import KeylaneCore

final class MacOSNodeSemanticsTests: XCTestCase {
    func testDefaultStagingRemainsByteIdentical() {
        XCTAssertEqual(MacOSNodeSemantics.node.assertionFiles, [MacOSNodeAssert.file, MacOSNodeAssert.strictFile])
        XCTAssertEqual(MacOSNodeSemantics.node.queryFile, MacOSNodeQueryString.file)
    }

    #if KEYLANE_LOCAL_STORE_TEST
    func testOnlyExplicitLocalBuildSelectsAlternateSemantics() {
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
