import CryptoKit
import Foundation
import Network
import Security

/// A connected, encrypted byte stream. Tests provide an in-memory peer at this boundary.
protocol ReviewedSocketWire: Sendable {
    var authorized: @Sendable () -> Bool { get }
    func didUpgrade()
    func stop(finalFrame: Data?)
    func guarded<T: Sendable>(_ work: () async throws -> T) async throws -> T
    func write(_ data: Data) async throws
    func read() async throws -> Data
}

extension ReviewedSocketWire {
    func stop() { stop(finalFrame: nil) }
}

/// The broker maps wss to an allowlisted HTTPS destination before DNS screening.
final class MacOSReviewedSocketTransport: @unchecked Sendable {
    typealias Failure = MacOSReviewedHTTP.Failure
    typealias Message = (bytes: Data, binary: Bool, closeCode: Int?)
    let negotiatedProtocol: String
    private let wire: any ReviewedSocketWire
    private let reader: Reader

    private init(_ wire: any ReviewedSocketWire, selected: String, pending: Data) {
        self.wire = wire
        negotiatedProtocol = selected
        reader = Reader(wire, pending: pending)
    }

    static func open(destination: MacOSReviewedHTTP.Destination, address: IPv4Address,
                     protocols: [String], authorized: @escaping @Sendable () -> Bool) async throws -> MacOSReviewedSocketTransport {
        try Task.checkCancellation()
        guard authorized(), MacOSReviewedHTTP.isPublic(address) else { throw Failure.denied }
        return try await upgrade(destination, protocols: protocols, wire: Wire(destination.host, address, authorized))
    }

    static func upgrade(_ destination: MacOSReviewedHTTP.Destination, protocols: [String],
                        wire: any ReviewedSocketWire) async throws -> MacOSReviewedSocketTransport {
        let nonce = random(16).base64EncodedString()
        return try await wire.guarded {
            let bytes = try request(destination, protocols, nonce)
            try await wire.write(bytes)
            var pending = Data()
            let separator = Data([13, 10, 13, 10])
            while true {
                if let end = pending.range(of: separator) {
                    guard end.upperBound <= MacOSReviewedHTTP.headerLimit else { throw Failure.limit }
                    let selected = try validate(pending.prefix(end.lowerBound), protocols, nonce)
                    wire.didUpgrade()
                    return MacOSReviewedSocketTransport(wire, selected: selected, pending: Data(pending[end.upperBound...]))
                }
                guard pending.count < MacOSReviewedHTTP.headerLimit else { throw Failure.limit }
                pending += try await wire.read()
            }
        }
    }

    func send(_ bytes: Data, binary: Bool) async throws {
        try await wire.guarded {
            guard bytes.count <= 4096 else { throw Failure.limit }
            guard binary || String(data: bytes, encoding: .utf8) != nil else { throw Failure.response }
            try await wire.write(Self.frame(binary ? 2 : 1, bytes))
        }
    }

    func receive() async throws -> Message {
        let message = try await wire.guarded { try await reader.next() }
        if let code = message.closeCode {
            close(code: code, reason: String(decoding: message.bytes, as: UTF8.self))
        }
        return message
    }

    func close(code: Int, reason: String) {
        guard wire.authorized(), reason.utf8.count <= 123,
              code == 1005 || Self.validClose(code) else { wire.stop(); return }
        let payload = code == 1005 ? Data() :
            Data([UInt8(code >> 8), UInt8(truncatingIfNeeded: code)]) + Data(reason.utf8)
        wire.stop(finalFrame: Self.frame(8, payload))
    }

    private static func validClose(_ code: Int) -> Bool {
        (1000...1003).contains(code) || (1007...1014).contains(code) || (3000...4999).contains(code)
    }
    deinit { wire.stop() }

    private static func random(_ count: Int) -> Data {
        Data((0..<count).map { _ in UInt8.random(in: .min ... .max) })
    }

    static func request(_ d: MacOSReviewedHTTP.Destination, _ protocols: [String], _ nonce: String) throws -> Data {
        guard d.scheme == "https", protocols.count <= 16, Set(protocols).count == protocols.count,
              protocols.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 && $0.utf8.allSatisfy(token) })
        else { throw Failure.denied }
        var lines = ["GET \(d.target) HTTP/1.1", "Host: \(d.host)", "Upgrade: websocket",
                     "Connection: Upgrade", "Sec-WebSocket-Key: \(nonce)", "Sec-WebSocket-Version: 13"]
        if !protocols.isEmpty { lines.append("Sec-WebSocket-Protocol: " + protocols.joined(separator: ", ")) }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    private static func token(_ b: UInt8) -> Bool {
        (33...126).contains(b) && !"()<>@,;:\\\"/[]?={}".utf8.contains(b)
    }

    static func validate(_ data: Data, _ protocols: [String], _ nonce: String) throws -> String {
        guard let text = String(data: data, encoding: .ascii) else { throw Failure.response }
        let lines = text.components(separatedBy: "\r\n")
        guard let status = lines.first, status.hasPrefix("HTTP/1.1 101 "),
              lines.allSatisfy({ $0.utf8.allSatisfy { $0 == 9 || (32...126).contains($0) } })
        else { throw Failure.response }
        var fields = [String: String]()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex,
                  line[..<colon].utf8.allSatisfy(token) else { throw Failure.response }
            let name = line[..<colon].lowercased()
            guard fields[name] == nil else { throw Failure.response }
            fields[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        // RFC 6455 requires SHA-1 for the challenge response, independent of TLS trust.
        let challenge = Data((nonce + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)
        guard fields["sec-websocket-accept"] == Data(Insecure.SHA1.hash(data: challenge)).base64EncodedString(),
              fields["upgrade"]?.lowercased() == "websocket",
              fields["connection"]?.lowercased().split(separator: ",").contains(where: {
                  $0.trimmingCharacters(in: .whitespaces) == "upgrade"
              }) == true, fields["sec-websocket-extensions"] == nil,
              fields["content-length"] == nil, fields["transfer-encoding"] == nil else { throw Failure.response }
        guard let selected = fields["sec-websocket-protocol"] else { return "" }
        guard protocols.contains(selected) else { throw Failure.response }
        return selected
    }

    static func frame(_ opcode: UInt8, _ payload: Data) -> Data {
        let mask = random(4)
        var result = Data([128 | opcode])
        if payload.count < 126 { result.append(128 | UInt8(payload.count)) }
        else { result.append(contentsOf: [254, UInt8(payload.count >> 8), UInt8(truncatingIfNeeded: payload.count)]) }
        result += mask
        for (i, byte) in payload.enumerated() { result.append(byte ^ mask[i % 4]) }
        return result
    }

    struct Decoder {
        enum Event { case message(Message), ping(Data) }
        var pending = Data()
        private var kind: UInt8?
        private var partial = Data()

        mutating func pop() throws -> Event? {
            while pending.count >= 2 {
                let start = pending.startIndex
                let a = pending[start], b = pending[start + 1]
                let op = a & 15, final = a >= 128
                guard a & 112 == 0, b < 128, [0,1,2,8,9,10].contains(op),
                      op < 8 || (final && b <= 125) else { throw Failure.response }
                var length = Int(b), header = 2
                guard length != 127 else { throw Failure.limit }
                if length == 126 {
                    guard pending.count >= 4 else { return nil }
                    length = Int(pending[start + 2]) * 256 + Int(pending[start + 3])
                    guard length >= 126 else { throw Failure.response }
                    header = 4
                }
                guard length + (op < 8 ? partial.count : 0) <= 4096 else { throw Failure.limit }
                guard pending.count >= header + length else { return nil }
                let payload = Data(pending.dropFirst(header).prefix(length))
                pending.removeFirst(header + length)
                switch op {
                case 8:
                    if length == 0 { return .message((Data(), false, 1005)) }
                    guard length >= 2 else { throw Failure.response }
                    let code = Int(payload[0]) * 256 + Int(payload[1])
                    let reason = Data(payload.dropFirst(2))
                    guard validClose(code),
                          String(data: reason, encoding: .utf8) != nil else { throw Failure.response }
                    return .message((reason, false, code))
                case 9: return .ping(payload)
                case 10: continue
                default:
                    guard (op == 0) == (kind != nil) else { throw Failure.response }
                    if op != 0 { kind = op }
                    partial += payload
                    if final {
                        defer { kind = nil; partial = Data() }
                        guard kind == 2 || String(data: partial, encoding: .utf8) != nil else { throw Failure.response }
                        return .message((partial, kind == 2, nil))
                    }
                }
            }
            return nil
        }
    }

    private actor Reader {
        let wire: any ReviewedSocketWire
        var decoder = Decoder()
        var busy = false
        init(_ wire: any ReviewedSocketWire, pending: Data) {
            self.wire = wire
            decoder.pending = pending
        }
        func next() async throws -> Message {
            guard !busy else { throw Failure.unavailable }
            busy = true
            defer { busy = false }
            while true {
                switch try decoder.pop() {
                case .message(let message): return message
                case .ping(let data): try await wire.write(frame(10, data))
                case nil: decoder.pending += try await wire.read()
                }
            }
        }
    }

    private final class Wire: ReviewedSocketWire, @unchecked Sendable {
        let link: NWConnection
        let authorized: @Sendable () -> Bool
        let timeout: DispatchSourceTimer
        let watch: DispatchSourceTimer
        private let lock = NSLock()
        private var stopped = false

        init(_ hostname: String, _ address: IPv4Address, _ authorized: @escaping @Sendable () -> Bool) {
            self.authorized = authorized
            let queue = DispatchQueue(label: "org.keylane.extension.socket")
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, hostname)
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, token, reply in
                let trust = sec_trust_copy_ref(token).takeRetainedValue()
                reply(SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, hostname as CFString)) == errSecSuccess
                      && SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess
                      && SecTrustEvaluateWithError(trust, nil))
            }, queue)
            let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
            parameters.preferNoProxies = true
            link = NWConnection(host: .ipv4(address), port: .https, using: parameters)
            timeout = DispatchSource.makeTimerSource(queue: queue)
            watch = DispatchSource.makeTimerSource(queue: queue)
            timeout.schedule(deadline: .now() + 10)
            timeout.setEventHandler { [weak self] in self?.stop() }
            watch.schedule(deadline: .now(), repeating: .milliseconds(100))
            watch.setEventHandler { [weak self] in if !authorized() { self?.stop() } }
            link.start(queue: queue)
            timeout.resume()
            watch.resume()
        }

        func didUpgrade() { timeout.cancel() }

        func stop(finalFrame: Data?) {
            let first = lock.withLock {
                defer { stopped = true }
                return !stopped
            }
            guard first else { return }
            timeout.cancel()
            watch.cancel()
            // Best effort only. Never queue a close frame for cancellation or lost authorization.
            if let finalFrame, authorized() {
                link.send(content: finalFrame, completion: .contentProcessed { _ in })
                link.cancel()
            } else {
                link.forceCancel()
            }
        }

        func check() throws {
            try Task.checkCancellation()
            guard authorized() else { throw Failure.denied }
            guard !lock.withLock({ stopped }) else { throw Failure.unavailable }
        }

        func guarded<T: Sendable>(_ work: () async throws -> T) async throws -> T {
            try await withTaskCancellationHandler {
                do {
                    try check()
                    let result = try await work()
                    try check()
                    return result
                } catch {
                    stop()
                    throw error
                }
            } onCancel: { self.stop() }
        }

        func write(_ data: Data) async throws {
            try check()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                link.send(content: data, completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume() }
                })
            }
        }

        func read() async throws -> Data {
            try check()
            return try await withCheckedThrowingContinuation { continuation in
                link.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let data, !data.isEmpty { continuation.resume(returning: data) }
                    else { continuation.resume(throwing: Failure.unavailable) }
                }
            }
        }
    }
}
