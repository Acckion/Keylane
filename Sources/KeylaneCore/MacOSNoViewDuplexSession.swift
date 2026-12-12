import Foundation
import KeylaneBootstrapWire

/// Single-owner typed session over the existing supervised control-frame carrier.
/// Callbacks must not perform effects without independently checking their own authorization.
struct MacOSNoViewDuplexSession {
    struct Completion {
        let id: Int
        let payload: Data
        let publication: @Sendable () -> Bool
        let proof: StoreGuestRunTicket.BufferedHTTPProof?
        init(id: Int, payload: Data, publication: @escaping @Sendable () -> Bool = { true }) {
            self.id = id; self.payload = payload; self.proof = nil; self.publication = publication
        }
        init(id: Int, payload: Data, proof: StoreGuestRunTicket.BufferedHTTPProof) {
            self.id = id; self.payload = payload; self.proof = proof; self.publication = { true }
        }
    }
    enum Failure: Error { case cancelledDuringFragments, publicationRetired }
    @discardableResult
    static func run(helper: URL, bootstrap: Data, session: UUID, ticket: StoreGuestRunTicket,
                    capability: String, process: MacOSOwnedHelperProcess, timeout: Duration, ownership: Int32? = nil,
                    arguments: [String] = [], bootstrapPayload: Data? = nil, fragmentReplies: Bool = false, requireBufferedHTTPProof: Bool = false,
                    expectsResult: Bool = false, onEvent: @escaping (MacOSNoViewDuplexHost.Event) throws -> Void,
                    pollCompletion: @escaping () throws -> Completion?, onStop: () -> Void) throws -> Data? {
        var host = MacOSNoViewDuplexHost(session: session)
        defer { host.retire(); onStop() }
        guard !expectsResult || (requireBufferedHTTPProof && bootstrapPayload != nil) else { throw Failure.publicationRetired }
        var awaitingResult = false
        var result: Data?
        var startup = try bootstrapPayload.map { try BootstrapFrames.Sender($0) }
        let initial = startup?.next() ?? bootstrap
        var fragmented: (id: Int, sender: FragmentedReply.Sender, publication: @Sendable () -> Bool, proof: StoreGuestRunTicket.BufferedHTTPProof?)?
        let duplex = MacOSOwnedHelperProcess.Duplex(ticket: ticket, capability: capability, receive: { data in
            if awaitingResult {
                guard result == nil else { throw Failure.publicationRetired }
                result = try MacOSRestrictedNoViewDriver.decodeResultFrame(data)
                return .finish
            }
            let event = try host.receive(data)
            try onEvent(event)
            if let current = fragmented {
                switch event {
                case .cancel(let id) where id == current.id: throw Failure.cancelledDuringFragments
                case .discard(let id) where id == current.id: throw Failure.cancelledDuringFragments
                default: break
                }
            }
            if event == .finish {
                if !expectsResult { return .finish }
                awaitingResult = true
            }
            return .wait
        }, poll: {
            if awaitingResult { return .wait }
            if let frame = startup?.next() { return .send(frame) }
            if var current = fragmented {
                #if DEBUG
                if let fragmentReady = process.fragmentReady, !fragmentReady() { return .wait }
                #endif
                guard current.publication() else { throw Failure.publicationRetired }
                if let frame = current.sender.next() {
                    fragmented = current
                    if frame == Data("E\n".utf8), let proof = current.proof { return .guardedDuplexFinal(frame, proof) }
                    return .send(frame)
                }
                fragmented = nil
            }
            guard let completion = try pollCompletion(),
                  let reply = try host.complete(id: completion.id, payload: completion.payload) else { return .wait }
            guard completion.publication(), !(requireBufferedHTTPProof || (fragmentReplies && reply.count > 512)) || completion.proof != nil else { throw Failure.publicationRetired }
            if let proof = completion.proof, !ticket.matchesBufferedHTTP(proof, request: completion.id) { throw Failure.publicationRetired }
            if fragmentReplies && reply.count > 512 {
                var sender = try FragmentedReply.Sender(session: session, id: completion.id, body: reply)
                guard let first = sender.next() else { return .wait }
                fragmented = (completion.id, sender, completion.publication, completion.proof); return .send(first)
            }
            if let proof = completion.proof { return .guardedDuplexFinal(reply, proof) }
            return .send(reply)
        })
        _ = try process.run(helper: helper, input: initial, timeout: timeout,
                            outputLimit: expectsResult ? 192 * 1024 + 32 : MacOSNoViewDuplexCodec.maxFrame,
                            ownership: ownership, frameInputLimit: fragmentReplies || bootstrapPayload != nil ? 512 : MacOSNoViewDuplexCodec.maxFrame,
                            arguments: arguments, duplex: duplex)
        guard expectsResult else { return nil }
        guard let result, ticket.allowsEffect(capability) else { throw Failure.publicationRetired }
        let response = try JSONDecoder().decode(MacOSNoViewCapabilities.Response.self, from: result)
        _ = try MacOSNoViewCapabilities.validate(response, ticket: ticket)
        return result
    }
}
