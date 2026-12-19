#if KEYLANE_LOCAL_STORE_TEST
import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSLocalTrialIdentityTests: XCTestCase {
    private let source = MacOSLocalTrialSource.vscode


    func testScopedSQLiteImportsRequireOptInAndBothOriginalModules() throws {
        typealias Build = MacOSExtensionBuild
        let base = [Build.File(path: "package.json", body: Data("{}".utf8)),
                    Build.File(path: "src/test.js", body: Data("export default 1".utf8))]
        let entries = ["src/test.js"]
        let files = base + [MacOSNodeSQLiteExec.file, MacOSNodeSQLiteExec.databaseFile]
        let plain = try Build.Plan(files: files, entries: entries)
        XCTAssertNil(plain.localSQLiteImports)
        let optIn = try Build.Plan.localViews(files: files, entries: entries, views: [], timerViews: [], localSQLiteImports: true)
        XCTAssertNotEqual(try plain.digest, try optIn.digest)
        XCTAssertEqual(try JSONDecoder().decode(Build.Plan.self, from: Build.encode(optIn)).localSQLiteImports, true)
        let trial = base + [MacOSNodeSQLiteExec.file(for: .tinycast), MacOSNodeSQLiteExec.databaseFile]
        let modules = MacOSNodeProcess.files(for: .tinycast)
        let trialPlan = try Build.Plan(files: trial + modules, entries: entries, viewEntries: nil, localSQLiteImports: true)
        XCTAssertNotEqual(try trialPlan.digest, try optIn.digest)
        let incomplete = trial + modules.filter { $0.path != MacOSNodeProcess.childRegistry.path }
        for invalid in [trial, incomplete, trial + MacOSNodeProcess.files, base, base + [MacOSNodeSQLiteExec.file], base + [MacOSNodeSQLiteExec.databaseFile,
                        Build.File(path: MacOSNodeSQLiteExec.file.path, body: Data("export default 1".utf8))]] {
            XCTAssertThrowsError(try Build.Plan(files: invalid, entries: entries, viewEntries: nil, localSQLiteImports: true))
        }
    }

    func testLocalUtilsDoesNotOverwriteVerifiedPackageOrReplaceViewAdapter() throws {
        let original = MacOSReviewedRaycastAPI.files
        XCTAssertEqual(RaycastStoreBuildProject.localAPIAdapters(hasRootUtils: false).map(\.path), original.map(\.path))
        let adapters = RaycastStoreBuildProject.localAPIAdapters(hasRootUtils: true)
        XCTAssertFalse(adapters.contains { $0.path.hasPrefix("node_modules/@raycast/utils/") })
        let relocated = try XCTUnwrap(adapters.first { $0.path == MacOSExtensionBuild.noViewUtilsAdapterPath })
        XCTAssertEqual(relocated.body, original.first { $0.path == "node_modules/@raycast/utils/index.js" }?.body)
        let views = try MacOSReviewedRaycastViewAdapter.stagedFiles(retainingLicense: Data("fixture".utf8))
        XCTAssertTrue(views.contains { $0.path == MacOSExtensionBuild.viewUtilsAdapterPath })
        let paths = (views + adapters).map(\.path) + ["node_modules/@raycast/utils/package.json", "node_modules/@raycast/utils/index.js"]
        XCTAssertEqual(Set(paths).count, paths.count)
    }

    func testCatalogRoutesOnlyListedUninstalledAliasToPinnedRevision() throws {
        typealias State = RaycastStorePresentationState
        let catalog = RaycastPublicCatalog.Index(revision: String(repeating: "b", count: 40), slugs: [source.slug])
        let current = try RaycastStoreSource(slug: source.slug, catalog: catalog)
        XCTAssertEqual(State.source(slug: source.slug, installed: nil, detail: current, catalog: catalog), source)
        XCTAssertEqual(State.source(slug: source.slug, installed: current, detail: nil, catalog: catalog), current)
        XCTAssertNil(State.source(slug: source.slug, installed: nil, detail: source, catalog: nil))
        XCTAssertEqual(State.catalogAdmission(source: source, supportsMacOS: true, catalog: catalog), .testAttempt)
        XCTAssertFalse(State.catalogAdmission(source: current, supportsMacOS: true, catalog: catalog).permitsAttempt)
        XCTAssertFalse(State.catalogAdmission(source: source, supportsMacOS: false, catalog: catalog).permitsAttempt)
        XCTAssertFalse(State.catalogAdmission(source: source, supportsMacOS: true,
                                               catalog: .init(revision: source.revision, slugs: [])).permitsAttempt)
    }
    private let binding = MacOSLocalTrialSource.manifestIdentity

    func testReservedSourceAndCommandNamespaceCannotBeClaimed() throws {
        let slug = binding.manifestName
        let spoof = try RaycastStoreSource(slug: slug, catalog: .init(revision: source.revision, slugs: [slug]))
        let other = try RaycastStoreSource(slug: source.slug,
            catalog: .init(revision: String(repeating: "a", count: 40), slugs: [source.slug]))
        for (candidate, name, owner, command) in [
            (source, slug, "thomas", "index"), (source, source.slug, "thomas", "index"),
            (source, slug, "other", "index"), (source, slug, "thomas", "unknown"),
            (other, slug, "thomas", "index"), (spoof, slug, "thomas", "index")
        ] {
            let data = Data("""
            {"name":"\(name)","author":"\(owner)","title":"Trial","platforms":["macOS"],
             "commands":[{"name":"\(command)","title":"Show","mode":"view"}]}
            """.utf8)
            let manifest = try RaycastExtensionManifest.readStoreManifest(data, files: ["src/\(command).tsx"])
            XCTAssertEqual(MacOSLocalTrialSource.matches(slug: candidate.slug, revision: candidate.revision, manifest: manifest),
                           candidate == source && name == slug && owner == "thomas" && command == "index")
            XCTAssertFalse(MacOSReviewedManifestIdentity.accepts(source: candidate, manifest: manifest, bytes: data, binding: binding))
            XCTAssertFalse(MacOSReviewedManifestIdentity.accepts(source: candidate, manifest: manifest, bytes: data, binding: nil))
            XCTAssertThrowsError(try MacOSReviewedRaycastCommand.buildEntries(for: candidate, apiVersion: "2.15.1",
                                                                             manifest: manifest, manifestBytes: data))
        }
    }

    func testPinnedOriginalManifestWhenProvided() throws {
        guard let path = ProcessInfo.processInfo.environment["KEYLANE_VSCODE_TRIAL_MANIFEST"] else {
            throw XCTSkip("Supply the pinned official package.json outside the repository")
        }
        let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        let files: Set<String> = ["assets/icon.png", "src/index.tsx", "src/extensions.tsx", "src/install-extension.tsx",
                                  "src/commandpalette.tsx", "src/open-with-vscode.ts", "src/open-new-window.ts", "src/open-agents-window.ts"]
        let manifest = try RaycastExtensionManifest.readStoreManifest(bytes, files: files)
        XCTAssertNotNil(binding.listingIdentity(source: source, manifest: manifest, bytes: bytes))
        XCTAssertNil(binding.listingIdentity(source: source, manifest: manifest, bytes: bytes + Data([10])))
        let selected = try manifest.selectingStoreEntries(["src/index.tsx"])
        XCTAssertTrue(MacOSReviewedManifestIdentity.accepts(source: source, manifest: selected, bytes: bytes, binding: binding))
        XCTAssertFalse(MacOSReviewedManifestIdentity.accepts(source: source, manifest: selected, bytes: bytes, binding: nil))
        XCTAssertThrowsError(try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: "2.15.1", manifest: selected))
    }
}
#endif
