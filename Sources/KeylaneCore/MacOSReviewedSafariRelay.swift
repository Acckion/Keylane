import Foundation
import os

/// In-memory relay for a signed Safari peer. The caller derives the profile
/// from Safari's native request context, never from web-provided JSON.
package actor MacOSReviewedSafariRelay {
    private struct Frame: Decodable {
        let kind: String
        let id: UUID
        let origin: URL?
        let sequence: Int?
        let sample: Sample?
    }

    private struct Sample: Codable {
        let id: UUID
        let origin: URL
        let text: String?
    }

    private struct Response: Encodable {
        var kind: String
        var id: UUID? = nil
        var sequence: Int? = nil
        var includeText: Bool? = nil
    }

    private struct Pending {
        let sequence: Int
        let includeText: Bool
        let continuation: CheckedContinuation<Data?, Never>
        var sent = false
    }

    private struct Visit {
        let id: UUID
        let nonce = UUID()
        let deadline: ContinuousClock.Instant
        let live = OSAllocatedUnfairLock(initialState: true)
        var profile: UUID?
        var approval: MacOSReviewedSafariConnection.Approval?
        var sequence = 0
        var attached = false
        var pending: Pending?
    }

    private var visit: Visit?
    private var expiry: Task<Void, Never>?
    private let requestTimeout: Duration
    private var consumed: [UUID: ContinuousClock.Instant] = [:]

    package init(requestTimeout: Duration = .seconds(3)) { self.requestTimeout = requestTimeout }

    package func arm(visit id: UUID) {
        stop()
        let state = Visit(id: id, deadline: .now + .seconds(60))
        visit = state
        let nonce = state.nonce
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            await self?.expire(nonce: nonce)
        }
    }

    package func revoke(visit id: UUID) {
        if visit?.id == id { stop() }
    }

    private func stop() {
        let previous = visit
        visit = nil
        expiry?.cancel()
        expiry = nil
        previous?.live.withLock { $0 = false }
        previous?.pending?.continuation.resume(returning: nil)
    }

    /// This entry takes a profile already verified by the first-party peer.
    package func receive(profile: UUID, data: Data) -> Data? {
        guard data.count <= 8 * 1024, let frame = try? JSONDecoder().decode(Frame.self, from: data),
              var state = visit, .now < state.deadline,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let keys = Set(object.keys)
        if frame.kind == "approved" {
            let now = ContinuousClock.now
            consumed = consumed.filter { now < $0.value }
            guard keys == ["kind", "id", "origin"], state.approval == nil,
                  consumed.count < 128, consumed[frame.id] == nil,
                  let approval = try? JSONDecoder().decode(MacOSReviewedSafariConnection.Approval.self, from: data) else { return nil }
            consumed[frame.id] = now + .seconds(120)
            state.profile = profile
            state.approval = approval
            visit = state
            return encode(Response(kind: "ready", id: frame.id))
        }
        guard state.profile == profile, let consent = state.approval, consent.id == frame.id else { return nil }
        switch frame.kind {
        case "poll":
            guard keys == ["kind", "id"] else { return nil }
            guard var pending = state.pending, !pending.sent else { return encode(Response(kind: "idle", id: frame.id)) }
            pending.sent = true
            state.pending = pending
            visit = state
            return encode(Response(kind: "sample", id: frame.id, sequence: pending.sequence, includeText: pending.includeText))
        case "sampleResult":
            guard keys == ["kind", "id", "sequence", "sample"], let pending = state.pending,
                  pending.sent, pending.sequence == frame.sequence else { return nil }
            guard let reply = frame.sample, reply.id == consent.id, reply.origin == consent.origin,
                  pending.includeText ? (reply.text?.utf8.count ?? Int.max) <= 3072 : reply.text == nil else {
                stop()
                return nil
            }
            state.pending = nil
            visit = state
            pending.continuation.resume(returning: encode(reply))
            return encode(Response(kind: "accepted", id: frame.id))
        case "revoked":
            guard keys == ["kind", "id"] else { return nil }
            stop()
            return encode(Response(kind: "accepted", id: frame.id))
        default: return nil
        }
    }

    package func session(visit id: UUID) async -> MacOSReviewedBrowserSession? {
        guard var state = visit, state.id == id, .now < state.deadline, !state.attached,
              let approval = state.approval else { return nil }
        state.attached = true
        visit = state
        let fence = state.live
        let connection = MacOSReviewedSafariConnection(isConnected: { fence.withLock { $0 } }) { [weak self] request in
            await self?.sample(visit: id, request: request)
        }
        // The source retains its owner for the duration of that command.
        return await connection.session(approval: approval, retainingConnection: true)
    }

    private func sample(visit id: UUID, request: MacOSReviewedSafariConnection.Request) async -> Data? {
        guard var state = visit, state.id == id, state.approval?.id == request.id, .now < state.deadline,
              state.pending == nil, state.sequence < 16, !Task.isCancelled else { return nil }
        state.sequence += 1
        let number = state.sequence
        let nonce = state.nonce
        let time = requestTimeout
        let timeout = Task { [weak self] in
            do { try await Task.sleep(for: time) } catch { return }
            await self?.expire(nonce: nonce, sequence: number)
        }
        defer { timeout.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: nil); return }
                state.pending = .init(sequence: number, includeText: request.includeText, continuation: continuation)
                visit = state
            }
        } onCancel: {
            Task { await self.expire(nonce: nonce, sequence: number) }
        }
    }

    private func expire(nonce: UUID, sequence: Int? = nil) {
        if visit?.nonce == nonce, sequence == nil || visit?.pending?.sequence == sequence { stop() }
    }

    private func encode(_ value: some Encodable) -> Data? {
        try? JSONEncoder().encode(value)
    }
}
