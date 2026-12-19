import CryptoKit
import XCTest
@testable import KeylaneCore

final class RaycastStoreSourcePackageTests: XCTestCase {
    private func snapshot(_ files: [String: Data]) throws -> RaycastStoreSnapshot {
        let sha = String(repeating: "a", count: 40)
        let source = try RaycastStoreSource(slug: "not-a-preselected-sample", catalog: .init(revision: sha, slugs: ["not-a-preselected-sample"]))
        let entries: [[String: Any]] = files.map { path, bytes in
            let digest = Insecure.SHA1.hash(data: Data("blob \(bytes.count)\0".utf8) + bytes).map { String(format: "%02x", $0) }.joined()
            return ["path": path, "sha": digest, "size": bytes.count, "mode": "100644", "type": "blob"]
        }
        return try .init(source: source, treeSHA: sha, recursiveTreeJSON: JSONSerialization.data(withJSONObject: ["sha": sha, "truncated": false, "tree": entries]))
    }
    private var manifest: Data {
        Data(#"{"name":"fixture","title":"Fixture","author":"tests","license":"MIT","commands":[{"name":"hello","title":"Hello","mode":"no-view"}],"scripts":{"postinstall":"exit 99"}}"#.utf8)
    }
    func testOriginalSourceScriptsAndLicenseArePreservedOnlyAsData() throws {
        let files = ["package.json": manifest, "LICENSE": Data("fixture license attribution".utf8)]
        let package = try RaycastStoreSourcePackage(snapshot: snapshot(files), files: files)
        XCTAssertEqual(package.files, files)
        XCTAssertEqual(package.metadata.license, "MIT")
        XCTAssertEqual(package.licensePaths, ["LICENSE"])
        XCTAssertEqual(package.source.slug, "not-a-preselected-sample")
    }
    func testMissingAndExtraFilesAreRejected() throws {
        let files = ["package.json": manifest], inventory = try snapshot(files)
        XCTAssertThrowsError(try RaycastStoreSourcePackage(snapshot: inventory, files: [:]))
        XCTAssertThrowsError(try RaycastStoreSourcePackage(snapshot: inventory, files: files.merging(["extra": Data()]) { $1 }))
    }
    func testModifiedManifestIsRejectedBeforeParsing() throws {
        let files = ["package.json": manifest]
        XCTAssertThrowsError(try RaycastStoreSourcePackage(snapshot: snapshot(files), files: ["package.json": Data("{}".utf8)]))
    }
    func testDependenciesNeedCommittedLockMetadata() throws {
        let data = Data(#"{"name":"fixture","title":"Fixture","commands":[{"name":"hello","title":"Hello","mode":"view"}],"dependencies":{"example":"^1.0.0"}}"#.utf8)
        var files = ["package.json": data]
        XCTAssertThrowsError(try RaycastStoreSourcePackage(snapshot: snapshot(files), files: files)) { error in
            XCTAssertEqual(error as? RaycastStoreSourcePackage.Failure, .missingDependencyLock)
        }
        files["package-lock.json"] = Data(#"{"lockfileVersion":true}"#.utf8)
        XCTAssertThrowsError(try RaycastStoreSourcePackage(snapshot: snapshot(files), files: files))
        files["package-lock.json"] = Data(#"{"lockfileVersion":3,"packages":{}}"#.utf8)
        XCTAssertNoThrow(try RaycastStoreSourcePackage(snapshot: snapshot(files), files: files))
    }
    func testDuplicateCommandsAreNotAdmittedAsAnInstallPlan() throws {
        let files = ["package.json": Data(#"{"name":"fixture","title":"Fixture","commands":[{"name":"same","title":"One","mode":"view"},{"name":"same","title":"Two","mode":"view"}]}"#.utf8)]
        XCTAssertThrowsError(try RaycastStoreSourcePackage(snapshot: snapshot(files), files: files))
    }

    func testPlatformDefaultsToMacOSButWindowsOnlyRemainsBrowseable() throws {
        let variants: [(String, Bool)] = [("", true), (#","platforms":["macOS","Windows"]"#, true), (#","platforms":["Windows"]"#, false), (#","platforms":[] "#, false)]
        for (suffix, supported) in variants {
            let json = String(decoding: manifest.dropLast(), as: UTF8.self) + suffix + "}"
            let bytes = Data(json.utf8)
            let detail = try JSONDecoder().decode(RaycastPublicCatalog.Details.self, from: bytes)
            XCTAssertEqual(detail.supportsMacOS, supported)
            let packageFiles = ["package.json": bytes]
            if supported {
                XCTAssertNoThrow(try RaycastStoreSourcePackage(snapshot: snapshot(packageFiles), files: packageFiles))
            } else {
                XCTAssertThrowsError(try RaycastStoreSourcePackage(snapshot: snapshot(packageFiles), files: packageFiles)) {
                    XCTAssertEqual($0 as? RaycastStoreSourcePackage.Failure, .unsupportedPlatform)
                }
            }
        }
    }

}

extension RaycastStoreSourcePackageTests {
    private var lockedManifest: Data {
        Data(#"{"name":"fixture","title":"Fixture","commands":[{"name":"hello","title":"Hello","mode":"view"}],"dependencies":{"example":"1.0.0"},"scripts":{"build":"exit 99"}}"#.utf8)
    }

    private var digest: String {
        "sha512-" + Data(SHA512.hash(data: Data("fixture".utf8))).base64EncodedString()
    }

    private var bunLock: String {
        """
        {"lockfileVersion":1,"workspaces":{"":{"dependencies":{"example":"1.0.0"}}},
         "packages":{
          "example":["example@1.0.0","",{"dependencies":{"@fixture/lib":"2.0.0"}},"\(digest)"],
          "example/@fixture/lib":["@fixture/lib@2.0.0","",{},"\(digest)"],
         }}
        """
    }

    private func selectedPackages(_ locks: [String: Data]) throws -> [RaycastStoreDependencyPlan.Node] {
        var files = locks
        files["package.json"] = lockedManifest
        let source = try RaycastStoreSourcePackage(snapshot: snapshot(files), files: files)
        XCTAssertEqual(source.files, files)
        return try RaycastStoreBuildDependencies(source: source, supportedRuntimeAPIVersions: [], target: .macOSArm64).packages
    }

    func testPNPMRegistryGraphAndInvalidPins() throws {
        let lock = """
        lockfileVersion: '9.0'
        importers:
          .:
            dependencies:
              example:
                specifier: 1.0.0
                version: 1.0.0
        packages:
          example@1.0.0:
            resolution: {integrity: \(digest)}
          '@fixture/lib@2.0.0':
            resolution: {integrity: \(digest)}
        snapshots:
          example@1.0.0:
            dependencies:
              '@fixture/lib': 2.0.0
          '@fixture/lib@2.0.0': {}
        """
        func select(_ value: String) throws -> [String] {
            try selectedPackages(["pnpm-lock.yaml": Data(value.utf8)]).map(\.name).sorted()
        }
        XCTAssertEqual(try select(lock), ["@fixture/lib", "example"])
        for (before, after) in [("version: 1.0.0", "version: 1.0.1"), (digest, "bad"),
                                ("integrity:", "tarball:"), ("'9.0'", "'6.0'"),
                                ("importers:", "importers: {}\nimporters:")] {
            XCTAssertThrowsError(try select(lock.replacingOccurrences(of: before, with: after)))
        }
    }

    func testBunLockUsesPinnedScopedDependencyAndRejectsTampering() throws {
        let nodes = try selectedPackages(["bun.lock": Data(bunLock.utf8)])
        XCTAssertEqual(nodes.map(\.path), ["node_modules/example", "node_modules/example/node_modules/@fixture/lib"])
        let nested = try XCTUnwrap(nodes.last)
        XCTAssertEqual(nested.registryTarball?.absoluteString, "https://registry.npmjs.org/@fixture/lib/-/lib-2.0.0.tgz")
        XCTAssertTrue(nested.verifiesTarball(Data("fixture".utf8)))
        XCTAssertFalse(nested.verifiesTarball(Data("wrong".utf8)))
        let files = ["bun.lock": Data(bunLock.utf8), "package.json": lockedManifest]
        var modified = files
        modified["bun.lock"]?.append(32)
        XCTAssertThrowsError(try RaycastStoreSourcePackage(snapshot: snapshot(files), files: modified))
    }

    func testBunLockFailsClosed() throws {
        for (from, to) in [
            (digest, "sha512-bad"), (#""example@1.0.0","""#, #""example@1.0.0","https://example.invalid""#),
            ("example/@fixture/lib", "../@fixture/lib"), ("example@1.0.0", "other@1.0.0"),
            ("@fixture/lib@2.0.0", "@fixture/lib@3.0.0"), ("{}", #"{"hasInstallScript":true}"#),
            (#""example":"1.0.0""#, #""example":"^1.0.0""#), ("lockfileVersion\":1", "lockfileVersion\":true")
        ] {
            let changed = bunLock.replacingOccurrences(of: from, with: to)
            XCTAssertNotEqual(changed, bunLock)
            XCTAssertThrowsError(try selectedPackages(["bun.lock": Data(changed.utf8)]), from)
        }
        XCTAssertThrowsError(try selectedPackages(["bun.lock": Data(bunLock.utf8), "bun.lockb": Data()]))
        XCTAssertThrowsError(try selectedPackages(["bun.lock": Data(bunLock.utf8), "package-lock.json": Data()]))
    }

    func testShrinkwrapUsesSamePlanAndRejectsConflictingNPMLocks() throws {
        let lock = Data("""
        {"lockfileVersion":3,"packages":{"":{"dependencies":{"example":"1.0.0"}},
          "node_modules/example":{"version":"1.0.0","integrity":"\(digest)",
          "resolved":"https://registry.npmjs.org/example/-/example-1.0.0.tgz"}}}
        """.utf8)
        let nodes = try selectedPackages(["npm-shrinkwrap.json": lock])
        XCTAssertEqual(nodes.map(\.name), ["example"])
        XCTAssertThrowsError(try selectedPackages(["npm-shrinkwrap.json": lock, "package-lock.json": lock]))
    }
}
