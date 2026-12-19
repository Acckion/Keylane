import Foundation

/// Reuses bootstrap B/D/E framing for one bounded response, bound to a session and request.
/// The transport must authorize each outbound frame under its live ticket lease.
package struct FragmentedReply {
    package enum Failure: Error { case invalid, limit, retired }
    package static let bodyLimit = 128 * 1024
    // UUID + separators + max two-digit request ID, plus the response.
    private static let envelopeLimit = bodyLimit + 40
    package struct Sender {
        private var sender: BootstrapFrames.Sender
        package init(session: UUID, id: Int, body: Data) throws {
            guard (1...64).contains(id) else { throw Failure.invalid }
            guard body.count <= FragmentedReply.bodyLimit else { throw Failure.limit }
            let envelope = Data("\(session.uuidString):\(id):".utf8) + body
            sender = try BootstrapFrames.Sender(envelope)
        }
        package mutating func next() -> Data? { sender.next() }
    }
    package struct Receiver {
        private let session: UUID, id: Int
        private var decoder: BootstrapFrames.Receiver? = .init()
        private var first = true
        package init(session: UUID, id: Int) throws {
            guard (1...64).contains(id) else { throw Failure.invalid }
            self.session = session; self.id = id
        }
        /// Retire on cancellation, revocation, timeout or session exit; no subsequent frame can expose data.
        package mutating func retire() { decoder = nil }
        package mutating func accept(_ line: Data) throws -> Data? {
            guard var active = decoder else { throw Failure.retired }
            do {
                if first {
                    guard let header=String(data:line,encoding:.utf8), header.hasSuffix("\n") else { throw Failure.invalid }
                    let parts=header.dropLast().split(separator:" ",omittingEmptySubsequences:false)
                    guard parts.count==3,parts[0]=="B",let size=Int(parts[1]),size>0,
                          size<=FragmentedReply.envelopeLimit else { throw Failure.limit }
                }
                let result = try active.accept(line); first = false
                guard let result else { decoder = active; return nil }
                decoder = nil
                let prefix = Data("\(session.uuidString):\(id):".utf8)
                guard result.starts(with:prefix), result.count-prefix.count <= FragmentedReply.bodyLimit else { throw Failure.invalid }
                return Data(result.dropFirst(prefix.count))
            } catch { decoder = nil; throw error }
        }
    }
}
