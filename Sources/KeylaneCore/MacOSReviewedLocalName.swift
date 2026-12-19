import Darwin
import Foundation
import Synchronization

struct MacOSReviewedLocalName: Sendable {
    private let approvedName: String
    private let authorized: @Sendable () -> Bool
    private let resolve: (@Sendable (String) async throws -> [String])?
    private static let queue = DispatchQueue(label: "Keylane.local-name", qos: .utility)
    private enum Failure: Error { case denied, resolution }

    init?(approvedName: String, authorized: @escaping @Sendable () -> Bool,
          resolve: (@Sendable (String) async throws -> [String])? = nil) {
        guard let canonical = Self.canonical(approvedName) else { return nil }
        self.approvedName = canonical
        self.authorized = authorized
        self.resolve = resolve
    }

    static func canonical(_ name: String) -> String? {
        guard (7...69).contains(name.utf8.count), name.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let lower = name.lowercased()
        guard lower.hasSuffix(".local") else { return nil }
        let label = lower.utf8.dropLast(6)
        guard label.first != 45, label.last != 45, label.allSatisfy({
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45
        }) else { return nil }
        return lower
    }

    var allowed: Bool { authorized() }

    func lookup(_ name: String) async throws -> [String] {
        try Task.checkCancellation()
        guard Self.canonical(name) == approvedName, allowed else { throw Failure.denied }
        try Task.checkCancellation()
        let addresses: [String]
        if let resolve {
            addresses = try await resolve(approvedName)
        } else {
            addresses = try await nativeLookup()
        }
        var valid = [String]()
        for address in addresses {
            var ip = in_addr()
            guard address.utf8.count <= 15, !address.utf8.contains(0),
                  inet_pton(AF_INET, address, &ip) == 1, !valid.contains(address) else { continue }
            valid.append(address)
            if valid.count == 8 { break }
        }
        try Task.checkCancellation()
        guard allowed else { throw Failure.denied }
        try Task.checkCancellation()
        return valid
    }

    private func nativeLookup() async throws -> [String] {
        // GCD does not inherit task cancellation. Discard queued work before entering Darwin.
        let cancelled = Mutex(false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.queue.async {
                    var hints = addrinfo()
                    hints.ai_family = AF_INET
                    var head: UnsafeMutablePointer<addrinfo>?
                    guard allowed else { return continuation.resume(throwing: Failure.denied) }
                    guard !cancelled.withLock({ $0 }) else {
                        return continuation.resume(throwing: CancellationError())
                    }
                    guard getaddrinfo(approvedName + ".", nil, &hints, &head) == 0, let head else {
                        return continuation.resume(throwing: Failure.resolution)
                    }
                    defer { freeaddrinfo(head) }
                    var node: UnsafeMutablePointer<addrinfo>? = head
                    var addresses = [String]()
                    while let entry = node?.pointee, addresses.count < 8 {
                        node = entry.ai_next
                        guard entry.ai_family == AF_INET, let sa = entry.ai_addr else { continue }
                        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                        guard getnameinfo(sa, entry.ai_addrlen, &buffer, socklen_t(buffer.count),
                                          nil, 0, NI_NUMERICHOST) == 0 else { continue }
                        let address = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                        if !addresses.contains(address) { addresses.append(address) }
                    }
                    continuation.resume(returning: addresses)
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }
}
