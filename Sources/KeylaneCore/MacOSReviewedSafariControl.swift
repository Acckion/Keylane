import Foundation
import os

/// Containing-app side of the authenticated Safari rendezvous. The receiver
/// knows only a visit ID; document identity still comes from the Safari peer.
package final class MacOSReviewedSafariControl: Sendable {
    private struct Frame: Encodable {
        let kind: String
        let visit: UUID
        var id: UUID? = nil
        var includeText: Bool? = nil
    }
    private struct Receipt: Decodable { let kind: String }

    private let token = UUID()
    private let fence = OSAllocatedUnfairLock(initialState: true)
    private let previewStarted = OSAllocatedUnfairLock(initialState: false)
    private let transport: @Sendable (Data) async -> Data?

    package init(transport: @escaping @Sendable (Data) async -> Data?) { self.transport = transport }

    deinit { fence.withLock { $0 = false } }

    package var active: Bool { fence.withLock { $0 } }

    package func arm() async -> Bool {
        guard active, !Task.isCancelled, let bytes = await send("arm"), active, !Task.isCancelled,
              (try? JSONDecoder().decode(Receipt.self, from: bytes).kind) == "armed" else {
            retire()
            return false
        }
        return true
    }

    package func claim() async -> MacOSReviewedBrowserSession? {
        guard active, !Task.isCancelled, let data = await send("claim"), active, !Task.isCancelled,
              let offer = try? JSONDecoder().decode(MacOSReviewedSafariConnection.Approval.self, from: data) else { return nil }
        let token = self.token, transport = self.transport, fence = self.fence
        let connector = MacOSReviewedSafariConnection(isConnected: { fence.withLock { $0 } }) { request in
            guard fence.withLock({ $0 }), !Task.isCancelled,
                  let frame = try? JSONEncoder().encode(Frame(kind: "sample", visit: token, id: request.id,
                                                                includeText: request.includeText)) else { return nil }
            let answer = await transport(frame)
            return fence.withLock { $0 } && !Task.isCancelled ? answer : nil
        }
        return await connector.session(approval: offer, retainingConnection: true)
    }

    package func retire() {
        let shouldRevoke = fence.withLock { value in
            defer { value = false }
            return value
        }
        guard shouldRevoke else { return }
        let token = self.token, transport = self.transport
        Task {
            guard let frame = try? JSONEncoder().encode(Frame(kind: "revoke", visit: token)) else { return }
            _ = await transport(frame)
        }
    }

    /// The first-party preview is a single snapshot, not a live tab monitor.
    /// Retire the relay before handing even a successful snapshot to the UI.
    package func readPreview(from session: MacOSReviewedBrowserSession) async -> String? {
        guard previewStarted.withLock({ started in
            guard !started else { return false }
            started = true
            return true
        }) else { return nil }
        defer { retire() }
        guard active, !Task.isCancelled,
              let bytes = await session.text(.approvedPlainText, authorized: { [fence] in fence.withLock { $0 } }),
              active, !Task.isCancelled else { return nil }
        return try? JSONDecoder().decode(String.self, from: bytes)
    }

    private func send(_ kind: String) async -> Data? {
        guard let frame = try? JSONEncoder().encode(Frame(kind: kind, visit: token)) else { return nil }
        return await transport(frame)
    }
}
