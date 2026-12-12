#if KEYLANE_LOCAL_STORE_TEST
import Foundation
import XCTest
@testable import KeylaneCore

final class RaycastPrebuiltSessionTests: XCTestCase {
    typealias Build = MacOSExtensionBuild
    private struct Fixture: Build.Service {
        let recipe: Build.Recipe
        var helper: URL?
        var mutate: URL?
        func verifiedRecipe() throws -> Build.Recipe { recipe }
        func cancel(_ requestID: UUID) {}
        func compile(_ request: Build.Request) async throws -> Build.Reply {
            if let mutate { try Data("changed".utf8).write(to: mutate) }
            if let helper {
                let result = try MacOSOwnedHelperProcess().run(helper: helper, input: request.encoded(),
                                                               timeout: .seconds(30), outputLimit: 16 << 20)
                return try JSONDecoder().decode(Build.Reply.self, from: result)
            }
            return try .init(id: request.id, recipeDigest: request.recipe.digest, projectDigest: request.plan.digest,
                             commands: [.init(path: "src/quiet.js", body: Data("compiled".utf8))])
        }
    }

    private let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
    private var source: URL { root.appendingPathComponent("example") }
    private var file: URL { source.appendingPathComponent("quiet.js") }
    private let owner = UUID()
    private let script = #"const {showToast}=require("@raycast/api"); module.exports=async()=>await showToast({title:"TRIAL OK"});"#

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = #"{"name":"example","title":"Example","author":"fixture","commands":[{"name":"quiet","title":"Quiet","mode":"no-view"},{"name":"other","title":"Other","mode":"view"}]}"#
        try Data(manifest.utf8).write(to: source.appendingPathComponent("package.json"))
        try Data(script.utf8).write(to: file)
        try Data("module.exports=()=>null".utf8).write(to: source.appendingPathComponent("other.js"))
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func build(mutate: URL? = nil, helper: URL? = nil) async throws -> RaycastPrebuiltSession {
        let recipe = try Build.Recipe(
            compilerSHA256: Build.hash(helper == nil ? Data() : try Data(contentsOf: root.appendingPathComponent("esbuild"))),
            helperSHA256: Build.hash(try helper.map { try Data(contentsOf: $0) } ?? Data()))
        let builder = try Build.Coordinator(expected: recipe, service: Fixture(recipe: recipe, helper: helper, mutate: mutate))
        return try await RaycastPrebuiltSession.build(source, owner: owner, using: builder, verify: {})
    }

    func testSessionBindsBackendEntryAndRevocation() async throws {
        let session = try await build()
        XCTAssertEqual(try session.program(for: "quiet", owner: owner), "compiled")
        XCTAssertThrowsError(try session.program(for: "other", owner: owner))
        XCTAssertThrowsError(try session.program(for: "quiet", owner: UUID()))
        session.revoke()
        XCTAssertThrowsError(try session.program(for: "quiet", owner: owner))
    }

    func testChangedSnapshotCannotStartOrResume() async throws {
        do {
            _ = try await build(mutate: file)
            XCTFail("package changed while compiling")
        } catch Build.Failure.stale {}
        try Data(script.utf8).write(to: file)
        let session = try await build()
        try Data("changed".utf8).write(to: file)
        XCTAssertThrowsError(try session.program(for: "quiet", owner: owner))
        try Data(script.utf8).write(to: file)
        XCTAssertThrowsError(try session.checkCurrent())
    }

    func testCompiledTrialReturnsOnlyToast() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["PREBUILT_DEBUG_PRODUCTS"], let compiler = env["PREBUILT_ESBUILD"] else {
            throw XCTSkip("requires isolated debug helpers and esbuild")
        }
        let products = URL(fileURLWithPath: path)
        let helper = root.appendingPathComponent("keylane-extension-build")
        try FileManager.default.copyItem(at: products.appendingPathComponent(helper.lastPathComponent), to: helper)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: compiler), to: root.appendingPathComponent("esbuild"))
        let session = try await build(helper: helper)
        let program = try session.program(for: "quiet", owner: owner)
        let input = try MacOSRestrictedNoViewDriver.prebuiltRequest(source: program)
        let output = try MacOSOwnedHelperProcess().run(helper: products.appendingPathComponent("keylane-extension-run"),
                                                       input: input, timeout: .seconds(5), outputLimit: 192 << 10)
        XCTAssertEqual(try MacOSRestrictedNoViewDriver.decodePrebuiltReply(output), "TRIAL OK")
    }
}
#endif
