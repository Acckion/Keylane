import XCTest
@testable import KeylaneCore

final class MacOSNodeWebURLArchiveTests: XCTestCase {
    static func archiveURL(for node: RaycastStoreDependencyPlan.Node) throws -> URL {
        let location = try XCTUnwrap(ProcessInfo.processInfo.environment["KEYLANE_WHATWG_ARCHIVES"], "Set KEYLANE_WHATWG_ARCHIVES for the pinned URL archives")
        return URL(fileURLWithPath: location, isDirectory: true).appendingPathComponent(node.name + "-" + node.version + ".tgz")
    }

    func testReservedURLDependencyNamespace() {
        for path in ["node_modules/@keylane/node-url", "NODE_MODULES/@KEYLANE/NODE-URL", "node_modules/@keylane/node-url/node_modules/whatwg-url", "node_modules/@keylane/node-util", "NODE_MODULES/@KEYLANE/NODE-PATH/hidden", "NODE_MODULES/@KEYLANE/NODE-DIAGNOSTICS/hidden", "node_modules/@keylane/node-events", "NODE_MODULES/@KEYLANE/NODE-CRYPTO/index.js", "NODE_MODULES/@KEYLANE/NODE-TIMERS/promises.js"] {
            XCTAssertTrue(MacOSReviewedRaycastViewAdapter.isReservedNodeAdapterPath(path), path)
        }
        for path in ["node_modules/@keylane/node-url-other", "node_modules/whatwg-url", "node_modules/other/node_modules/@keylane/node-url"] {
            XCTAssertFalse(MacOSReviewedRaycastViewAdapter.isReservedNodeAdapterPath(path), path)
        }
    }

    func testBufferAdapterNamespaceReservesOnlyItsOwnTree() {
        let root = MacOSNodeBuffer.root
        XCTAssertTrue(MacOSReviewedRaycastViewAdapter.isReservedNodeAdapterPath(root))
        XCTAssertTrue(MacOSReviewedRaycastViewAdapter.isReservedNodeAdapterPath(root.uppercased() + "/index.js"))
        XCTAssertFalse(MacOSReviewedRaycastViewAdapter.isReservedNodeAdapterPath(root + "-other/index.js"))
    }

    func testPinnedArchivesAndLicenseProjection() throws {
        guard let location = ProcessInfo.processInfo.environment["KEYLANE_WHATWG_ARCHIVES"] else {
            throw XCTSkip("Set KEYLANE_WHATWG_ARCHIVES to the four pinned npm tarballs")
        }
        let root = URL(fileURLWithPath: location, isDirectory: true)
        let names = ["whatwg-url-14.2.0.tgz", "tr46-5.1.1.tgz", "punycode-2.3.1.tgz", "webidl-conversions-7.0.0.tgz"]
        let licenseFiles = ["LICENSE.txt", "LICENSE.md", "LICENSE-MIT.txt", "LICENSE.md"]
        var licenses: [Data] = []
        for (index, node) in MacOSNodeWebURL.dependencies.enumerated() {
            let bytes = try Data(contentsOf: root.appendingPathComponent(names[index]))
            let archive = try RaycastStoreDependencyArchive(tarball: bytes, node: node, target: .macOSArm64)
            XCTAssertEqual(archive.installationPath, node.path)
            licenses.append(try XCTUnwrap(archive.files[licenseFiles[index]]))
            var altered = bytes; altered[altered.startIndex] ^= 1
            XCTAssertThrowsError(try RaycastStoreDependencyArchive(tarball: altered, node: node, target: .macOSArm64))
        }
        let files = try MacOSNodeWebURL.files(retainingLicenses: licenses)
        let core = try XCTUnwrap(files.first { $0.path.hasSuffix("/core.cjs") })
        let text = try XCTUnwrap(String(data: core.body, encoding: .utf8))
        XCTAssertTrue(text.contains("Copyright (c) Sebastian Mayr"))
        XCTAssertTrue(text.contains("UNICODE LICENSE V3"))
        XCTAssertTrue(files.contains { $0.path.hasSuffix("LICENSE-UNICODE.txt") })
    }
}
