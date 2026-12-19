import Foundation

/// The Store response identifies an untrusted inbox item, never a reviewed build receipt.
package enum RaycastPrebuiltDownload {
    enum Failure: LocalizedError {
        case identity, address, response, oversized, archive
        var errorDescription: String? {
            switch self {
            case .identity: return "商店未返回唯一匹配的可用扩展。"
            case .address: return "商店下载地址或跳转目标不受支持。"
            case .response: return "无法读取商店扩展或安装包。"
            case .oversized: return "商店资料或预构建包超过大小限制。"
            case .archive: return "商店未返回 ZIP 安装包。"
            }
        }
    }

    private struct Listing: Decodable {
        struct Author: Decodable { let handle: String? }
        let name: String
        let author: Author?
        let owner: Author?
        let status: String
        let access: String
        let listed: Bool?
        let kill_listed_at: Int
        let download_url: String?
        let platforms: [String]?
    }
    private struct Search: Decodable { let data: [Listing] }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    package static func fetch(slug: String, owner: String? = nil) async throws -> Data {
        try await fetch(slug: slug, owner: owner, configuration: .ephemeral)
    }

    static func fetch(slug: String, owner: String?, configuration: URLSessionConfiguration) async throws -> Data {
        guard RaycastStoreSource.validSlug(slug) else { throw Failure.identity }
        let lookup: URL
        if let owner {
            guard RaycastStoreSource.validSlug(owner) else { throw Failure.identity }
            lookup = URL(string: "https://www.raycast.com/api/v1/extensions")!
                .appendingPathComponent(owner).appendingPathComponent(slug)
        } else {
            lookup = URL(string: "https://www.raycast.com/frontend_api/extensions/search?q=\(slug)&page=1&platform=macOS")!
        }
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 90
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let metadata = try await read(lookup, session: session, limit: 2 << 20)
        let url = try resolve(metadata, slug: slug, owner: owner)
        let archive = try await read(url, session: session, limit: 32 << 20)
        guard archive.starts(with: [0x50, 0x4b, 3, 4]) else { throw Failure.archive }
        return archive
    }

    static func resolve(_ data: Data, slug: String, owner: String?) throws -> URL {
        let decoder = JSONDecoder()
        let listings: [Listing]
        if owner == nil {
            listings = try decoder.decode(Search.self, from: data).data.filter { $0.name == slug }
        } else {
            listings = [try decoder.decode(Listing.self, from: data)]
        }
        guard listings.count == 1, let listing = listings.first, listing.name == slug,
              let handle = (listing.owner ?? listing.author)?.handle, RaycastStoreSource.validSlug(handle),
              owner == nil || handle == owner,
              listing.status == "active", listing.access == "public", listing.kill_listed_at == 0,
              listing.listed ?? (owner == nil),
              RaycastPublicCatalog.declaresMacOS(listing.platforms),
              let raw = listing.download_url else { throw Failure.identity }
        return try approvedURL(raw)
    }

    static func approvedURL(_ raw: String) throws -> URL {
        guard raw.utf8.count <= 8192, !raw.contains("\\"),
              let url = URL(string: raw, encodingInvalidCharacters: false),
              url.scheme == "https", let host = url.host,
              host == "extensions.raycast-releases.com",
              raw.hasPrefix("https://" + host + "/"), url.port == nil,
              url.user == nil, url.password == nil, url.fragment == nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              RaycastStoreSource.validSlug(String(components.percentEncodedPath.dropFirst())),
              let items = components.queryItems, items.count == 1,
              items[0].name == "verify", let signature = items[0].value, !signature.isEmpty else { throw Failure.address }
        return url
    }

    static func read(_ url: URL, session: URLSession, limit: Int) async throws -> Data {
        try Task.checkCancellation()
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Keylane-Extension-Catalog", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == url else { throw Failure.response }
        guard http.statusCode == 200 else { throw Failure.response }
        guard http.expectedContentLength <= Int64(limit) else { throw Failure.oversized }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw Failure.oversized }
            data.append(byte)
        }
        try Task.checkCancellation()
        return data
    }
}
