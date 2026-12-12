import CryptoKit
import XCTest
@testable import KeylaneCore

final class MacOSRendererProfileTests: XCTestCase {
    private let reactIntegrity = "sha512-QNhWdt7nrgVWWQG58QuGsAR3jv3Hbe4mb4vz7w2csnHavciZJgda1CPNaldF6eVxv90ud3jUXpKlHL69gO38yw=="
    private let fakeIntegrity = "sha512-" + Data(repeating: 1, count: 64).base64EncodedString()
    private func selection(react: String? = "19.3.1", integrity: String? = nil) throws -> RaycastStoreBuildDependencies {
        var deps = ["@raycast/api": "1.104.24"]
        var packages: [String: Any] = ["node_modules/@raycast/api": ["version": "1.104.24", "resolved": "https://registry.npmjs.org/@raycast/api/-/api-1.104.24.tgz", "integrity": fakeIntegrity]]
        if let react {
            deps["react"] = react
            packages["node_modules/react"] = ["version": react, "resolved": "https://registry.npmjs.org/react/-/react-\(react).tgz", "integrity": integrity ?? reactIntegrity]
        }
        packages[""] = ["dependencies": deps]
        let data = try JSONSerialization.data(withJSONObject: ["lockfileVersion": 3, "packages": packages])
        return try RaycastStoreBuildDependencies(plan: RaycastStoreDependencyPlan(lockJSON: data), dependencies: deps,
                                                 supportedRuntimeAPIVersions: ["1.104.24"], target: .macOSArm64)
    }
    private var reviewed: RaycastStoreSource { get throws {
        try .init(slug: "chmod-lookup", catalog: .init(revision: "d1e3f6e498147698d981c6a1d5be848b80a6c744", slugs: ["chmod-lookup"]))
    } }
    func testStoreAssemblyScopesRendererAndReceiptToPinnedTrial() throws {
        let slug = "visual-studio-code-recent-projects"
        let pinned = try RaycastStoreSource(slug: slug, catalog: .init(
            revision: "26ba75a7134b77d455eef3c294d7b6c93ad83f77", slugs: [slug]))
        let stale = try RaycastStoreSource(slug: slug, catalog: .init(
            revision: String(repeating: "a", count: 40), slugs: [slug]))
        let policy = try MacOSStoreBuildInstallationService.storePolicy()
        for other in [stale, try reviewed] {
            XCTAssertNil(policy.renderer.identity(for: other))
            XCTAssertEqual(policy.renderer.profile(for: other), .legacy)
        }
        XCTAssertThrowsError(try MacOSRendererInstallPolicy.react1931(for: stale))
        let locked = try selection()
        for source in [stale, pinned] {
            // A lock alone is insufficient. A trial also needs validated local view entries.
            XCTAssertThrowsError(try MacOSReviewedRaycastViewAdapter.stagingDependencies(
                for: source, target: .macOSArm64, selection: locked, rendererProfile: .react1931))
        }
        #if KEYLANE_LOCAL_STORE_TEST
        XCTAssertEqual(policy.manifest?.source, pinned)
        XCTAssertEqual(policy.renderer.identity(for: pinned), .react1931)
        XCTAssertEqual(policy.renderer.profile(for: pinned), .react1931)
        #else
        XCTAssertNil(policy.manifest)
        XCTAssertNil(policy.renderer.identity(for: pinned))
        XCTAssertEqual(policy.renderer.profile(for: pinned), .legacy)
        XCTAssertThrowsError(try MacOSRendererInstallPolicy.react1931(for: pinned))
        #endif
    }

    func testExactOptInStagesPinnedProfileWithoutChangingDefault() throws {
        let s = try selection()
        XCTAssertThrowsError(try MacOSReviewedRaycastViewAdapter.stagingDependencies(for: reviewed, target: .macOSArm64, selection: s))
        let result = try MacOSReviewedRaycastViewAdapter.stagingDependencies(for: reviewed, target: .macOSArm64, selection: s, rendererProfile: .react1931)
        XCTAssertTrue(result.usesRenderer)
        let nodes = Dictionary(uniqueKeysWithValues: result.archives.map { ($0.path, $0) })
        XCTAssertEqual(nodes["node_modules/react"]?.version, "19.3.1")
        XCTAssertEqual(nodes["node_modules/react"]?.integrity, reactIntegrity)
        XCTAssertEqual(nodes["node_modules/react-reconciler"]?.version, "0.33.0")
        XCTAssertEqual(nodes["node_modules/scheduler"]?.version, "0.27.0")
        let legacy = try MacOSReviewedRaycastViewAdapter.stagingDependencies(for: reviewed, target: .macOSArm64, selection: selection(react: nil))
        XCTAssertEqual(legacy.archives.first { $0.path == "node_modules/react" }?.version, "19.0.0")
    }
    func testOptInRejectsWrongIdentityAndUnreviewedSource() throws {
        for s in [try selection(react: nil), try selection(react: "19.3.0"), try selection(integrity: fakeIntegrity)] {
            XCTAssertThrowsError(try MacOSReviewedRaycastViewAdapter.stagingDependencies(for: reviewed, target: .macOSArm64, selection: s, rendererProfile: .react1931))
        }
        let source = try RaycastStoreSource(slug: "zed-recent-projects", catalog: .init(revision: "26ba75a7134b77d455eef3c294d7b6c93ad83f77", slugs: ["zed-recent-projects"]))
        XCTAssertThrowsError(try MacOSReviewedRaycastViewAdapter.stagingDependencies(for: source, target: .macOSArm64, selection: selection(), rendererProfile: .react1931))
    }

    func testOptInPropagatesThroughRealBuildProject() async throws {
        guard let archiveRoot = ProcessInfo.processInfo.environment["KEYLANE_RENDERER_PROFILE_FIXTURES"] else { throw XCTSkip("Set pinned renderer fixture archives") }
        let deps = ["@raycast/api": "1.104.24", "react": "19.3.1"]
        let lock: [String: Any] = ["lockfileVersion": 3, "packages": ["": ["dependencies": deps],
            "node_modules/@raycast/api": ["version": "1.104.24", "resolved": "https://registry.npmjs.org/@raycast/api/-/api-1.104.24.tgz", "integrity": fakeIntegrity],
            "node_modules/react": ["version": "19.3.1", "resolved": "https://registry.npmjs.org/react/-/react-19.3.1.tgz", "integrity": reactIntegrity]]]
        let manifest = try JSONSerialization.data(withJSONObject: ["name":"chmod-lookup", "author":"taha_harradi", "title":"Fixture", "platforms":["macOS"], "commands":[["name":"chmod", "title":"Fixture", "mode":"view", "arguments":[["name":"input", "type":"text", "required":false]]]], "dependencies":deps])
        let entry = Data(#"import { Detail } from '@raycast/api'; export default function Command() { return <Detail markdown="profile-ok" />; }"#.utf8)
        let files = ["package.json":manifest, "package-lock.json":try JSONSerialization.data(withJSONObject:lock), "src/chmod.tsx":entry]
        let source = try reviewed
        let tree = files.map { path, body -> [String: Any] in
            let digest = Insecure.SHA1.hash(data: Data("blob \(body.count)\0".utf8) + body).map { String(format:"%02x",$0) }.joined()
            return ["path":path,"sha":digest,"size":body.count,"mode":"100644","type":"blob"]
        }
        let inventory = tree + [["path":"src","sha":source.revision,"mode":"040000","type":"tree"]]
        let snapshot = try RaycastStoreSnapshot(source: source, treeSHA: source.revision, recursiveTreeJSON: JSONSerialization.data(withJSONObject:["sha":source.revision,"truncated":false,"tree":inventory]))
        let package = try RaycastStoreSourcePackage(snapshot:snapshot,files:files)
        let selected = try RaycastStoreBuildDependencies(source:package,supportedRuntimeAPIVersions:["1.104.24"],target:.macOSArm64)
        let staging = try MacOSReviewedRaycastViewAdapter.stagingDependencies(for:source,target:.macOSArm64,selection:selected,rendererProfile:.react1931)
        let archives = try Dictionary(uniqueKeysWithValues:staging.archives.map { node in (node.path, try Data(contentsOf:URL(fileURLWithPath:archiveRoot).appendingPathComponent(node.path+".tgz"))) })
        let project = try RaycastStoreBuildProject(source:package,supportedRuntimeAPIVersions:["1.104.24"],tarballs:archives,target:.macOSArm64,rendererProfile:.react1931)
        if let stage = ProcessInfo.processInfo.environment["KEYLANE_RENDERER_PROFILE_STAGE"] {
            let root = URL(fileURLWithPath: stage, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            for file in project.files {
                let dest = root.appendingPathComponent(file.path)
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.body.write(to: dest, options: .withoutOverwriting)
            }
        }
        let runtime = String(repeating:"b",count:64)
        let buildRecipe = try MacOSExtensionBuild.Recipe(compilerSHA256:String(repeating:"1",count:64),helperSHA256:String(repeating:"2",count:64))
        let signingKey = P256.Signing.PrivateKey()
        let binding = try MacOSReviewedManifestIdentity(source:source,author:"taha_harradi",manifestName:"chmod-lookup",manifestSHA256:MacOSExtensionBuild.hash(manifest))
        let policy = RaycastStoreArtifactSeal.Recipe(identifier:"fixture",runtimeDigest:runtime,qualifiedAPIVersions:["1.104.24"],buildRecipe:buildRecipe,rendererIdentity:.react1931,manifestIdentity:binding)
        let seal = try RaycastStoreArtifactSeal(publicKey:signingKey.publicKey,recipe:policy)
        let paths = Set(project.files.map(\.path).filter { $0.hasPrefix("src/") || $0.hasPrefix("assets/") })
        let manifestValue = try MacOSReviewedRaycastCommand.manifest(data:manifest,files:paths,source:source,apiVersion:"1.104.24")
        let command = try XCTUnwrap(manifestValue.commands.first)
        XCTAssertTrue(MacOSStoreBuildInstallationService.acceptsManifestIdentity(source:source,manifest:manifestValue,bytes:manifest,binding:binding))
        XCTAssertTrue(MacOSStoreBuildInstallationService.acceptsManifestIdentity(source:source,manifest:manifestValue,bytes:manifest,binding:nil))
        XCTAssertFalse(MacOSStoreBuildInstallationService.acceptsManifestIdentity(source:source,manifest:manifestValue,bytes:manifest + Data(" ".utf8),binding:binding))
        let aliasData = try JSONSerialization.data(withJSONObject: ["name":"fictional-name", "author":"taha_harradi", "title":"Fixture", "platforms":["macOS"], "commands":[["name":"chmod", "title":"Fixture", "mode":"view", "arguments":[["name":"input", "type":"text", "required":false]]]]])
        let aliasManifest = try RaycastExtensionManifest.readStoreManifest(aliasData,files:paths)
        let aliasBinding = try MacOSReviewedManifestIdentity(source:source,author:"taha_harradi",manifestName:"fictional-name",manifestSHA256:MacOSExtensionBuild.hash(aliasData))
        XCTAssertFalse(MacOSStoreBuildInstallationService.acceptsManifestIdentity(source:source,manifest:aliasManifest,bytes:aliasData,binding:aliasBinding),"binding must not authorize an unreviewed command ID")

        let grants = [command.id:Set(["view.render", "clipboard.write"])]
        let plan = try MacOSReviewedRaycastViewAdapter.installationPlan(project:project,manifest:manifestValue,commandGrants:grants)
        let compiled = Data("synthetic inert bundle".utf8)
        let request = try MacOSExtensionBuild.Request(recipe:buildRecipe,plan:plan)
        let artifact = try MacOSExtensionBuild.Artifact(request:request,reply:.init(id:request.id,recipeDigest:buildRecipe.digest,projectDigest:plan.digest,commands:[.init(path:command.entry,body:compiled)]))
        let projectDigest = try StoreRuntimeBridge.projectDigest(entry:command.entry,files:project.files.map { .init(path:$0.path,body:$0.body) })
        let installation = UUID()
        let built = StoreRuntimeBridge.BuiltCommand(receipt:.init(provenance:.init(installation:.init(id:installation.uuidString,generation:0),entry:command.entry,projectDigest:projectDigest,runtimeDigest:runtime),artifactDigest:MacOSExtensionBuild.hash(compiled)),artifact:compiled)
        let issued = try seal.issue(source:source,installationID:installation,project:project,built:[built],capabilities:grants[command.id]!,commandCapabilities:grants,buildArtifact:artifact,sign:{ try signingKey.signature(for:$0) })
        _ = try seal.verify(bytes:issued.bytes,source:source,installationID:installation)
        struct Envelope: Codable { var schema:Int; var payload:Data; var signature:Data }
        let envelope = try JSONDecoder().decode(Envelope.self,from:issued.bytes)
        XCTAssertEqual(envelope.schema,4)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with:envelope.payload) as? [String:Any])
        let identity = try XCTUnwrap(payload["rendererIdentity"] as? [String:Any])
        XCTAssertEqual(identity["profile"] as? String,"react-19.3.1-v1")
        let build = try XCTUnwrap(payload["build"] as? [String:Any])
        let signedInventory = try XCTUnwrap(build["inventory"] as? [String:Any])
        XCTAssertEqual(signedInventory["projectDigest"] as? String,try plan.digest)
        let installPolicy = try MacOSRendererInstallPolicy.react1931(for:source)
        XCTAssertEqual(installPolicy.identity(for:source), .react1931)
        let other = try RaycastStoreSource(slug:"zed-recent-projects",catalog:.init(revision:"26ba75a7134b77d455eef3c294d7b6c93ad83f77",slugs:["zed-recent-projects"]))
        XCTAssertNil(installPolicy.identity(for:other))
        XCTAssertThrowsError(try MacOSRendererInstallPolicy.react1931(for:other))
        let otherRevision = try RaycastStoreSource(slug:source.slug,catalog:.init(revision:String(repeating:"f",count:40),slugs:[source.slug]))
        XCTAssertNil(installPolicy.identity(for:otherRevision))
        XCTAssertThrowsError(try MacOSRendererInstallPolicy.react1931(for:otherRevision))
        let fixtureService = RendererFixtureInstaller(policy:installPolicy,seal:seal,key:signingKey,artifact:artifact,command:command,grants:grants,runtime:runtime)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let backend = try RaycastStoreInstallCoordinator(root:root,service:fixtureService,anchor:RendererFixtureAnchor()) { _,_ in project }
        let staged = try await backend.prepare(source)
        do { _ = try await backend.prepare(source); XCTFail("existing stage must not be reused across policies") }
        catch { XCTAssertEqual(error as? RaycastStoreInstaller.Failure, .invalidArtifact) }
        let installed = try await backend.install(staged)
        do { _ = try await backend.prepareUpdate(source,replacing:installed); XCTFail("profile migration requires explicit policy") }
        catch { XCTAssertEqual(error as? RaycastStoreInstaller.Failure, .invalidArtifact) }
        for bad in [
            try MacOSReviewedManifestIdentity(source:source,author:"other-owner",manifestName:"chmod-lookup",manifestSHA256:MacOSExtensionBuild.hash(manifest)),
            try MacOSReviewedManifestIdentity(source:source,author:"taha_harradi",manifestName:"wrong-name",manifestSHA256:MacOSExtensionBuild.hash(manifest)),
            try MacOSReviewedManifestIdentity(source:source,author:"taha_harradi",manifestName:"chmod-lookup",manifestSHA256:String(repeating:"0",count:64))
        ] {
            XCTAssertFalse(MacOSStoreBuildInstallationService.acceptsManifestIdentity(source:source,manifest:manifestValue,bytes:manifest,binding:bad))
            let badPolicy = RaycastStoreArtifactSeal.Recipe(identifier:"fixture",runtimeDigest:runtime,qualifiedAPIVersions:["1.104.24"],buildRecipe:buildRecipe,rendererIdentity:.react1931,manifestIdentity:bad)
            let badSeal = try RaycastStoreArtifactSeal(publicKey:signingKey.publicKey,recipe:badPolicy)
            XCTAssertThrowsError(try badSeal.verify(bytes:issued.bytes,source:source,installationID:installation))
            var calledSigner = false
            XCTAssertThrowsError(try badSeal.issue(source:source,installationID:installation,project:project,built:[built],capabilities:grants[command.id]!,commandCapabilities:grants,buildArtifact:artifact,sign:{ data in calledSigner = true; return try signingKey.signature(for:data) }))
            XCTAssertFalse(calledSigner)
        }
        XCTAssertThrowsError(try MacOSReviewedManifestIdentity(source:otherRevision,author:"taha_harradi",manifestName:"chmod-lookup",manifestSHA256:MacOSExtensionBuild.hash(manifest)))
        XCTAssertThrowsError(try seal.verify(bytes:issued.bytes,source:otherRevision,installationID:installation))
        let legacyPolicy = RaycastStoreArtifactSeal.Recipe(identifier:"fixture",runtimeDigest:runtime,qualifiedAPIVersions:["1.104.24"],buildRecipe:buildRecipe)
        let legacySeal = try RaycastStoreArtifactSeal(publicKey:signingKey.publicKey,recipe:legacyPolicy)
        XCTAssertThrowsError(try legacySeal.verify(bytes:issued.bytes,source:source,installationID:installation))
        XCTAssertThrowsError(try legacySeal.issue(source:source,installationID:installation,project:project,built:[built],capabilities:grants[command.id]!,commandCapabilities:grants,buildArtifact:artifact,sign:{ try signingKey.signature(for:$0) }))
        XCTAssertThrowsError(try seal.issue(source:source,installationID:installation,project:project,built:[built],capabilities:grants[command.id]!,buildArtifact:artifact,sign:{ try signingKey.signature(for:$0) }))
        var wrong = payload
        wrong.removeValue(forKey:"rendererIdentity")
        let stripped = try JSONSerialization.data(withJSONObject:wrong,options:[.sortedKeys,.withoutEscapingSlashes])
        let resign = try signingKey.signature(for:Data("keylane-store-renderer-profile-v4\0".utf8)+stripped)
        let tampered = try JSONEncoder().encode(Envelope(schema:4,payload:stripped,signature:resign.rawRepresentation))
        XCTAssertThrowsError(try seal.verify(bytes:tampered,source:source,installationID:installation))
        for mutatePin in [false, true] {
            var altered = payload
            var changedIdentity = identity
            if mutatePin {
                var archives = try XCTUnwrap(identity["archives"] as? [[String:Any]])
                archives[0]["integrity"] = "sha512-invalid"
                changedIdentity["archives"] = archives
            } else { changedIdentity["profile"] = "unreviewed-profile" }
            altered["rendererIdentity"] = changedIdentity
            let body = try JSONSerialization.data(withJSONObject:altered,options:[.sortedKeys,.withoutEscapingSlashes])
            let signature = try signingKey.signature(for:Data("keylane-store-renderer-profile-v4\0".utf8)+body)
            let signedWrong = try JSONEncoder().encode(Envelope(schema:4,payload:body,signature:signature.rawRepresentation))
            XCTAssertThrowsError(try seal.verify(bytes:signedWrong,source:source,installationID:installation))
        }
        let downgraded = try JSONEncoder().encode(Envelope(schema:3,payload:envelope.payload,signature:envelope.signature))
        XCTAssertThrowsError(try seal.verify(bytes:downgraded,source:source,installationID:installation))
        XCTAssertNotNil(project.files.first { $0.path == "node_modules/react/package.json" })
        let react = try XCTUnwrap(project.files.first { $0.path == "node_modules/react/package.json" })
        XCTAssertEqual((try JSONSerialization.jsonObject(with:react.body) as? [String:Any])?["version"] as? String,"19.3.1")
        XCTAssertNotNil(project.files.first { $0.path == "node_modules/react-reconciler/package.json" })
        XCTAssertNotNil(project.files.first { $0.path == "node_modules/scheduler/package.json" })
        XCTAssertThrowsError(try RaycastStoreBuildProject(source:package,supportedRuntimeAPIVersions:["1.104.24"],tarballs:archives,target:.macOSArm64))
    }
}


private final class RendererFixtureAnchor: RaycastStoreRegistryAnchor, @unchecked Sendable {
    private let lock = NSLock()
    private var head: String?
    func verify(expectedDigest: String?) throws { try lock.withLock { guard head == expectedDigest else { throw RaycastStoreDiskRegistry.Failure.anchor } } }
    func advance(previousDigest: String?, to nextDigest: String) throws { try lock.withLock { guard head == previousDigest else { throw RaycastStoreDiskRegistry.Failure.anchor }; head = nextDigest } }
}

private final class RendererFixtureInstaller: RaycastStoreInstallationService, MacOSRendererInstallPolicyProviding, @unchecked Sendable {
    let rendererInstallPolicy: MacOSRendererInstallPolicy
    let seal: RaycastStoreArtifactSeal
    let key: P256.Signing.PrivateKey
    let artifact: MacOSExtensionBuild.Artifact
    let command: RaycastExtensionManifest.Command
    let grants: [String:Set<String>]
    let runtime: String
    var buildTarget: RaycastStoreBuildDependencies.Target { .macOSArm64 }
    init(policy: MacOSRendererInstallPolicy, seal: RaycastStoreArtifactSeal, key: P256.Signing.PrivateKey,
         artifact: MacOSExtensionBuild.Artifact, command: RaycastExtensionManifest.Command, grants: [String:Set<String>], runtime: String) {
        self.rendererInstallPolicy=policy;self.seal=seal;self.key=key;self.artifact=artifact;self.command=command;self.grants=grants;self.runtime=runtime
    }
    func qualifiedAPIVersions() async throws -> Set<String> { ["1.104.24"] }
    func build(project: RaycastStoreBuildProject, source: RaycastStoreSource, installationID: UUID) async throws -> RaycastStoreInstallCoordinator.BuiltArtifact {
        guard project.rendererIdentity == rendererInstallPolicy.identity(for:source) else { throw RaycastStoreArtifactSeal.Failure.recipe }
        let data = try XCTUnwrap(artifact.commands.first?.body)
        let projectDigest = try StoreRuntimeBridge.projectDigest(entry:command.entry,files:project.files.map { .init(path:$0.path,body:$0.body) })
        let built = StoreRuntimeBridge.BuiltCommand(receipt:.init(provenance:.init(installation:.init(id:installationID.uuidString,generation:0),entry:command.entry,projectDigest:projectDigest,runtimeDigest:runtime),artifactDigest:MacOSExtensionBuild.hash(data)),artifact:data)
        return try seal.issue(source:source,installationID:installationID,project:project,built:[built],capabilities:grants[command.id]!,commandCapabilities:grants,buildArtifact:artifact,sign:{try self.key.signature(for:$0)})
    }
    func verify(bytes:Data,source:RaycastStoreSource,installationID:UUID) throws -> RaycastStoreTrustedDescription { try seal.verify(bytes:bytes,source:source,installationID:installationID) }
    func revoke(installationID: UUID, before generation: UInt64) async throws {}
    func readiness(_ context: RaycastStoreInstallCoordinator.RunContext) async throws -> RaycastStoreLaunchReadiness { .runtimeUnavailable }
    func runCurrent(_ context: RaycastStoreInstallCoordinator.RunContext) async throws { throw RaycastStoreInstaller.Failure.launchBlocked }
}
