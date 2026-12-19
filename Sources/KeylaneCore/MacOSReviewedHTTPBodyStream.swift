import Foundation

/// Pull-based HTTP framing. No socket read is scheduled while the extension
/// is waiting on the next page, so a slow consumer does not grow host memory.
actor MacOSReviewedHTTPBodyStream {
    static let chunkLimit = 16 * 1024
    static let responseLimit = 384 * 1024
    struct Chunk: Sendable {
        let bytes: Data
        let end: Bool
    }
    struct Source: Sendable {
        let read: @Sendable () async throws -> Chunk
        let close: @Sendable () -> Void
    }
    private enum Framing {
        case undiscovered, fixed(Int), untilEOF, chunkSize, chunkData(Int), chunkTerminator, chunkEnd, done
    }
    nonisolated let source: Source
    private let authorized: @Sendable () -> Bool
    private var pending = Data()
    private var eof = false
    private var framing = Framing.undiscovered
    private var decoded = 0
    private var chunkCount = 0
    private var busy = false
    private let crlf = Data([13, 10])

    init(source: Source, authorized: @escaping @Sendable () -> Bool) {
        self.source = source
        self.authorized = authorized
    }
    deinit { source.close() }
    nonisolated func close() { source.close() }
    nonisolated func isAuthorizedForDelivery() -> Bool { authorized() }

    private func fill() async throws -> Bool {
        try Task.checkCancellation()
        guard authorized() else { throw MacOSReviewedHTTP.Failure.denied }
        guard !eof else { return false }
        let chunk = try await source.read()
        try Task.checkCancellation()
        guard authorized() else { throw MacOSReviewedHTTP.Failure.denied }
        guard chunk.bytes.count <= Self.chunkLimit, !chunk.bytes.isEmpty || chunk.end else {
            throw MacOSReviewedHTTP.Failure.response
        }
        eof = chunk.end
        pending.append(chunk.bytes)
        return !chunk.bytes.isEmpty
    }

    private func consume(_ count: Int) -> Data {
        let data = Data(pending.prefix(count))
        pending.removeFirst(count)
        return data
    }

    func readHeader() async throws -> (Int, [String: String]) {
        guard !busy, case .undiscovered = framing else { throw MacOSReviewedHTTP.Failure.response }
        busy = true
        defer { busy = false }
        let marker = Data([13, 10, 13, 10])
        while pending.range(of: marker) == nil {
            guard pending.count <= MacOSReviewedHTTP.headerLimit, try await fill() else { throw MacOSReviewedHTTP.Failure.response }
        }
        guard let range = pending.range(of: marker), range.lowerBound - pending.startIndex <= MacOSReviewedHTTP.headerLimit,
              let header = String(data: pending[..<range.lowerBound], encoding: .ascii) else {
            throw MacOSReviewedHTTP.Failure.response
        }
        _ = consume(range.upperBound - pending.startIndex)
        let (status, fields) = try MacOSReviewedHTTP.parseHeader(header)
        if let transfer = fields["transfer-encoding"] {
            guard transfer.lowercased() == "chunked", fields["content-length"] == nil else { throw MacOSReviewedHTTP.Failure.response }
            framing = .chunkSize
        } else if let length = fields["content-length"] {
            guard !length.isEmpty, length.utf8.allSatisfy({ (48...57).contains($0) }),
                  let count = Int(length) else { throw MacOSReviewedHTTP.Failure.response }
            guard count <= Self.responseLimit else { throw MacOSReviewedHTTP.Failure.limit }
            framing = .fixed(count)
        } else { framing = .untilEOF }
        return (status, fields)
    }

    /// Return up to a single transport block. Framing bytes never reach the guest.
    func next() async throws -> Data? {
        guard !busy else { throw MacOSReviewedHTTP.Failure.response }
        busy = true
        defer { busy = false }
        var result = Data()
        while result.count < Self.chunkLimit {
            try Task.checkCancellation()
            guard authorized() else { throw MacOSReviewedHTTP.Failure.denied }
            var bytes = 0
            switch framing {
            case .undiscovered: throw MacOSReviewedHTTP.Failure.response
            case .done:
                guard pending.isEmpty else { throw MacOSReviewedHTTP.Failure.response }
                source.close()
                return result.isEmpty ? nil : result
            case .fixed(0):
                framing = .done
                continue
            case .fixed(let count):
                if pending.isEmpty {
                    if !result.isEmpty { return result }
                    guard try await fill() else { throw MacOSReviewedHTTP.Failure.response }
                }
                bytes = min(count, pending.count, Self.chunkLimit - result.count)
                framing = .fixed(count - bytes)
            case .untilEOF:
                if pending.isEmpty {
                    if !result.isEmpty { return result }
                    if try await !fill() { framing = .done; continue }
                }
                bytes = min(pending.count, Self.chunkLimit - result.count)
            case .chunkSize:
                guard let line = pending.range(of: crlf) else {
                    if !result.isEmpty { return result }
                    guard pending.count < 128, try await fill() else { throw MacOSReviewedHTTP.Failure.response }
                    continue
                }
                guard line.lowerBound - pending.startIndex < 128,
                      let value = String(data: pending[..<line.lowerBound], encoding: .ascii),
                      let digits = value.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first,
                      (1...8).contains(digits.count), digits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                      let count = Int(digits, radix: 16) else { throw MacOSReviewedHTTP.Failure.response }
                chunkCount += 1
                guard chunkCount <= 1024, count <= Self.responseLimit - decoded else { throw MacOSReviewedHTTP.Failure.limit }
                _ = consume(line.upperBound - pending.startIndex)
                framing = count == 0 ? .chunkEnd : .chunkData(count)
                continue
            case .chunkData(let count):
                if pending.isEmpty {
                    if !result.isEmpty { return result }
                    guard try await fill() else { throw MacOSReviewedHTTP.Failure.response }
                }
                bytes = min(count, pending.count, Self.chunkLimit - result.count)
                framing = count == bytes ? .chunkTerminator : .chunkData(count - bytes)
            case .chunkTerminator, .chunkEnd:
                if pending.count < 2 {
                    if !result.isEmpty { return result }
                    guard try await fill() else { throw MacOSReviewedHTTP.Failure.response }
                    continue
                }
                guard consume(2) == crlf else { throw MacOSReviewedHTTP.Failure.response }
                if case .chunkEnd = framing { framing = .done } else { framing = .chunkSize }
                continue
            }
            guard bytes <= Self.responseLimit - decoded else { throw MacOSReviewedHTTP.Failure.limit }
            decoded += bytes
            result.append(consume(bytes))
        }
        return result
    }
}
