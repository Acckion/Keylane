#if KEYLANE_LOCAL_STORE_TEST
import CryptoKit
import Foundation

/// GitHub imports get a distinct, stable command namespace. A repository cannot
/// replace a catalog entry by declaring the same name in package.json.
package struct TrialGitHubProject: Sendable {
    let repository: String
    let ref: String
    let directory: [String]
    package var label: String { ([repository] + directory).joined(separator: "/") }
    var slug: String {
        "github-" + SHA256.hash(data: Data(label.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    package init(_ input: String) throws {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "https://github.com/"
        let raw = value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : value
        var parts = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.last == "" { parts.removeLast() }
        guard (parts.count == 2 || (parts.count >= 4 && parts[2] == "tree")),
              parts.count <= 20, parts.allSatisfy(RaycastStoreSource.validSlug)
        else { throw RaycastPublicCatalog.Failure.malformedIndex }
        repository = parts.prefix(2).joined(separator: "/")
        ref = parts.count == 2 ? "HEAD" : parts[3]
        directory = Array(parts.dropFirst(4))
    }

    package func resolve(_ catalog: RaycastPublicCatalog) async throws -> RaycastStoreSnapshot {
        struct Commit: Decodable {
            struct Info: Decodable {
                struct Tree: Decodable { let sha: String }
                let tree: Tree
            }
            let sha: String
            let commit: Info
        }
        struct Tree: Decodable {
            struct Entry: Decodable { let path: String; let type: String; let sha: String }
            let sha: String
            let truncated: Bool
            let tree: [Entry]
        }
        let base = "https://api.github.com/repos/" + repository
        func get(_ path: String) async throws -> Data {
            try Task.checkCancellation()
            guard let url = URL(string: base + path) else { throw RaycastPublicCatalog.Failure.malformedIndex }
            return try await catalog.download(url, maxBytes: 2 << 20)
        }
        let commit = try JSONDecoder().decode(Commit.self, from: await get("/commits/" + ref))
        let source = try RaycastStoreSource(slug: slug, catalog: .init(revision: commit.sha, slugs: [slug]))
        var tree = commit.commit.tree.sha
        guard RaycastStoreSource.validRevision(tree) else { throw RaycastPublicCatalog.Failure.malformedIndex }
        for name in directory {
            let listing = try JSONDecoder().decode(Tree.self, from: await get("/git/trees/" + tree))
            let match = listing.tree.filter { $0.path == name && $0.type == "tree" }
            guard !listing.truncated, listing.sha == tree, match.count == 1,
                  RaycastStoreSource.validRevision(match[0].sha) else { throw RaycastPublicCatalog.Failure.malformedIndex }
            tree = match[0].sha
        }
        return try RaycastStoreSnapshot(source: source, treeSHA: tree,
            recursiveTreeJSON: await get("/git/trees/" + tree + "?recursive=1"))
    }

    func load(_ file: RaycastStoreSnapshot.File, from snapshot: RaycastStoreSnapshot,
              catalog: RaycastPublicCatalog) async throws -> Data {
        guard snapshot.source.slug == slug,
              let root = URL(string: "https://raw.githubusercontent.com/" + repository + "/" + snapshot.source.revision)
        else { throw RaycastPublicCatalog.Failure.malformedIndex }
        let url = (directory + file.path.split(separator: "/").map(String.init)).reduce(root) { $0.appendingPathComponent($1) }
        let data = try await catalog.download(url, maxBytes: file.byteCount)
        guard file.verifies(data) else { throw RaycastStoreSourcePackage.Failure.integrityFailure(file.path) }
        return data
    }
}
#endif
