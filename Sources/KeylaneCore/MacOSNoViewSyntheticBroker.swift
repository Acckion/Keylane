#if DEBUG
import Foundation

/// Debug-only adapter; its broker/transport must be explicitly injected by a trusted test host.
final class MacOSNoViewSyntheticBroker {
    enum Failure: Error { case denied, invalid, limit }
    private let broker: MacOSReviewedDataBroker
    private let ticket: StoreGuestRunTicket
    private let replyLimit: Int
    private let ticketOnlyRoute: Bool
    private let proofLock = NSLock()
    private var closed = false
    private var proofs: [Int: StoreGuestRunTicket.BufferedHTTPProof] = [:]
    init(broker: MacOSReviewedDataBroker, ticket: StoreGuestRunTicket, fragmentedReplies: Bool = false) {
        self.broker=broker; self.ticket=ticket; self.replyLimit = fragmentedReplies ? 64 * 1024 : 256
        self.ticketOnlyRoute = false
    }
    // Test-only factory owns the broker and its permission closures. Injected
    // generic brokers cannot obtain a ticket-only proof.
    init(syntheticTransport: MacOSReviewedHTTP, ticket: StoreGuestRunTicket) {
        self.ticket = ticket; self.replyLimit = 64 * 1024; self.ticketOnlyRoute = true
        self.broker = MacOSReviewedDataBroker(transport: syntheticTransport,
            writeAuthorized: { ticket.allowsEffect(MacOSReviewedHTTP.writeCapability) },
            authenticationAuthorized: { ticket.allowsEffect(MacOSReviewedHTTP.authenticationCapability) },
            authorized: { ticket.allowsEffect(MacOSReviewedHTTP.capability) })
    }
    func accept(_ event: MacOSNoViewDuplexHost.Event) throws {
        guard proofLock.withLock({ !closed }), ticket.allowsEffect(MacOSReviewedHTTP.capability) else { throw Failure.denied }
        switch event {
        case .request(let id, let payload):
            guard payload.count <= 256,
                  let object = try JSONSerialization.jsonObject(with:payload) as? [String:Any],
                  Set(object.keys) == ["kind","id","url","method","headers"] else { throw Failure.invalid }
            let command = try JSONDecoder().decode(MacOSReviewedDataBroker.Command.self,from:payload)
            guard command.kind == .fetch, command.id == id, command.method == "GET" else { throw Failure.invalid }
            try broker.validate([command])
            if ticketOnlyRoute {
                guard let url = command.url, let method = command.method, let headers = command.headers,
                      let proof = ticket.beginBufferedHTTP(request: id, http: .init(url: url, method: method, headers: headers, body: command.body, redirect: command.redirect)) else { throw Failure.denied }
                let installed = proofLock.withLock {
                    guard !closed else { return false }
                    proofs[id] = proof; return true
                }
                guard installed else { ticket.cancelBufferedHTTP(proof); throw Failure.denied }
                do { try broker.accept([command]) } catch {
                    _ = proofLock.withLock { proofs.removeValue(forKey: id) }
                    ticket.cancelBufferedHTTP(proof); throw error
                }
            } else { try broker.accept([command]) }
        case .cancel(let id), .discard(let id):
            if let proof = proofLock.withLock({ proofs.removeValue(forKey: id) }) { ticket.cancelBufferedHTTP(proof) }
            let data=try JSONSerialization.data(withJSONObject:["kind":"cancel","id":id])
            let command = try JSONDecoder().decode(MacOSReviewedDataBroker.Command.self,from:data)
            try broker.validate([command]); try broker.accept([command])
        case .finish: break
        }
    }
    func poll() throws -> MacOSNoViewDuplexSession.Completion? {
        guard proofLock.withLock({ !closed }), ticket.allowsEffect(MacOSReviewedHTTP.capability) else { throw Failure.denied }
        guard let received=broker.take() else {return nil}
        let reply=received.checkedForDelivery()
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys,.withoutEscapingSlashes]
        let data=try encoder.encode(reply)
        // The default fits one control frame; the explicit fragmented mode uses the typed payload bound.
        guard data.count <= replyLimit else {throw Failure.limit}
        if let proof = proofLock.withLock({ proofs[reply.id] }) { return .init(id:reply.id,payload:data,proof:proof) }
        return .init(id:reply.id,payload:data,publication:received.publication ?? { true })
    }
    func stop() {
        let retired = proofLock.withLock {
            closed = true
            let values = Array(proofs.values); proofs.removeAll(); return values
        }
        for proof in retired { ticket.cancelBufferedHTTP(proof) }
        broker.stop()
    }
}
#endif
