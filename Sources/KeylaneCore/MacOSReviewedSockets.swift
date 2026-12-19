import Foundation
import Network

/// IDs are confined to a single reviewed command. The guest cannot select an IP or supply headers.
actor MacOSReviewedSockets {
    typealias Failure = MacOSReviewedHTTP.Failure
    typealias Permission = @Sendable () -> Bool
    typealias Open = @Sendable (MacOSReviewedHTTP.Destination, IPv4Address, [String], @escaping Permission) async throws -> MacOSReviewedSocketTransport
    struct Packet: Codable, Equatable, Sendable {
        enum Op: String, Codable { case open, send, receive, close }
        var op: Op?
        var url: String?
        var protocols: [String]?
        var socketID: String?
        var text: String?
        var base64: Data?
        var code: Int?
        var reason: String?
        var abnormal: Bool?
        var `protocol`: String?

        var valid: Bool {
            guard abnormal == nil, self.protocol == nil else { return false }
            let noData = text == nil && base64 == nil
            let noClose = code == nil && reason == nil
            if op == .open {
                guard let url, url.utf8.count <= 2048, url.lowercased().hasPrefix("wss://"),
                      socketID == nil, noData, noClose, let protocols, protocols.count <= 16 else { return false }
                return protocols.allSatisfy { (1...128).contains($0.utf8.count) } && Set(protocols).count == protocols.count
            }
            guard url == nil, protocols == nil, let socketID, UUID(uuidString: socketID) != nil else { return false }
            switch op {
            case .receive: return noData && noClose
            case .send:
                return noClose && (text == nil) != (base64 == nil) &&
                    (text?.utf8.count ?? base64?.count ?? 0) <= MacOSReviewedHTTP.requestBodyLimit
            case .close:
                guard let code, let reason else { return false }
                return noData && (code == 1000 || (3000...4999).contains(code)) && reason.utf8.count <= 123
            default: return false
            }
        }
    }

    private let transport: MacOSReviewedHTTP
    private let open: Open
    private let allowed: Permission
    private var active: (id: String, channel: MacOSReviewedSocketTransport)?
    private var opening = false
    private var stopped = false
    private var busy = Set<Packet.Op>()

    init(transport: MacOSReviewedHTTP, allowed: @escaping Permission, open: @escaping Open) {
        self.transport = transport
        self.allowed = allowed
        self.open = open
    }

    func stop() {
        stopped = true
        active?.channel.close(code: 1001, reason: "")
        active = nil
    }

    func perform(_ packet: Packet) async throws -> Packet {
        guard !stopped, packet.valid, let op = packet.op, allowed(), !Task.isCancelled else { throw Failure.denied }
        if op == .open, let url = packet.url, let protocols = packet.protocols {
            guard !opening, active == nil, busy.isEmpty else { throw Failure.limit }
            opening = true
            defer { opening = false }
            let (destination, address) = try await transport.socketEndpoint(url, allowed: allowed)
            guard !stopped, allowed(), !Task.isCancelled else { throw Failure.denied }
            let channel = try await open(destination, address, protocols, allowed)
            guard !stopped, allowed(), !Task.isCancelled else {
                channel.close(code: 1001, reason: "")
                throw Failure.denied
            }
            let id = UUID().uuidString
            active = (id, channel)
            return Packet(socketID: id, protocol: channel.negotiatedProtocol)
        }
        guard let (id, channel) = active, id == packet.socketID, busy.insert(op).inserted else { throw Failure.denied }
        defer { busy.remove(op) }
        do {
            let result: Packet
            switch op {
            case .open: throw Failure.denied
            case .close:
                active = nil
                channel.close(code: packet.code ?? 1000, reason: packet.reason ?? "")
                return Packet(code: packet.code, reason: packet.reason)
            case .send:
                try await channel.send(packet.base64 ?? Data((packet.text ?? "").utf8), binary: packet.base64 != nil)
                result = Packet()
            case .receive:
                let message = try await channel.receive()
                guard message.bytes.count <= 4096 else { throw Failure.limit }
                if let code = message.closeCode {
                    result = Packet(code: code, reason: String(decoding: message.bytes, as: UTF8.self), abnormal: code == 1006)
                } else if message.binary { result = Packet(base64: message.bytes) }
                else {
                    guard let text = String(data: message.bytes, encoding: .utf8) else { throw Failure.response }
                    result = Packet(text: text)
                }
            }
            guard active?.id == id, allowed(), !Task.isCancelled else { throw Failure.denied }
            if result.code != nil { active = nil }
            return result
        } catch {
            if active?.id == id { active = nil; channel.close(code: 1001, reason: "") }
            throw error
        }
    }
}
