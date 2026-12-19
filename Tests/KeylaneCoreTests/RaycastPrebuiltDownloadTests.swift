import Foundation
import XCTest
@testable import KeylaneCore

private final class SyntheticStore: URLProtocol {
    #if KEYLANE_LOCAL_STORE_TEST
    static let package = RaycastPrebuiltZIPTests.archive(program: "module.exports = async () => {};")
    #else
    static let package = Data([80, 75, 3, 4])
    #endif
    static let archive = "https://extensions.raycast-releases.com/fixture?verify=test"
    static let listing = """
    {"name":"fixture","owner":{"handle":"team"},"author":{"handle":"writer"},
     "kill_listed_at":0,"status":"active","listed":true,"access":"public",
     "platforms":["macOS"],"download_url":"\(archive)"}
    """
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        var headers = [String: String]()
        var code = 200
        let body: Data
        switch url.absoluteString {
        case "https://www.raycast.com/api/v1/extensions/team/fixture":
            body = Data(Self.listing.utf8)
        case "https://www.raycast.com/frontend_api/extensions/search?q=fixture&page=1&platform=macOS":
            body = Data("{\"data\":[\(Self.listing)]}".utf8)
        case Self.archive: body = Self.package
        case "https://www.raycast.com/api/v1/extensions/team/redirect":
            code = 302
            headers["Location"] = "https://example.invalid/"
            body = Data()
        case "https://www.raycast.com/api/v1/extensions/team/large":
            headers["Content-Length"] = "33554433"
            body = Data()
        default:
            XCTFail("Unexpected request")
            code = 404
            body = Data()
        }
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class RaycastPrebuiltDownloadTests: XCTestCase {
    private func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SyntheticStore.self]
        return config
    }

    func testOwnerLookupAndExactSearchReturnArchiveBytes() async throws {
        for owner in ["team", nil] {
            let bytes = try await RaycastPrebuiltDownload.fetch(slug: "fixture", owner: owner, configuration: configuration())
            XCTAssertEqual(bytes, SyntheticStore.package)
            #if KEYLANE_LOCAL_STORE_TEST
            let inbox = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: inbox) }
            let item = try RaycastPrebuiltZIP.install(bytes, slug: "fixture", into: inbox)
            let plan = try RaycastPrebuiltLaunch.prepare(inbox.appendingPathComponent(item.name))
            XCTAssertEqual(plan.commands.map { $0.name }, ["show"])
            let source = try RaycastStoreSource(slug: "fixture", catalog: .init(revision: String(repeating: "a", count: 40), slugs: ["fixture"]))
            let package = try await TrialPackageInstaller.acquire(source, via: .official(owner: owner),
                catalog: RaycastPublicCatalog(), configuration: configuration())
            XCTAssertEqual(package.files["show.js"], Data("module.exports = async () => {};".utf8))
            let selection = try RaycastStoreBuildDependencies(source: package, supportedRuntimeAPIVersions: ["2.15.1"], target: .macOSArm64)
            XCTAssertEqual(selection.localEntries.map { $0.mode }, [.noView])
            #endif
        }
    }

    func testOnlyExactActivePublicListings() throws {
        for (old, new) in [("fixture","other"), ("team","writer"), ("active","removed"), ("public","private"),
                           ("macOS","Windows"), ("true","false"), ("\":0","\":1")] {
            let data = Data(SyntheticStore.listing.replacingOccurrences(of: old, with: new).utf8)
            XCTAssertThrowsError(try RaycastPrebuiltDownload.resolve(data, slug: "fixture", owner: "team"))
        }
        let listing = SyntheticStore.listing
        let duplicate = Data("{\"data\":[\(listing),\(listing)]}".utf8)
        XCTAssertThrowsError(try RaycastPrebuiltDownload.resolve(duplicate, slug: "fixture", owner: nil))
    }

    func testReleaseOriginAndToken() {
        for (old, new) in [("https:", "http:"), (".com/", ".com.invalid/"), (".com/", ".com:443/"),
                           ("//", "//user@"), ("fixture","../fixture"), ("fixture","%2F"),
                           ("verify=test","verify="), ("verify=test","verify=test#other")] {
            XCTAssertThrowsError(try RaycastPrebuiltDownload.approvedURL(SyntheticStore.archive.replacingOccurrences(of: old, with: new)))
        }
    }

    func testRedirectAndBothLengthChecks() async throws {
        for (slug, expected) in [("redirect", RaycastPrebuiltDownload.Failure.response), ("large", .oversized), ("..", .identity)] {
            do {
                _ = try await RaycastPrebuiltDownload.fetch(slug: slug, owner: "team", configuration: configuration())
                XCTFail("Unexpected download")
            } catch let failure as RaycastPrebuiltDownload.Failure { XCTAssertEqual(failure, expected) }
        }
        let session = URLSession(configuration: configuration())
        defer { session.invalidateAndCancel() }
        do {
            _ = try await RaycastPrebuiltDownload.read(URL(string: SyntheticStore.archive)!, session: session, limit: 3)
            XCTFail("Exceeded streaming cap")
        } catch let failure as RaycastPrebuiltDownload.Failure { XCTAssertEqual(failure, .oversized) }
    }
}
