import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSIdentifierGenerationFoundationTests: XCTestCase {
    func testRequiredPrefixAndOptionalTrailingCountShareOneContract() {
        let mixed = MacOSReviewedCommandArguments(names: ["prefix", "count"], requiredCount: 1)
        XCTAssertEqual(mixed.count, 1...2)
        XCTAssertEqual(mixed.named(["demo"]), ["prefix": "demo"])
        XCTAssertEqual(mixed.ordered(["count": "2", "prefix": "demo"]), ["demo", "2"])
        for rejected in [["count": "2"], ["prefix": "demo", "unreviewed": "2"], ["prefix": " "], ["prefix": "a\0b"]] {
            XCTAssertNil(mixed.ordered(rejected))
        }
        XCTAssertNil(mixed.named([]))
        XCTAssertNil(mixed.named(["demo", "2", "3"]))
        let optional = MacOSReviewedCommandArguments(names: ["count"], requiredCount: 0)
        XCTAssertEqual(optional.ordered([:]), [])
        let old = MacOSReviewedRaycastCommand.entry(forSlug: "uuid-generator")!
        XCTAssertNil(old.orderedArguments([:]))
        XCTAssertEqual(old.namedArguments(["fixture"]), ["uuid": "fixture"])
    }

    func testStrictCountAndActualMaximumClipboardOutput() {
        typealias Policy = MacOSReviewedIdentifierGeneration
        XCTAssertEqual(Policy.count(nil, output: .uuid), 1)
        XCTAssertEqual(Policy.count("50", output: .base32), 50)
        XCTAssertNil(Policy.count("51", output: .uuid))
        for invalid in ["", "0", "-1", "1.", "1a", "１", "1e2", "10000"] {
            XCTAssertNil(Policy.count(invalid, output: .uuid), invalid)
        }
        let longPrefix = String(repeating: "a", count: 63)
        XCTAssertEqual(Policy.count("44", output: .typeID(prefix: longPrefix)), 44)
        XCTAssertNil(Policy.count("45", output: .typeID(prefix: longPrefix)))
        XCTAssertNil(Policy.count("1", output: .typeID(prefix: "_bad")))
    }

    func testPinnedCommandsNormalizeOnlyTheirOwnOptionalCount() {
        typealias Command = MacOSReviewedIdentifierGeneration.Command
        XCTAssertEqual(Command.generate.normalized([:]), ["numberOfUUIDsToGenerate": "1"])
        XCTAssertEqual(Command.generateV5.normalized(["name": "示例"]), ["name": "示例", "numberOfUUIDsToGenerate": "1"])
        XCTAssertEqual(Command.generateTypeID.normalized(["prefix": "demo"]), ["prefix": "demo", "numberOfUUIDsToGenerate": "1"])
        XCTAssertEqual(Command.generateUlid.normalized([:]), ["numberOfULIDsToGenerate": "1"])
        XCTAssertNil(Command.generateUlid.normalized(["numberOfUUIDsToGenerate": "1"]))
        XCTAssertNil(Command.generateV5.normalized(["numberOfUUIDsToGenerate": "1"]))
    }

    func testHistoryCountsEncodedBytesAndDoesNotIgnoreOtherKeys() throws {
        typealias Policy = MacOSReviewedIdentifierGeneration
        let item = #"{"uuid":"00000000-0000-4000-8000-000000000000","timestamp":"2026-01-01T00:00:00.000Z","type":"uuidV4"}"#
        func history(_ count: Int) -> String {
            "[" + Array(repeating: item, count: count).joined(separator: ",") + "]"
        }
        XCTAssertTrue(Policy.historyFits(snapshot: Data("[]".utf8), replacingWith: history(79)))
        XCTAssertFalse(Policy.historyFits(snapshot: Data("[]".utf8), replacingWith: history(80)))
        let occupied = try JSONEncoder().encode([["0061", "s" + String(repeating: "0061", count: 6_000)]])
        XCTAssertFalse(Policy.historyFits(snapshot: occupied, replacingWith: history(50)))
        XCTAssertFalse(Policy.historyFits(snapshot: Data("[[]]".utf8), replacingWith: history(1)))
        XCTAssertFalse(Policy.historyFits(snapshot: Data("[]".utf8), replacingWith: "{}"))
    }

    static func fixtureProject() throws -> (URL, RaycastStoreBuildProject, Data) {
        guard let location = ProcessInfo.processInfo.environment["KEYLANE_UUID_OFFLINE_FIXTURE"] else {
            throw XCTSkip("Set the pinned UUID fixture root for the offline bundle check")
        }
        let root = URL(fileURLWithPath: location, isDirectory: true)
        let slug = MacOSReviewedIdentifierGeneration.slug
        let revision = MacOSReviewedIdentifierGeneration.revision
        let source = try RaycastStoreSource(slug: slug, catalog: .init(revision: revision, slugs: [slug]))
        let snapshot = try MacOSReviewedRaycastCommand.snapshot(for: source)
        let files = try Dictionary(uniqueKeysWithValues: snapshot.files.map {
            ($0.path, try Data(contentsOf: root.appendingPathComponent("source/" + $0.path)))
        })
        let package = try RaycastStoreSourcePackage(snapshot: snapshot, files: files)
        let versions = MacOSBuildProfile.qualifiedRuntimeSDKVersions
        let selection = try RaycastStoreBuildDependencies(source: package, supportedRuntimeAPIVersions: versions, target: .macOSArm64)
        let staging = try MacOSReviewedRaycastViewAdapter.stagingDependencies(for: source, target: .macOSArm64, selection: selection)
        guard let react = ProcessInfo.processInfo.environment["KEYLANE_REACT_FIXTURE_ROOT"] else {
            throw XCTSkip("Set the offline React fixture root")
        }
        let archives = try Dictionary(uniqueKeysWithValues: staging.archives.map { entry in
            let path: URL
            if MacOSNodeWebURL.dependencies.contains(where: { $0.path == entry.path }) {
                path = try MacOSNodeWebURLArchiveTests.archiveURL(for: entry)
            } else if MacOSReviewedRaycastViewAdapter.dependencies.contains(where: { $0.path == entry.path }) {
                path = URL(fileURLWithPath: react, isDirectory: true).appendingPathComponent(entry.name + ".tgz")
            } else {
                path = root.appendingPathComponent("archives/" + entry.path.dropFirst("node_modules/".count) + "/archive.tgz")
            }
            return (entry.path, try Data(contentsOf: path))
        })
        let project = try RaycastStoreBuildProject(source: package, supportedRuntimeAPIVersions: versions, tarballs: archives, target: .macOSArm64)
        return (root, project, try XCTUnwrap(files["package.json"]))
    }

    func testPinnedGeneratorBuildInputs() throws {
        let (_, project, _) = try Self.fixtureProject()
        let source = project.source
        let entries = MacOSReviewedIdentifierGeneration.Command.allCases.map { "src/" + $0.rawValue + ($0 == .generateTypeID ? ".ts" : ".tsx") }
        let projected = try MacOSReviewedIdentifierGeneration.buildFiles(
            project.files.map { .init(path: $0.path, body: $0.body) }, entries: entries, source: source)
        let plan = try MacOSExtensionBuild.Plan(files: projected, entries: entries)
        if let dest = ProcessInfo.processInfo.environment["KEYLANE_UUID_OFFLINE_STAGE"] {
            let directory = URL(fileURLWithPath: dest, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            for file in plan.files {
                let url = directory.appendingPathComponent(file.path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.body.write(to: url, options: .withoutOverwriting)
            }
        }
        XCTAssertEqual(Set(plan.entries), Set(entries))
    }

    func testPinnedHistoryBuildWrapsOnlyReviewedView() throws {
        let (_, project, manifestBytes) = try Self.fixtureProject()
        let manifest = try MacOSReviewedRaycastCommand.manifest(data: manifestBytes, files: Set(project.files.map(\.path)),
            source: project.source, apiVersion: project.runtimeAPIVersion)
        let reviews = MacOSReviewedRaycastCommand.entries.filter { $0.slug == project.source.slug }
        let grants = Dictionary(uniqueKeysWithValues: reviews.map { ($0.commandID, $0.capabilities) })
        let command = try XCTUnwrap(manifest.commands.first { $0.id == MacOSReviewedIdentifierHistory.commandID })
        XCTAssertTrue(MacOSExtensionRunAdmission.supports(command: command, manifest: manifest, capabilities: grants[command.id] ?? []))
        let plan = try MacOSReviewedRaycastViewAdapter.installationPlan(project: project, manifest: manifest, commandGrants: grants)
        XCTAssertEqual(plan.viewEntries, [MacOSReviewedIdentifierHistory.path])
        XCTAssertEqual(plan.files.first { $0.path == "src/__keylane-view-viewHistory.tsx" }?.body, MacOSReviewedIdentifierHistory.source)
        if let dest = ProcessInfo.processInfo.environment["KEYLANE_UUID_HISTORY_OFFLINE_STAGE"] {
            let directory = URL(fileURLWithPath: dest, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            for file in plan.files {
                let url = directory.appendingPathComponent(file.path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.body.write(to: url, options: .withoutOverwriting)
            }
        }
    }

    func testRandomBridgeRoundTripsNativeEncodingAndFailsClosed() throws {
        let context = try XCTUnwrap(JSContext())
        _ = context.evaluateScript("const factory = " + MacOSReviewedIdentifierGeneration.randomFactory)
        XCTAssertEqual(context.evaluateScript("""
            const calls = [];
            const random = factory(n => { calls.push(n); return "__79".repeat(n / 4); });
            const a = new Uint8Array(2);
            const b = new Uint8Array(3);
            const c = new Uint8Array(4);
            if (random.getRandomValues(a) !== a) throw Error("identity");
            random.getRandomValues(b); random.getRandomValues(c); random.getRandomValues(new Uint8Array(0));
            JSON.stringify([calls, [...a], [...b], [...c]]);
            """).toString(), "[[4,4,8],[255,254],[255,254,253],[255,254,253,255]]")
        XCTAssertTrue(context.evaluateScript("""
            (() => {
              const blocked = f => { try { f(); return false; } catch { return true; } };
              const capped = factory(n => "A".repeat(n));
              for (let i = 0; i < 4; i++) capped.getRandomValues(new Uint8Array(1024));
              return blocked(() => capped.getRandomValues(new Uint8Array(1))) &&
                blocked(() => random.getRandomValues(new Float32Array(1))) &&
                blocked(() => random.getRandomValues(new Uint8Array(1025))) &&
                blocked(() => factory(() => null).getRandomValues(new Uint8Array(1))) &&
                blocked(() => factory(() => "A?AA").getRandomValues(new Uint8Array(1))) &&
                typeof globalThis.crypto === "undefined";
            })()
            """).toBool())
    }
}
