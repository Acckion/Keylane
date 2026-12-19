import CFNetwork
import Darwin
import Foundation
import Network
import Security

/// Small app-owned transport for reviewed public origins. The socket dials the
/// exact address screened by policy. The original name remains the HTTP Host,
/// SNI and TLS trust name. No ambient cookies or credentials are used.
/// Trial fetch can instead entrust final resolution to a local CONNECT proxy.
struct MacOSReviewedHTTP: Sendable {
    static let capability = "data.http.read"
    static let writeCapability = "data.http.write"
    static let authenticationCapability = "data.http.authenticate"
    static let readMethods: Set<String> = ["GET", "HEAD", "OPTIONS"]
    static let writeMethods: Set<String> = ["POST", "PUT", "PATCH", "DELETE"]
    static let requestBodyLimit = 4 * 1024
    static let requestHeaderLimit = 8
    static let requestHeaders: Set<String> = ["accept", "accept-language", "content-type", "if-none-match",
        "if-modified-since", "if-match", "if-unmodified-since", "idempotency-key"]
    static let bodyLimit = 64 * 1024
    static let headerLimit = 12 * 1024

    enum Failure: String, Error { case denied, unavailable, response, limit, timeout }

    struct Reply: Sendable, Equatable {
        let status: Int
        let headers: [String: String]
        let body: Data
        let url: String
    }

    struct Request: Sendable {
        let url: String
        let method: String
        let headers: [String: String]
        var body: Data? = nil
        var redirect: String? = nil
        var writes: Bool { MacOSReviewedHTTP.writeMethods.contains(method) }
        var authenticated: Bool { headers.keys.contains { $0.lowercased() == "authorization" } }
    }

    struct Destination: Sendable {
        let url: URL
        let host: String
        let scheme: String
        let target: String
        var port: UInt16 { scheme == "https" ? 443 : 80 }

        init(_ raw: String, allowing hosts: Set<String>) throws {
            guard raw.utf8.count <= 2048, raw.utf8.allSatisfy({ (33...126).contains($0) }),
                  !raw.contains("\\"), let components = URLComponents(string: raw),
                  let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = components.host?.lowercased(), hosts.contains(host),
                  components.percentEncodedHost?.lowercased() == host,
                  host.contains("."), host.count <= 253,
                  ![".local", ".internal", ".localhost", ".home.arpa"].contains(where: { host.hasSuffix($0) }),
                  host.split(separator: ".").last?.utf8.contains(where: { (97...122).contains($0) }) == true,
                  !components.percentEncodedPath.hasPrefix("//"),
                  host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy(Self.validLabel),
                  components.user == nil, components.password == nil, components.fragment == nil,
                  components.port == nil || components.port == (scheme == "https" ? 443 : 80),
                  let url = components.url else { throw Failure.denied }
            self.url = url
            self.host = host
            self.scheme = scheme
            target = (components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath)
                + (components.percentEncodedQuery.map { "?" + $0 } ?? "")
        }

        private static func validLabel(_ label: Substring) -> Bool {
            !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-"
                && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }

        func wire(method: String, headers: [String: String], body: Data?) -> Data {
            let fields = headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\r\n" }.joined()
            let length = body.map { "Content-Length: \($0.count)\r\n" } ?? ""
            return Data("\(method) \(target) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\nAccept-Encoding: identity\r\n\(fields)\(length)\r\n".utf8) + (body ?? Data())
        }
    }

    typealias Resolve = @Sendable (String) async throws -> [IPv4Address]
    typealias OpenStream = @Sendable (Destination, IPv4Address, Data) async throws -> MacOSReviewedHTTPBodyStream.Source
    typealias ExchangeBytes = @Sendable (Destination, IPv4Address, Data) async throws -> Data
    #if KEYLANE_LOCAL_STORE_TEST
    var trialAuthentication = false
    var localProxy: (@Sendable (URL) -> NWEndpoint?)?

    static func trialTransport(host: String) -> Self {
        var client = Self(hosts: [host], resolve: { try await resolvePublicIPv4($0, checkIPv6: true) })
        client.localProxy = systemProxy
        return client
    }

    static func systemProxy(_ url: URL) -> NWEndpoint? {
        guard url.scheme?.lowercased() == "https",
              let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
              let proxies = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[String: Any]],
              let first = proxies.first,
              first[kCFProxyTypeKey as String] as? String == kCFProxyTypeHTTPS as String,
              let name = first[kCFProxyHostNameKey as String] as? String,
              let number = first[kCFProxyPortNumberKey as String] as? Int,
              let raw = UInt16(exactly: number), raw > 0, let port = NWEndpoint.Port(rawValue: raw) else { return nil }
        switch name.lowercased() {
        case "localhost", "127.0.0.1": return .hostPort(host: .ipv4(.loopback), port: port)
        case "::1": return .hostPort(host: .ipv6(.loopback), port: port)
        default: return nil
        }
    }

    static func proxyAnswersAllowed(_ answers: [IPv4Address]) -> Bool {
        guard (1...16).contains(answers.count) else { return false }
        let fake = answers.filter { ip in
            let bytes = Array(ip.rawValue)
            return bytes[0] == 198 && (18...19).contains(bytes[1])
        }
        return fake.count == answers.count || answers.allSatisfy(isPublic)
    }
    #endif
    private let hosts: Set<String>
    private let resolve: Resolve
    private let exchange: ExchangeBytes
    private let openStream: OpenStream

    init(hosts: Set<String>, resolve: @escaping Resolve = { try await resolvePublicIPv4($0) },
         exchange: @escaping ExchangeBytes = { try await Connection.request($0, address: .ipv4($1), bytes: $2) },
         openStream: @escaping OpenStream = { try await Connection.open($0, address: $1, bytes: $2) }) {
        self.hosts = hosts
        self.resolve = resolve
        self.exchange = exchange
        self.openStream = openStream
    }

    func socketEndpoint(_ raw: String, allowed: @Sendable () -> Bool) async throws -> (Destination, IPv4Address) {
        guard raw.prefix(6).lowercased() == "wss://", allowed() else { throw Failure.denied }
        let destination = try Destination("https://" + raw.dropFirst(6), allowing: hosts)
        try Task.checkCancellation()
        let addresses = try await resolve(destination.host)
        try Task.checkCancellation()
        guard allowed(), addresses.count <= 16, addresses.allSatisfy(Self.isPublic),
              let address = addresses.first else { throw Failure.denied }
        return (destination, address)
    }

    private static func validAuthorization(_ value: String) -> Bool {
        let parts = value.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty else { return false }
        switch parts[0].lowercased() {
        case "basic":
            guard let decoded = Data(base64Encoded: String(parts[1])), decoded.contains(58) else { return false }
            return decoded.allSatisfy { $0 >= 32 && $0 != 127 }
        case "bearer":
            let token = parts[1].prefix { $0 != "=" }
            return !token.isEmpty &&
                token.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95, 126, 43, 47].contains($0) } &&
                parts[1].dropFirst(token.count).allSatisfy { $0 == "=" }
        default: return false
        }
    }

    func fetch(_ input: Request, allowAuthentication: Bool = false,
               authorized: @Sendable () -> Bool = { true }) async throws -> Reply {
        guard Self.readMethods.contains(input.method) || input.writes,
              input.headers.count <= Self.requestHeaderLimit,
              input.body == nil || input.writes,
              input.redirect == nil || input.redirect == "follow" || input.redirect == "error" else { throw Failure.denied }
        guard (input.body?.count ?? 0) <= Self.requestBodyLimit else { throw Failure.limit }
        var headers = try checkedHeaders(input, allowAuthentication: allowAuthentication)
        var destination = try Destination(input.url, allowing: hosts)
        let origin = destination.host
        guard !(input.writes || input.authenticated) || destination.scheme == "https" else { throw Failure.denied }
        var method = input.method
        var body = input.body
        for hop in 0...2 {
            try Task.checkCancellation()
            guard authorized() else { throw Failure.denied }
            let answers = try await resolve(destination.host)
            try Task.checkCancellation()
            let bytes = destination.wire(method: method, headers: headers, body: body)
            let wire: Data
            #if KEYLANE_LOCAL_STORE_TEST
            if destination.scheme == "https", let endpoint = localProxy?(destination.url) {
                guard authorized(), Self.proxyAnswersAllowed(answers) else { throw Failure.denied }
                wire = try await Connection.request(destination, address: .name(destination.host, nil),
                                                    bytes: bytes, proxy: endpoint)
            } else {
                wire = try await directExchange(destination, answers, bytes, authorized)
            }
            #else
            wire = try await directExchange(destination, answers, bytes, authorized)
            #endif
            try Task.checkCancellation()
            let reply = try Self.decode(wire, url: destination.url.absoluteString, head: method == "HEAD")
            guard [301, 302, 303, 307, 308].contains(reply.status) else { return reply }
            guard input.redirect != "error", hop < 2, let location = reply.headers["location"], !location.contains("\\"),
                  location.utf8.allSatisfy({ (33...126).contains($0) }),
                  let redirect = URL(string: location, relativeTo: destination.url)?.absoluteURL else { throw Failure.denied }
            let next = try Destination(redirect.absoluteString, allowing: hosts)
            guard next.host == origin, destination.scheme != "https" || next.scheme == "https" else { throw Failure.denied }
            if ((reply.status == 301 || reply.status == 302) && method == "POST") ||
                (reply.status == 303 && method != "GET" && method != "HEAD") {
                method = "GET"
                body = nil
                headers.removeValue(forKey: "content-type")
                headers.removeValue(forKey: "idempotency-key")
            }
            destination = next
        }
        throw Failure.denied
    }

    private func directExchange(_ destination: Destination, _ answers: [IPv4Address], _ bytes: Data,
                                _ authorized: @Sendable () -> Bool) async throws -> Data {
        guard authorized(), answers.count <= 16, answers.allSatisfy(Self.isPublic),
              let address = answers.first else { throw Failure.denied }
        return try await exchange(destination, address, bytes)
    }

    private func checkedHeaders(_ input: Request, allowAuthentication: Bool) throws -> [String: String] {
        guard input.headers.count <= Self.requestHeaderLimit else { throw Failure.denied }
        var headers: [String: String] = [:]
        for (name, value) in input.headers {
            let lower = name.lowercased()
            guard headers[lower] == nil, value.utf8.count <= 512,
                  value.utf8.allSatisfy({ (32...126).contains($0) }) else { throw Failure.denied }
            #if KEYLANE_LOCAL_STORE_TEST
            if trialAuthentication && ["authorization", "x-api-key", "api-key"].contains(lower) {
                guard !value.isEmpty, URLComponents(string: input.url)?.scheme?.lowercased() == "https" else {
                    throw Failure.denied
                }
                headers[lower] = value
                continue
            }
            #endif
            if lower == "authorization" {
                guard allowAuthentication, Self.validAuthorization(value) else { throw Failure.denied }
            } else if !Self.requestHeaders.contains(lower) { throw Failure.denied }
            headers[lower] = value
        }
        return headers
    }

    func openJSON(_ input: Request, allowAuthentication: Bool,
                  authorized: @escaping @Sendable () -> Bool) async throws -> MacOSReviewedHTTPBodyStream {
        guard input.method == "GET", input.body == nil,
              input.redirect == nil || input.redirect == "follow" || input.redirect == "error" else { throw Failure.denied }
        let headers = try checkedHeaders(input, allowAuthentication: allowAuthentication)
        var destination = try Destination(input.url, allowing: hosts)
        let host = destination.host
        guard !input.authenticated || destination.scheme == "https" else { throw Failure.denied }
        for hop in 0...2 {
            try Task.checkCancellation()
            guard authorized() else { throw Failure.denied }
            let answers = try await resolve(destination.host)
            try Task.checkCancellation()
            guard authorized(), !answers.isEmpty, answers.count <= 16, answers.allSatisfy(Self.isPublic),
                  let address = answers.first else { throw Failure.denied }
            let source = try await openStream(destination, address, destination.wire(method: "GET", headers: headers, body: nil))
            let stream = MacOSReviewedHTTPBodyStream(source: source, authorized: authorized)
            do {
                let (status, fields) = try await stream.readHeader()
                if (200...299).contains(status), status != 204 { return stream }
                source.close()
                guard [301, 302, 303, 307, 308].contains(status) else { throw Failure.response }
                guard input.redirect != "error", hop < 2, let location = fields["location"], !location.contains("\\"),
                      location.utf8.allSatisfy({ (33...126).contains($0) }),
                      let redirect = URL(string: location, relativeTo: destination.url)?.absoluteURL else { throw Failure.denied }
                let next = try Destination(redirect.absoluteString, allowing: hosts)
                guard next.host == host, destination.scheme != "https" || next.scheme == "https" else { throw Failure.denied }
                destination = next
            } catch {
                source.close()
                throw error
            }
        }
        throw Failure.denied
    }

    // Start conservatively with IPv4 only. Requiring all answers to be public
    // and dialing a checked literal avoids relying on a second DNS lookup.
    static func isPublic(_ address: IPv4Address) -> Bool {
        let bytes = Array(address.rawValue)
        let (a, b, c) = (bytes[0], bytes[1], bytes[2])
        if [0, 10, 127].contains(a) || a >= 224 { return false }
        if a == 100 && (64...127).contains(b) || a == 169 && b == 254 ||
            a == 172 && (16...31).contains(b) || a == 192 && b == 168 { return false }
        if a == 192 && ((b == 0 && [0, 2].contains(c)) || (b == 88 && c == 99)) ||
            a == 198 && ([18, 19].contains(b) || (b == 51 && c == 100)) ||
            a == 203 && b == 0 && c == 113 { return false }
        return true
    }

    static func permitsIPv6Answer(_ address: IPv6Address) -> Bool {
        let bytes = Array(address.rawValue)
        // The proxy may resolve AAAA even when the direct transport uses IPv4.
        // Permit dual-stack Fake-IP (2001:2::/48), reject local and transition addresses.
        return bytes[0] & 0xe0 == 0x20 && !bytes.starts(with: [0x20, 1, 0x0d, 0xb8])
            && !bytes.starts(with: [0x20, 2]) && !bytes.starts(with: [0x20, 1, 0, 0])
    }

    private static let resolverSlots = DispatchSemaphore(value: 4)

    private static func resolvePublicIPv4(_ host: String, checkIPv6: Bool = false) async throws -> [IPv4Address] {
        let pending = OneShot<[IPv4Address]>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard pending.arm(continuation) else { return }
                guard resolverSlots.wait(timeout: .now()) == .success else {
                    pending.finish(.failure(Failure.unavailable)); return
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
                    pending.finish(.failure(Failure.timeout))
                }
                DispatchQueue.global(qos: .utility).async {
                    defer { resolverSlots.signal() }
                    var hints = addrinfo()
                    hints.ai_family = checkIPv6 ? AF_UNSPEC : AF_INET
                    hints.ai_socktype = SOCK_STREAM
                    var head: UnsafeMutablePointer<addrinfo>?
                    guard getaddrinfo(host, nil, &hints, &head) == 0, let first = head else {
                        pending.finish(.failure(Failure.unavailable)); return
                    }
                    defer { freeaddrinfo(first) }
                    var list: [IPv4Address] = []
                    var cursor: UnsafeMutablePointer<addrinfo>? = first
                    while let info = cursor?.pointee {
                        if checkIPv6 && info.ai_family == AF_INET6 {
                            guard info.ai_addrlen >= socklen_t(MemoryLayout<sockaddr_in6>.size), let addr = info.ai_addr else {
                                pending.finish(.failure(Failure.denied)); return
                            }
                            var ip = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                            guard let address = IPv6Address(withUnsafeBytes(of: &ip) { Data($0) }),
                                  permitsIPv6Answer(address) else {
                                pending.finish(.failure(Failure.denied)); return
                            }
                            cursor = info.ai_next
                            continue
                        }
                        guard list.count < 16, info.ai_family == AF_INET,
                              info.ai_addrlen >= socklen_t(MemoryLayout<sockaddr_in>.size), let addr = info.ai_addr else {
                            pending.finish(.failure(Failure.denied)); return
                        }
                        var ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                        if let address = IPv4Address(Data(bytes: &ip, count: MemoryLayout<in_addr>.size)), !list.contains(address) {
                            list.append(address)
                        }
                        cursor = info.ai_next
                    }
                    pending.finish(.success(list))
                }
            }
        } onCancel: {
            pending.finish(.failure(CancellationError()))
        }
    }

    static func decode(_ wire: Data, url: String, head: Bool = false) throws -> Reply {
        guard wire.count <= headerLimit + bodyLimit + 16 * 1024,
              let marker = wire.range(of: Data([13, 10, 13, 10])), marker.lowerBound <= headerLimit,
              let header = String(data: wire[..<marker.lowerBound], encoding: .ascii) else { throw Failure.response }
        let (code, fields) = try parseHeader(header)
        let body = Data(wire[marker.upperBound...])
        let decoded: Data
        if head || code == 204 || code == 304 {
            guard body.isEmpty else { throw Failure.response }
            decoded = Data()
        } else if let transfer = fields["transfer-encoding"] {
            guard transfer.lowercased() == "chunked", fields["content-length"] == nil else { throw Failure.response }
            decoded = try decodeChunks(body)
        } else {
            guard body.count <= bodyLimit else { throw Failure.limit }
            if let length = fields["content-length"] {
                guard !length.isEmpty, length.utf8.allSatisfy({ (48...57).contains($0) }), Int(length) == body.count else { throw Failure.response }
            }
            decoded = body
        }
        return .init(status: code, headers: fields.filter { ["content-type", "etag", "last-modified", "location"].contains($0.key) },
                     body: decoded, url: url)
    }

    static func parseHeader(_ header: String) throws -> (Int, [String: String]) {
        let lines = header.components(separatedBy: "\r\n")
        guard let first = lines.first, lines.count <= 81 else { throw Failure.response }
        let status = first.split(separator: " ", maxSplits: 2)
        guard status.count >= 2, ["HTTP/1.0", "HTTP/1.1"].contains(status[0]),
              status[1].count == 3, let code = Int(status[1]), (200...599).contains(code) else { throw Failure.response }
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw Failure.response }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            guard !name.isEmpty, name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
                  value.utf8.allSatisfy({ $0 == 9 || (32...126).contains($0) }) else { throw Failure.response }
            if ["location", "content-encoding", "transfer-encoding", "content-length", "content-type", "etag", "last-modified"].contains(name) {
                guard fields[name] == nil else { throw Failure.response }
                fields[name] = value
            }
        }
        guard fields["content-encoding"]?.lowercased() ?? "identity" == "identity" else { throw Failure.response }
        return (code, fields)
    }

    private static func decodeChunks(_ body: Data) throws -> Data {
        let eol = Data([13, 10])
        var cursor = body.startIndex
        var decoded = Data()
        for _ in 0..<1024 {
            guard let marker = body.range(of: eol, in: cursor..<min(body.endIndex, cursor + 128)),
                  let line = String(data: body[cursor..<marker.lowerBound], encoding: .ascii),
                  let digits = line.split(separator: ";", maxSplits: 1).first, !digits.isEmpty, digits.count <= 8,
                  let count = Int(digits, radix: 16), count >= 0 else { throw Failure.response }
            cursor = marker.upperBound
            if count == 0 {
                // No trailers in this subset. Do not interpret further headers.
                guard body[cursor...] == eol else { throw Failure.response }
                return decoded
            }
            guard count <= bodyLimit - decoded.count else { throw Failure.limit }
            guard cursor + count + 2 <= body.endIndex, body[(cursor + count)..<(cursor + count + 2)] == eol else {
                throw Failure.response
            }
            decoded.append(body[cursor..<(cursor + count)])
            cursor += count + 2
        }
        throw Failure.limit
    }

    private final class OneShot<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, any Error>?
        private var outcome: Result<T, any Error>?

        func arm(_ value: CheckedContinuation<T, any Error>) -> Bool {
            let existing = lock.withLock {
                if outcome == nil { continuation = value }
                return outcome
            }
            if let existing { value.resume(with: existing); return false }
            return true
        }

        func finish(_ result: Result<T, any Error>) {
            let waiting = lock.withLock {
                guard outcome == nil else { return nil as CheckedContinuation<T, any Error>? }
                outcome = result
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(with: result)
        }
    }

    private final class Connection: @unchecked Sendable {
        private let link: NWConnection
        private let queue = DispatchQueue(label: "org.keylane.extension.http")
        private let latch = OneShot<Data>()
        private var accumulated = Data()

        init(_ destination: Destination, address: NWEndpoint.Host, proxy: NWEndpoint? = nil) {
            let parameters: NWParameters
            if destination.scheme == "https" {
                let tls = NWProtocolTLS.Options()
                let hostname = destination.host
                sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, hostname)
                sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
                sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, token, reply in
                    let trust = sec_trust_copy_ref(token).takeRetainedValue()
                    let policy = SecPolicyCreateSSL(true, hostname as CFString)
                    let verified = SecTrustSetPolicies(trust, policy) == errSecSuccess
                        && SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess
                        && SecTrustEvaluateWithError(trust, nil)
                    reply(verified)
                }, queue)
                parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
            } else { parameters = .tcp }
            #if KEYLANE_LOCAL_STORE_TEST
            if let proxy {
                let context = NWParameters.PrivacyContext(description: "Extension HTTPS")
                var configuration = ProxyConfiguration(httpCONNECTProxy: proxy)
                configuration.allowFailover = false
                context.proxyConfigurations = [configuration]
                parameters.setPrivacyContext(context)
            }
            #endif
            link = NWConnection(host: address, port: NWEndpoint.Port(rawValue: destination.port)!, using: parameters)
        }

        static func request(_ destination: Destination, address: NWEndpoint.Host, bytes: Data, proxy: NWEndpoint? = nil) async throws -> Data {
            let stream = Connection(destination, address: address, proxy: proxy)
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    guard stream.latch.arm(continuation) else { return }
                    stream.start(bytes)
                }
            } onCancel: { stream.finish(.failure(CancellationError())) }
        }

        static func open(_ destination: Destination, address: IPv4Address, bytes: Data) async throws -> MacOSReviewedHTTPBodyStream.Source {
            let connection = Connection(destination, address: .ipv4(address))
            do {
                _ = try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        guard connection.latch.arm(continuation) else { return }
                        connection.start(bytes, pulling: true)
                    }
                } onCancel: { connection.finish(.failure(CancellationError())) }
            } catch {
                connection.link.cancel()
                throw error
            }
            return .init(read: { try await connection.pull() }, close: { connection.link.cancel() })
        }

        private func pull() async throws -> MacOSReviewedHTTPBodyStream.Chunk {
            let pending = OneShot<MacOSReviewedHTTPBodyStream.Chunk>()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    guard pending.arm(continuation) else { return }
                    queue.asyncAfter(deadline: .now() + 5) { [weak pending] in
                        pending?.finish(.failure(Failure.timeout))
                    }
                    link.receive(minimumIncompleteLength: 1, maximumLength: MacOSReviewedHTTPBodyStream.chunkLimit) { bytes, _, complete, error in
                        if error != nil { pending.finish(.failure(Failure.unavailable)) }
                        else { pending.finish(.success(.init(bytes: bytes ?? Data(), end: complete))) }
                    }
                }
            } onCancel: {
                pending.finish(.failure(CancellationError()))
                self.link.cancel()
            }
        }

        private func start(_ bytes: Data, pulling: Bool = false) {
            link.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.link.send(content: bytes, completion: .contentProcessed { [weak self] error in
                        if error != nil { self?.finish(.failure(Failure.unavailable)) }
                        else if pulling { self?.latch.finish(.success(Data())) }
                        else { self?.read() }
                    })
                case .failed, .cancelled: self.finish(.failure(Failure.unavailable))
                default: break
                }
            }
            queue.asyncAfter(deadline: .now() + 5) { [weak self] in
                if pulling { self?.latch.finish(.failure(Failure.timeout)) }
                else { self?.finish(.failure(Failure.timeout)) }
            }
            link.start(queue: queue)
        }

        private func read() {
            link.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, complete, error in
                guard let self else { return }
                if let data {
                    self.accumulated.append(data)
                    guard self.accumulated.count <= headerLimit + bodyLimit + 16 * 1024 else {
                        self.finish(.failure(Failure.limit)); return
                    }
                }
                if error != nil { self.finish(.failure(Failure.unavailable)) }
                else if complete { self.finish(.success(self.accumulated)) }
                else { self.read() }
            }
        }

        private func finish(_ result: Result<Data, any Error>) {
            latch.finish(result)
            link.cancel()
        }
    }
}
