import Foundation

/// Bounded, one-in-flight no-view data frames. Does not grant or perform effects.
/// A new codec must be created per supervised process invocation.
package struct MacOSNoViewDuplexCodec {
    package enum Role { case host, guest }
    package enum Kind: String, Codable { case request, reply, cancel, finish }
    package enum Failure: Error { case invalidFrame, invalidSequence, invalidState, limit }
    package struct Frame: Equatable {
        package let kind: Kind
        package let id: Int?
        package let payload: Data?
        package init(kind: Kind, id: Int?, payload: Data?) { self.kind = kind; self.id = id; self.payload = payload }
    }
    package enum Disposition: Equatable { case deliver(Frame), discard(id: Int) }
    private struct Wire: Codable {
        let version: Int
        let session: UUID
        let sequence: Int
        let kind: Kind
        let id: Int?
        let payload: Data?
        private enum CodingKeys: String, CodingKey, CaseIterable { case version, session, sequence, kind, id, payload }
        private struct AnyKey: CodingKey { var stringValue: String; var intValue: Int? { nil }; init?(stringValue: String) { self.stringValue = stringValue }; init?(intValue: Int) { return nil } }
        init(version: Int, session: UUID, sequence: Int, kind: Kind, id: Int?, payload: Data?) {
            self.version = version; self.session = session; self.sequence = sequence; self.kind = kind; self.id = id; self.payload = payload
        }
        init(from decoder: Decoder) throws {
            let all = try decoder.container(keyedBy: AnyKey.self)
            guard all.allKeys.allSatisfy({ key in CodingKeys.allCases.contains { $0.rawValue == key.stringValue } }) else { throw Failure.invalidFrame }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decode(Int.self, forKey: .version); session = try c.decode(UUID.self, forKey: .session)
            sequence = try c.decode(Int.self, forKey: .sequence); kind = try c.decode(Kind.self, forKey: .kind)
            id = try c.decodeIfPresent(Int.self, forKey: .id); payload = try c.decodeIfPresent(Data.self, forKey: .payload)
        }
    }
    package static let maxPayload = 64 * 1024
    package static let maxFrame = 96 * 1024
    package static let maxRequests = 64
    private let role: Role
    private let session: UUID
    private var sent = 0, received = 0, lastRequest = 0
    private var pending: Int?
    private var finished = false
    private var retiredRequests = Set<Int>()
    private var repliedRequests = Set<Int>()
    package init(role: Role, session: UUID) { self.role = role; self.session = session }

    /// Frames include exactly one trailing LF and are suitable for framed stdin/stdout.
    package mutating func encode(_ frame: Frame) throws -> Data {
        var next = self
        _ = try next.transition(frame, outgoing: true)
        guard sent < 3 * Self.maxRequests + 1 else { throw Failure.limit }
        let wire = Wire(version: 1, session: session, sequence: sent + 1, kind: frame.kind, id: frame.id, payload: frame.payload)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var bytes = try encoder.encode(wire); bytes.append(10)
        guard bytes.count <= Self.maxFrame else { throw Failure.limit }
        next.sent += 1; self = next; return bytes
    }
    package mutating func accept(_ bytes: Data) throws -> Disposition {
        guard bytes.count > 1, bytes.count <= Self.maxFrame, bytes.last == 10,
              !bytes.dropLast().contains(10) else { throw Failure.invalidFrame }
        let wire: Wire
        do { wire = try JSONDecoder().decode(Wire.self, from: Data(bytes.dropLast())) }
        catch { throw Failure.invalidFrame }
        // Enforce our canonical encoding to reject duplicate keys, null aliases and ambiguous representations.
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let canonical = try? encoder.encode(wire), canonical == Data(bytes.dropLast()) else { throw Failure.invalidFrame }
        guard wire.version == 1, wire.session == session, received < 3 * Self.maxRequests + 1,
              wire.sequence == received + 1 else { throw Failure.invalidSequence }
        let frame = Frame(kind: wire.kind, id: wire.id, payload: wire.payload)
        var next = self; let disposition = try next.transition(frame, outgoing: false)
        next.received += 1; self = next; return disposition
    }
    private mutating func transition(_ frame: Frame, outgoing: Bool) throws -> Disposition {
        let guestSender = (role == .guest) == outgoing
        // A guest may have sent finish before an already-sent retired reply arrives.
        if finished && !(role == .guest && !outgoing && frame.kind == .reply) { throw Failure.invalidState }
        switch frame.kind {
        case .request:
            guard !finished, guestSender, pending == nil, let id = frame.id, id == lastRequest + 1,
                  id <= Self.maxRequests, let payload = frame.payload, !payload.isEmpty,
                  payload.count <= Self.maxPayload else { throw Failure.invalidState }
            lastRequest = id; pending = id
        case .reply:
            guard !guestSender, let id = frame.id, let payload = frame.payload,
                  payload.count <= Self.maxPayload else { throw Failure.invalidState }
            if role == .guest && !outgoing && retiredRequests.remove(id) != nil { return .discard(id: id) }
            guard !finished, id == pending else { throw Failure.invalidState }
            pending = nil
            if role == .host && outgoing { repliedRequests.insert(id) }
        case .cancel:
            guard guestSender, let id = frame.id, frame.payload == nil else { throw Failure.invalidState }
            if role == .host && !outgoing && repliedRequests.remove(id) != nil { return .discard(id: id) }
            guard !finished, id == pending else { throw Failure.invalidState }
            pending = nil
            if role == .guest && outgoing { retiredRequests.insert(id) }
        case .finish:
            guard !finished, guestSender, pending == nil, frame.id == nil, frame.payload == nil else { throw Failure.invalidState }
            finished = true
        }
        return .deliver(frame)
    }
}
