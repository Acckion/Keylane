import Foundation
import os

/// Adapter for an already authenticated first-party Safari native channel.
/// Neither guest code nor an incoming URL can create this channel. The app
/// must bind the approval to exactly one command visit before making a session.
package actor MacOSReviewedSafariConnection {
    package struct Approval: Decodable, Sendable {
        package let id: UUID
        let origin: URL

        package init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(UUID.self, forKey: .id)
            origin = try fields.decode(URL.self, forKey: .origin)
            guard let canonical = MacOSReviewedBrowserSession.Document(connection: id, generation: id, url: origin),
                  canonical.origin == origin else {
                throw DecodingError.dataCorruptedError(forKey: .origin, in: fields, debugDescription: "Expected an HTTPS origin")
            }
        }

        private enum CodingKeys: String, CodingKey { case id, origin }
    }

    package struct Request: Sendable {
        package let id: UUID
        package let includeText: Bool
    }

    private struct Reply: Decodable {
        let id: UUID
        let origin: URL
        let text: String?
    }

    private let connection = UUID()
    private let isConnected: @Sendable () -> Bool
    private let exchange: @Sendable (Request) async -> Data?
    private let active = OSAllocatedUnfairLock(initialState: Optional<UUID>.none)
    private var consumed: Set<UUID> = []

    package init(isConnected: @escaping @Sendable () -> Bool,
                 exchange: @escaping @Sendable (Request) async -> Data?) {
        self.isConnected = isConnected
        self.exchange = exchange
    }

    deinit { active.withLock { $0 = nil } }

    package func revoke() { active.withLock { $0 = nil } }

    package func session(approval: Approval, retainingConnection: Bool = false) async -> MacOSReviewedBrowserSession? {
        guard isConnected(), let document = MacOSReviewedBrowserSession.Document(
            connection: connection, generation: approval.id, url: approval.origin),
              consumed.count < 128, consumed.insert(approval.id).inserted else { return nil }
        active.withLock { $0 = approval.id }
        let current: @Sendable () -> Bool = { [active, isConnected] in
            let connected = isConnected()
            return active.withLock {
                guard $0 == approval.id else { return false }
                if !connected { $0 = nil }
                return connected
            }
        }
        let exchange = self.exchange
        let owner = retainingConnection ? self : nil
        let session = MacOSReviewedBrowserSession { [owner] expected, includeText in
            defer { withExtendedLifetime(owner) {} }
            guard expected == document, !Task.isCancelled, current(),
                  let bytes = await exchange(.init(id: approval.id, includeText: includeText)),
                  bytes.count <= 8 * 1024, !Task.isCancelled, current(),
                  let reply = try? JSONDecoder().decode(Reply.self, from: bytes),
                  reply.id == approval.id, reply.origin == approval.origin,
                  includeText ? (reply.text?.utf8.count ?? Int.max) <= 3 * 1024 : reply.text == nil else { return nil }
            return .init(document: document, text: reply.text)
        }
        await session.approve(document)
        return current() ? session : nil
    }
}
