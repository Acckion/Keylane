import Foundation

/// Single-owner host-side frame adapter. Transport and effect authorization are supplied by the caller.
/// Events and completions must be serialized on the same owner, not concurrent threads.
struct MacOSNoViewDuplexHost {
    enum Failure: Error { case invalidState, retired }
    enum Event: Equatable {
        case request(id: Int, payload: Data)
        case cancel(id: Int)
        case discard(id: Int)
        case finish
    }
    private var codec: MacOSNoViewDuplexCodec
    private var pending: Int?
    private var stopped = false
    init(session: UUID) { codec = .init(role: .host, session: session) }

    /// `frame` is an entire LF-terminated frame, not the transport's stripped line.
    mutating func receive(_ frame: Data) throws -> Event {
        guard !stopped else { throw Failure.retired }
        var next = self
        let disposition = try next.codec.accept(frame)
        let event: Event
        switch disposition {
        case .discard(let id): event = .discard(id: id)
        case .deliver(let value):
            switch value.kind {
            case .request:
                guard let id = value.id, let payload = value.payload, next.pending == nil else { throw Failure.invalidState }
                next.pending = id; event = .request(id: id, payload: payload)
            case .cancel:
                guard let id = value.id, next.pending == id else { throw Failure.invalidState }
                next.pending = nil; event = .cancel(id: id)
            case .finish:
                guard next.pending == nil else { throw Failure.invalidState }
                next.stopped = true; event = .finish
            case .reply: throw Failure.invalidState
            }
        }
        self = next; return event
    }
    /// Returns nil for cancelled, completed, superseded or stopped requests; never serializes their payload.
    mutating func complete(id: Int, payload: Data) throws -> Data? {
        guard !stopped, pending == id else { return nil }
        var next = self
        let data = try next.codec.encode(.init(kind: .reply, id: id, payload: payload))
        next.pending = nil; self = next; return data
    }
    /// Call on process exit, cancellation, timeout or ticket retirement before cancelling underlying work.
    mutating func retire() { stopped = true; pending = nil }
}
