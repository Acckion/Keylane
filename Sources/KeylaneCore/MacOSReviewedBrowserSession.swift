import Foundation

/// One explicitly approved document in one command visit. Only a trusted
/// browser connector may supply a grant or report a document's generation.
package actor MacOSReviewedBrowserSession {
    package struct Document: Equatable, Sendable {
        package let connection: UUID
        package let generation: UUID
        package let origin: URL

        package init?(connection: UUID, generation: UUID, url: URL) {
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty,
                  components.user == nil, components.password == nil else { return nil }
            components.path = ""
            components.query = nil
            components.fragment = nil
            guard let origin = components.url, origin.absoluteString.utf8.count <= 512 else { return nil }
            self.connection = connection
            self.generation = generation
            self.origin = origin
        }
    }
    package struct Sample: Sendable {
        let document: Document
        let text: String?
        package init(document: Document, text: String? = nil) { self.document = document; self.text = text }
    }
    package typealias Source = @Sendable (Document, Bool) async -> Sample?
    package struct Read: Decodable, Sendable {
        package let tabId: UInt32?
        let format: String?
        private enum CodingKeys: String, CodingKey { case tabId, format, cssSelector }

        static let approvedPlainText = Self(tabId: nil, format: "text")

        private init(tabId: UInt32?, format: String?) {
            self.tabId = tabId
            self.format = format
        }

        package init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            tabId = try fields.decodeIfPresent(UInt32.self, forKey: .tabId)
            format = try fields.decodeIfPresent(String.self, forKey: .format)
            guard tabId != 0, !fields.contains(.cssSelector), format == nil || format == "text" else {
                throw DecodingError.dataCorruptedError(forKey: .format, in: fields, debugDescription: "Only approved plain text is supported")
            }
        }
    }

    package static let tabsCapability = "browser.tabs.approved.read"
    package static let contentCapability = "browser.document.text.read"
    private struct Tab: Encodable {
        let id: UInt32
        let url: URL
        let active = true
    }

    private struct Grant {
        let id: UInt32
        let document: Document
        let expires: ContinuousClock.Instant
    }
    private let source: Source?
    private var lastID: UInt32 = 0
    private var grant: Grant?

    package init(source: Source? = nil) { self.source = source }

    /// Called by the host only after browser-side consent for this document.
    package func approve(_ document: Document) {
        grant = nil
        guard source != nil, lastID < UInt32.max else { return }
        lastID += 1
        grant = .init(id: lastID, document: document, expires: .now + .seconds(60))
    }

    package func revoke() { grant = nil }

    private func valid(_ candidate: Grant, _ authorization: @Sendable () -> Bool) -> Bool {
        !Task.isCancelled && candidate.id == grant?.id && .now < candidate.expires && authorization()
    }

    package func tabs(authorized: @escaping @Sendable () -> Bool) async -> Data? {
        guard let source, let record = grant, valid(record, authorized),
              let sample = await source(record.document, false), sample.document == record.document,
              valid(record, authorized) else { return nil }
        return try? JSONEncoder().encode([Tab(id: record.id, url: record.document.origin)])
    }

    package func text(_ request: Read, authorized: @escaping @Sendable () -> Bool) async -> Data? {
        guard let source, let record = grant, request.tabId == nil || request.tabId == record.id,
              valid(record, authorized), let before = await source(record.document, false),
              before.document == record.document, valid(record, authorized),
              let body = await source(record.document, true), body.document == record.document,
              let text = body.text, text.utf8.count <= 3 * 1024, valid(record, authorized),
              let after = await source(record.document, false), after.document == record.document,
              valid(record, authorized),
              let result = try? JSONEncoder().encode(text), result.count <= 8 * 1024 else { return nil }
        return result
    }
}
