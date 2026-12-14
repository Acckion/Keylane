import Foundation
import XCTest
@testable import KeylaneCore

private final class CatalogProtocol: URLProtocol {
    static var responses: [String: (Int, Data)] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (code, data) = Self.responses[request.url!.absoluteString] ?? (404, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class RaycastPublicCatalogTests: XCTestCase {
    private let sha = String(repeating: "a", count: 40)
    private let tree = String(repeating: "b", count: 40)
    private let api = "https://api.github.com/repos/raycast/extensions"
    private func catalog() -> RaycastPublicCatalog {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CatalogProtocol.self]
        return RaycastPublicCatalog(session: URLSession(configuration: config))
    }
    private func reply(_ url: String, _ json: String, code: Int = 200) {
        CatalogProtocol.responses[url] = (code, Data(json.utf8))
    }
    override func setUp() { CatalogProtocol.responses = [:] }

    @MainActor func testInterruptedSettingsCleanupPreservesSharedIDsAndRetries() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let raw = #"{"name":"demo","author":"fixture","title":"Fixture","commands":[{"name":"keep","title":"Keep","mode":"no-view"},{"name":"gone","title":"Gone","mode":"no-view"}]}"#
        let manifest = try RaycastExtensionManifest.readStoreManifest(Data(raw.utf8), files: ["src/keep.js","src/gone.js"])
        let receipt = RaycastStoreInstallation(id: UUID(), source: try .init(slug: "demo", catalog: .init(revision: sha, slugs: ["demo"])),
            generation: 7, manifest: manifest, enabled: true)
        func journal(_ profile: String = "current") -> ExtensionCommandCleanup {
            .init(defaults: defaults, profile: profile)
        }
        journal().stage(receipt)
        journal("other").replay(keeping: []) { _ in XCTFail("wrong profile"); return true }
        let retained = manifest.commands[0].id
        var calls = 0
        for result in [false, true, true] {
            journal().replay(keeping: [retained]) { ids in
                XCTAssertEqual(ids, [manifest.commands[1].id])
                calls += 1
                return result
            }
        }
        XCTAssertEqual(calls, 2)
    }

    func testPendingUpdatesUseOnlyVerifiedLocalCandidatesWhenDirectoryUnavailable() async throws {
        let service = catalog() // URLProtocol returns 404 for every directory request.
        let raw = #"{"name":"demo","author":"fixture","title":"Fixture","commands":[{"name":"hello","title":"Hello","mode":"no-view"}]}"#
        let manifest = try RaycastExtensionManifest.readStoreManifest(Data(raw.utf8), files: ["src/hello.js"])
        func receipt(_ slug: String, pending: Bool = true) throws -> RaycastStoreInstallation {
            .init(id: UUID(), source: try .init(slug: slug, catalog: .init(revision: sha, slugs: [slug])),
                  generation: 7, manifest: manifest, enabled: false, pendingOperation: pending)
        }
        let interrupted = try receipt("demo")
        let target = try RaycastStoreSource(slug: "demo", catalog: .init(revision: tree, slugs: ["demo"]))
        let mixed = try [interrupted, receipt("missing"), receipt("wrong"), receipt("error"), receipt("active", pending: false)]
        let plan = try await service.updatePlan(for: mixed) { current in
            XCTAssertTrue(current.pendingOperation)
            switch current.source.slug {
            case "demo", "wrong": return target
            case "error": throw CocoaError(.fileReadCorruptFile)
            default: return nil
            }
        }
        XCTAssertEqual(plan.all.map { $0.target }, [target])
        XCTAssertEqual(plan.one(interrupted.id)?.replacing.generation, 7)
        XCTAssertEqual(plan.unchecked, ["missing", "wrong", "error", "active"])
        let duplicate = try await service.updatePlan(for: [interrupted, try receipt("demo", pending: false)]) { _ in
            XCTFail("Ambiguous receipt must not be considered for recovery")
            return target
        }
        XCTAssertTrue(duplicate.all.isEmpty)
        XCTAssertEqual(duplicate.unchecked, ["demo"])
        let pendingOnly = try await service.updatePlan(for: [interrupted]) { _ in nil }
        XCTAssertTrue(pendingOnly.all.isEmpty)
        XCTAssertEqual(pendingOnly.unchecked, ["demo"])
    }

    @MainActor func testUpdatePlanRequiresNewerChangedReviewedSubtreesAndUniqueReceipts() async throws {
        let service = catalog()
        let head = try XCTUnwrap(MacOSReviewedRaycastCommand.entry(forSlug: "silent-mention")).revision
        let folder = String(repeating: "c", count: 40)
        let names = ["silent-mention", "lorem-ipsum", "uuid-generator"]
        let comparison = api + "/compare/\(sha)...\(head)?per_page=1"
        func compare(_ merge: String) {
            reply(comparison, #"{"status":"ahead","ahead_by":2,"behind_by":0,"base_commit":{"sha":"\#(sha)"},"merge_base_commit":{"sha":"\#(merge)"}}"#)
        }
        func directory(_ revision: String, _ parent: String, _ changed: String) {
            reply(api + "/git/trees/" + revision, #"{"truncated":false,"tree":[{"type":"tree","path":"extensions","sha":"\#(parent)"}]}"#)
            let rows = names.map { name in
                let hash = name == "uuid-generator" ? sha : changed
                return #"{"type":"tree","path":"\#(name)","sha":"\#(hash)"}"#
            }
            reply(api + "/git/trees/" + parent, #"{"truncated":false,"tree":[\#(rows.joined(separator: ","))]}"#)
        }
        func details(_ slug: String, name: String? = nil, author: String = "fixture", platform: String = "macOS") {
            reply("https://raw.githubusercontent.com/raycast/extensions/\(head)/extensions/\(slug)/package.json",
                  #"{"title":"Fixture","name":"\#(name ?? slug)","author":"\#(author)","platforms":["\#(platform)"],"commands":[]}"#)
        }
        func receipt(_ slug: String, name: String? = nil, pending: Bool = false) throws -> RaycastStoreInstallation {
            let raw = #"{"name":"\#(name ?? slug)","author":"fixture","title":"Fixture","commands":[{"name":"hello","title":"Hello","mode":"no-view"}]}"#
            let manifest = try RaycastExtensionManifest.readStoreManifest(Data(raw.utf8), files: ["src/hello.js"])
            return .init(id: UUID(), source: try .init(slug: slug, catalog: .init(revision: sha, slugs: [slug])),
                         generation: 9, manifest: manifest, enabled: false, pendingOperation: pending)
        }
        reply(api + "/git/ref/heads/main", #"{"object":{"sha":"\#(head)"}}"#)
        directory(head, folder, head)
        directory(sha, tree, sha)
        compare(sha)
        details(names[0])
        details(names[1])
        let index = try await service.loadIndex()
        let receipts = try names.map { try receipt($0) }
        let plan = try await service.updatePlan(for: receipts, in: index)
        XCTAssertEqual(plan.all.map { $0.target.slug }, ["lorem-ipsum", "silent-mention"])
        XCTAssertTrue(plan.unchecked.isEmpty)
        XCTAssertEqual(plan.one(receipts[0].id)?.target.revision, head)
        XCTAssertEqual(plan.one(receipts[0].id)?.replacing.generation, 9)
        XCTAssertNil(plan.one(receipts[2].id))
        let interrupted = try receipt(names[1], pending: true)
        let pinned = try RaycastStoreSource(slug: names[1], catalog: .init(revision: tree, slugs: names))
        let mixed = try await service.updatePlan(for: [receipts[0], interrupted]) { _ in pinned }
        XCTAssertEqual(mixed.all.map { $0.target.slug }, ["lorem-ipsum", "silent-mention"])
        XCTAssertEqual(mixed.one(interrupted.id)?.target, pinned)
        XCTAssertEqual(mixed.one(receipts[0].id)?.target.revision, head)
        XCTAssertTrue(mixed.unchecked.isEmpty)
        typealias Plan = RaycastPublicCatalog.UpdatePlan
        var order = [String]()
        let batch = await Plan.run(plan.all, whileCurrent: { true }) { item in
            order.append(item.target.slug)
            await Task.yield()
            XCTAssertEqual(order.last, item.target.slug)
            return item.target.slug == names[0]
        }
        XCTAssertEqual(order, ["lorem-ipsum", "silent-mention"])
        XCTAssertEqual(batch, .init(succeeded: 1, failed: 1, skipped: 0))
        let single = try XCTUnwrap(plan.one(receipts[0].id))
        let one = await Plan.run([single], whileCurrent: { true }) { $0.target.slug == names[0] }
        XCTAssertEqual(one, .init(succeeded: 1, failed: 0, skipped: 0))
        var current = true
        let stopped = await Plan.run(plan.all, whileCurrent: { current }) { _ in
            current = false
            return true
        }
        XCTAssertEqual(stopped, .init(succeeded: 1, failed: 0, skipped: 1))
        let ambiguous = try await service.updatePlan(for: [receipts[0], try receipt(names[0]),
            try receipt(names[1], pending: true), try receipt("outside")], in: index)
        XCTAssertTrue(ambiguous.all.isEmpty)
        XCTAssertEqual(ambiguous.unchecked, [names[0], names[1], "outside"])
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await service.updatePlan(for: receipts, in: index)
        }
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled check must not return a plan")
        } catch is CancellationError {}
        // Package names may differ from their repository directory.
        let renamed = try receipt(names[0], name: "package-name")
        let mismatch = try await service.updatePlan(for: [renamed], in: index)
        XCTAssertEqual(mismatch.unchecked, [names[0]])
        details(names[0], name: "package-name")
        let verified = try await service.updatePlan(for: [renamed], in: index)
        XCTAssertEqual(verified.one(renamed.id)?.target.slug, names[0])
        details(names[0], author: "other")
        details(names[1], platform: "Windows")
        let rejected = try await service.updatePlan(for: receipts, in: index)
        XCTAssertTrue(rejected.all.isEmpty)
        XCTAssertEqual(rejected.unchecked, Set(names.prefix(2)))
        compare(tree)
        let divergent = try await service.updatePlan(for: receipts, in: index)
        XCTAssertTrue(divergent.all.isEmpty)
        XCTAssertEqual(divergent.unchecked, Set(names))
        reply(comparison, "{}", code: 429)
        do {
            _ = try await service.updatePlan(for: receipts, in: index)
            XCTFail("Rate limiting must stop further lookups")
        } catch RaycastPublicCatalog.Failure.rateLimited {}
        do {
            _ = try await service.updatePlan(for: receipts, in: .init(revision: head, slugs: names))
            XCTFail("A slug-only index cannot establish tree identity")
        } catch RaycastPublicCatalog.Failure.malformedIndex {}
    }

    func testEntireDirectoryNotFeaturedSubsetAndPinsImmutableRevision() async throws {
        reply(api + "/git/ref/heads/main", "{\"object\":{\"sha\":\"\(sha)\"}}")
        reply(api + "/git/trees/\(sha)", "{\"truncated\":false,\"tree\":[{\"path\":\"extensions\",\"type\":\"tree\",\"sha\":\"\(tree)\"}]}")
        let entries = (0..<2000).map { "{\"path\":\"any-extension-\($0)\",\"type\":\"tree\",\"sha\":\"\(sha)\"}" }
        reply(api + "/git/trees/\(tree)", "{\"truncated\":false,\"tree\":[\(entries.joined(separator: ","))]}")
        let index = try await catalog().loadIndex()
        XCTAssertEqual(index.slugs.count, 2000)
        XCTAssertEqual(index.revision, sha)
        XCTAssertTrue(index.slugs.contains("any-extension-1999"))
    }

    func testRejectsTruncatedDirectoryRatherThanPresentingPartialSuccess() async {
        reply(api + "/git/ref/heads/main", "{\"object\":{\"sha\":\"\(sha)\"}}")
        reply(api + "/git/trees/\(sha)", "{\"truncated\":true,\"tree\":[]}")
        do { _ = try await catalog().loadIndex(); XCTFail("Accepted truncated tree") }
        catch RaycastPublicCatalog.Failure.malformedIndex {} catch { XCTFail("\(error)") }
    }

    func testResolvesPinnedSubtreeAndVerifiesBytesBeforeHandingToBuilder() async throws {
        let subtree = String(repeating: "c", count: 40)
        reply(api + "/git/trees/\(sha)", "{\"truncated\":false,\"tree\":[{\"path\":\"extensions\",\"type\":\"tree\",\"sha\":\"\(tree)\"}]}")
        reply(api + "/git/trees/\(tree)", "{\"truncated\":false,\"tree\":[{\"path\":\"fresh-extension\",\"type\":\"tree\",\"sha\":\"\(subtree)\"}]}")
        reply(api + "/git/trees/\(subtree)?recursive=1", "{\"sha\":\"\(subtree)\",\"truncated\":false,\"tree\":[{\"path\":\"package.json\",\"type\":\"blob\",\"mode\":\"100644\",\"sha\":\"e69de29bb2d1d6434b8b29ae775ad8c2e48c5391\",\"size\":0}]}")
        let source = try RaycastStoreSource(slug: "fresh-extension", catalog: .init(revision: sha, slugs: ["fresh-extension"]))
        let service = catalog()
        let snapshot = try await service.loadSnapshot(source)
        reply(source.manifestURL.absoluteString, "")
        let empty = try await service.loadSourceFile("package.json", from: snapshot)
        XCTAssertTrue(empty.isEmpty)
        reply(source.manifestURL.absoluteString, "tampered")
        do { _ = try await service.loadSourceFile("package.json", from: snapshot); XCTFail("Accepted altered content") }
        catch {}
        do { _ = try await service.loadSourceFile("../outside", from: snapshot); XCTFail("Accepted unlisted path") }
        catch {}
    }

    func testListingRequiresExactRequestedOwnerAndName() async throws {
        let url = "https://backend.raycast.com/api/v1/extensions/fixture-owner/fixture-name"
        let service = catalog()
        reply(url, #"{"name":"fixture-name","author":{"name":"Fixture","handle":"fixture-owner"}}"#)
        let accepted = try await service.listing(slug: "fixture-name", author: "fixture-owner")
        XCTAssertEqual(accepted.author.handle, "fixture-owner")
        let selected = try XCTUnwrap(RaycastPublicCatalog.ListingIdentity(owner: "fixture-owner", name: "fixture-name"))
        let byTuple = try await service.listing(identity: selected)
        XCTAssertEqual(byTuple.name, selected.name)
        let differentOwner = try XCTUnwrap(RaycastPublicCatalog.ListingIdentity(owner: "other-owner", name: "fixture-name"))
        let differentName = try XCTUnwrap(RaycastPublicCatalog.ListingIdentity(owner: "fixture-owner", name: "other-name"))
        XCTAssertNotEqual(selected.cacheKey, differentOwner.cacheKey)
        XCTAssertNotEqual(selected.cacheKey, differentName.cacheKey)
        for payload in [
            #"{"name":"fixture-name","author":{"name":"Fixture","handle":"other-owner"}}"#,
            #"{"name":"other-name","author":{"name":"Fixture","handle":"fixture-owner"}}"#,
            #"{"name":"fixture-name","author":{"name":"Fixture","handle":"Fixture-Owner"}}"#
        ] {
            reply(url, payload)
            do { _ = try await service.listing(slug: "fixture-name", author: "fixture-owner"); XCTFail("accepted mismatched identity") }
            catch RaycastPublicCatalog.Failure.unexpectedResponse {} catch { XCTFail("\(error)") }
        }
    }

    func testReportsRateLimit() async {
        reply(api + "/git/ref/heads/main", "{}", code: 429)
        do { _ = try await catalog().loadIndex(); XCTFail("Accepted rate limit") }
        catch RaycastPublicCatalog.Failure.rateLimited {} catch { XCTFail("\(error)") }
    }

    func testReadsNewExtensionMetadataWithoutExecutingScripts() async throws {
        reply("https://raw.githubusercontent.com/raycast/extensions/\(sha)/extensions/new-extension/package.json",
              #"{"title":"New","commands":[{"name":"hello","title":"Hello","mode":"no-view"}],"scripts":{"postinstall":"never execute me"}}"#)
        let details = try await catalog().loadDetails(slug: "new-extension", revision: sha)
        XCTAssertEqual(details.commands.first?.name, "hello")
    }
}

extension RaycastPublicCatalogTests {
    @MainActor
    func testSuccessfulDirectoryAndExplicitRetryAfterManifestFailure() async throws {
        reply(api + "/git/ref/heads/main", #"{"object":{"sha":"\#(sha)"}}"#)
        reply(api + "/git/trees/\(sha)", #"{"truncated":false,"tree":[{"path":"extensions","type":"tree","sha":"\#(tree)"}]}"#)
        reply(api + "/git/trees/\(tree)", #"{"truncated":false,"tree":[{"path":"example","type":"tree","sha":"\#(sha)"}]}"#)
        let service = catalog()
        let directory = try await service.loadIndex()
        let source = try RaycastStoreSource(slug: "example", catalog: directory)
        let cache = RaycastPublicCatalog.DetailCache()
        var requests = 0
        func load(retry: Bool) async -> Bool {
            await cache.load(source, retry: retry, isCurrent: { true }) {
                requests += 1
                return try await service.loadDetails(slug: source.slug, revision: source.revision)
            }
        }
        reply(source.manifestURL.absoluteString, "{}", code: 503)
        let first = await load(retry: false)
        XCTAssertTrue(first)
        XCTAssertTrue(cache.failed(source))
        XCTAssertNil(cache.metadata[source.slug])
        reply(source.manifestURL.absoluteString, #"{"title":"Recovered","author":"fixture","description":"Visible again","commands":[]}"#)
        let automatic = await load(retry: false)
        XCTAssertFalse(automatic)
        XCTAssertEqual(requests, 1)
        let retried = await load(retry: true)
        XCTAssertTrue(retried)
        XCTAssertFalse(cache.failed(source))
        XCTAssertEqual(cache.metadata[source.slug]?.title, "Recovered")
        XCTAssertEqual(cache.metadata[source.slug]?.description, "Visible again")
        XCTAssertEqual(cache.metadata[source.slug]?.author, "fixture")
        XCTAssertEqual(requests, 2)
    }

    @MainActor
    func testCancelledAndSupersededManifestRequestsCannotPublish() async throws {
        let index = RaycastPublicCatalog.Index(revision: sha, slugs: ["first", "second"])
        let first = try RaycastStoreSource(slug: "first", catalog: index)
        let second = try RaycastStoreSource(slug: "second", catalog: index)
        let cache = RaycastPublicCatalog.DetailCache()
        let info = try JSONDecoder().decode(RaycastPublicCatalog.Details.self,
                                            from: Data(#"{"title":"Current","commands":[]}"#.utf8))
        let cancelled = Task { @MainActor in
            await cache.load(first, isCurrent: { true }) {
                withUnsafeCurrentTask { $0?.cancel() }
                return info
            }
        }
        let published = await cancelled.value
        XCTAssertFalse(published)
        XCTAssertFalse(cache.failed(first))
        XCTAssertNil(cache.metadata[first.slug])
        var visible = first
        let stale = await cache.load(first, isCurrent: { visible == first }) {
            visible = second
            let current = await cache.load(second, isCurrent: { visible == second }) { info }
            XCTAssertTrue(current)
            throw URLError(.timedOut)
        }
        XCTAssertFalse(stale)
        XCTAssertFalse(cache.failed(first))
        XCTAssertEqual(cache.metadata[second.slug]?.title, "Current")
        let late = await cache.load(first, isCurrent: { true }) {
            let replacement = await cache.load(first, retry: true, isCurrent: { true }) { info }
            XCTAssertTrue(replacement)
            throw URLError(.timedOut)
        }
        XCTAssertFalse(late)
        XCTAssertFalse(cache.failed(first))
        XCTAssertEqual(cache.metadata[first.slug]?.title, "Current")
    }
}
