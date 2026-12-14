#if KEYLANE_LOCAL_STORE_TEST
import CryptoKit
import Foundation
import XCTest
@testable import KeylaneCore

private final class FixtureGitHub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    static let files = [
        "package.json": #"{"name":"demo","title":"Demo","author":"fixture","commands":[{"mode":"no-view","name":"hello","title":"Hello"}],"scripts":{"build":"node build.cjs"}}"#,
        ".npmrc": "offline=true\n",
        "build.cjs": "require('fs').writeFileSync('hello.js','module.exports=()=>true')"
    ]
    override func startLoading() {
        let url = request.url!
        let base = "https://api.github.com/repos/team/project"
        let revision = String(repeating: "a", count: 40)
        let parent = String(repeating: "b", count: 40)
        let child = String(repeating: "c", count: 40)
        let reply: Data
        func encode(_ value: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: value) }
        switch url.absoluteString {
        case base + "/commits/stable":
            reply = encode(["sha":revision,"commit":["tree":["sha":parent]]])
        case base + "/git/trees/" + parent:
            reply = encode(["sha":parent,"truncated":false,"tree":[["path":"example","type":"tree","sha":child]]])
        case base + "/git/trees/" + child + "?recursive=1":
            let files: [[String:Any]] = Self.files.map { path, text in
                let blob = Data("blob \(text.utf8.count)\0\(text)".utf8)
                let hash = Insecure.SHA1.hash(data: blob).map { String(format: "%02x", $0) }.joined()
                return ["path":path,"type":"blob","mode":"100644","sha":hash,"size":text.utf8.count]
            }
            reply = encode(["sha":child,"truncated":false,"tree":files])
        default:
            XCTAssertEqual(url.absoluteString,"https://raw.githubusercontent.com/team/project/" + revision + "/example/" + url.lastPathComponent)
            reply = Data((Self.files[url.lastPathComponent] ?? "").utf8)
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class TrialPackageGitHubTests: XCTestCase {
    func testSelectedFolderAndWorkspaceIdentity() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureGitHub.self]
        let catalog = RaycastPublicCatalog(session: URLSession(configuration: config))
        let repo = try TrialGitHubProject("https://github.com/team/project/tree/stable/example")
        XCTAssertEqual(try TrialGitHubProject("team/project").ref, "HEAD")
        XCTAssertNotEqual(try TrialGitHubProject("other/project/tree/stable/example").slug, repo.slug)
        XCTAssertNotEqual(try TrialGitHubProject("team/project").slug, repo.slug)
        for input in ["team/project/../example","https://invalid.test/team/project","team/project/tree/main/%2f","team/project?x"] {
            XCTAssertThrowsError(try TrialGitHubProject(input))
        }
        let snapshot = try await repo.resolve(catalog)
        XCTAssertEqual(snapshot.source.revision, String(repeating: "a", count: 40))
        XCTAssertEqual(Set(snapshot.files.map(\.path)), Set(FixtureGitHub.files.keys))
        for file in snapshot.files {
            let data = try await repo.load(file, from: snapshot, catalog: catalog)
            XCTAssertTrue(file.verifies(data))
            XCTAssertFalse(file.verifies(data + Data([0])))
        }
        guard ProcessInfo.processInfo.environment["KEYLANE_TEST_NPM_OFFLINE"] == "1" else { return }
        let package = try await TrialPackageInstaller.acquire(snapshot.source, via: .build(.npm, github: repo, snapshot: snapshot), catalog: catalog)
        XCTAssertEqual(package.metadata.name, repo.slug)
        XCTAssertEqual(Set(package.files.keys), ["package.json","src/hello.js","hello.js"])
        let selection = try RaycastStoreBuildDependencies(source: package, supportedRuntimeAPIVersions: ["2.15.1"], target: .macOSArm64)
        XCTAssertEqual(selection.localEntries.count, 1)
    }
}
#endif
