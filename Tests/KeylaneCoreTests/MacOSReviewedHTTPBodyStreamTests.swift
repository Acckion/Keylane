import Foundation
import Network
import os
import XCTest
@testable import KeylaneCore

final class MacOSReviewedHTTPBodyStreamTests: XCTestCase {
    private actor Parts {
        var chunks: [Data]
        private(set) var reads = 0
        init(_ body: [Data]) { chunks = body }

        func next() -> MacOSReviewedHTTPBodyStream.Chunk {
            reads += 1
            guard !chunks.isEmpty else { return .init(bytes: Data(), end: true) }
            return .init(bytes: chunks.removeFirst(), end: chunks.isEmpty)
        }
    }

    func testLargeResponseYieldsFirstBlockBeforeReadingRest() async throws {
        let body = Data(repeating: 32, count: 110 * 1024)
        let header = Data("HTTP/1.1 200 OK\r\nContent-Length: \(body.count)\r\n\r\n".utf8)
        let blocks = stride(from: 0, to: body.count, by: 8192).map { Data(body[$0..<min($0+8192, body.count)]) }
        let source = Parts([header + blocks[0]] + blocks.dropFirst())
        let network = MacOSReviewedHTTP(hosts: ["fixture.example"], resolve: { _ in [IPv4Address("93.184.216.34")!] },
            openStream: { _, _, _ in .init(read: { await source.next() }, close: {}) })
        let stream = try await network.openJSON(.init(url: "https://fixture.example/array", method: "GET", headers: [:]),
                                                allowAuthentication: false, authorized: { true })
        var received = try await stream.next() ?? Data()
        let reads = await source.reads
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(received.count, 8192)
        while let block = try await stream.next() { received.append(block) }
        XCTAssertEqual(received, body)
    }

    func testChunkedFramesCanSplitAndTruncationFails() async throws {
        let source = Parts(["HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r", "\nabc\r", "\n2\r\n", "de\r\n0\r\n", "\r\n"].map { Data($0.utf8) })
        let stream = MacOSReviewedHTTPBodyStream(source: .init(read: { await source.next() }, close: {}), authorized: { true })
        let (status, _) = try await stream.readHeader()
        XCTAssertEqual(status, 200)
        var out = Data()
        while let part = try await stream.next() { out.append(part) }
        XCTAssertEqual(out, Data("abcde".utf8))

        let truncated = Parts([Data("HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nshort".utf8)])
        let bad = MacOSReviewedHTTPBodyStream(source: .init(read: { await truncated.next() }, close: {}), authorized: { true })
        _ = try await bad.readHeader()
        _ = try await bad.next()
        do { _ = try await bad.next(); XCTFail("Accepted truncated HTTP response") }
        catch { XCTAssertEqual(error as? MacOSReviewedHTTP.Failure, .response) }
    }

    func testRevocationStopsBeforeAnotherSourceRead() async throws {
        let gate = OSAllocatedUnfairLock(initialState: true)
        let source = Parts([Data("HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nab".utf8), Data("cd".utf8)])
        let stream = MacOSReviewedHTTPBodyStream(source: .init(read: { await source.next() }, close: {}),
                                                authorized: { gate.withLock { $0 } })
        _ = try await stream.readHeader()
        let first = try await stream.next()
        XCTAssertEqual(first, Data("ab".utf8))
        gate.withLock { $0 = false }
        do { _ = try await stream.next(); XCTFail("Read after authorization was revoked") }
        catch { XCTAssertEqual(error as? MacOSReviewedHTTP.Failure, .denied) }
        let reads = await source.reads
        XCTAssertEqual(reads, 1)
    }

    func testBufferedStreamRepliesRecheckAuthorizationAtDelivery() async throws {
        let gate = OSAllocatedUnfairLock(initialState: true)
        let source = Parts([Data("HTTP/1.1 200 OK\r\nContent-Length: 7\r\n\r\nfixture".utf8)])
        let address = try XCTUnwrap(IPv4Address("93.184.216.34"))
        let network = MacOSReviewedHTTP(hosts: ["fixture.example"], resolve: { _ in [address] },
            openStream: { _, _, _ in .init(read: { await source.next() }, close: {}) })
        let broker = MacOSReviewedDataBroker(transport: network, authorized: { gate.withLock { $0 } })
        defer { broker.stop() }

        func take() async throws -> MacOSReviewedDataBroker.Reply {
            for _ in 0..<50 {
                if let result = broker.take() { return result }
                try await Task.sleep(for: .milliseconds(10))
            }
            return try XCTUnwrap(nil as MacOSReviewedDataBroker.Reply?)
        }
        func accept(_ json: String) throws {
            let commands = try JSONDecoder().decode([MacOSReviewedDataBroker.Command].self, from: Data(json.utf8))
            try broker.validate(commands)
            try broker.accept(commands)
        }

        try accept(#"[{"kind":"streamOpen","id":1,"url":"https://fixture.example/array","method":"GET","headers":{}}]"#)
        let opened = try await take()
        XCTAssertEqual(opened.checkedForDelivery().url, "stream:1")
        try accept(#"[{"kind":"streamRead","id":2,"stream":1}]"#)
        let chunk = try await take()
        XCTAssertEqual(chunk.checkedForDelivery().body, Data("fixture".utf8))

        gate.withLock { $0 = false }
        XCTAssertNil(opened.checkedForDelivery().url)
        XCTAssertNil(chunk.checkedForDelivery().body)
        XCTAssertEqual(chunk.checkedForDelivery().error, "unavailable")
    }

    func testDeclaredOversizeRejectedBeforeReadingBody() async throws {
        let limit = MacOSReviewedHTTPBodyStream.responseLimit
        let source = Parts([Data("HTTP/1.1 200 OK\r\nContent-Length: \(limit + 1)\r\n\r\n".utf8), Data([1])])
        let stream = MacOSReviewedHTTPBodyStream(source: .init(read: { await source.next() }, close: {}), authorized: { true })
        do { _ = try await stream.readHeader(); XCTFail("Accepted oversize declaration") }
        catch { XCTAssertEqual(error as? MacOSReviewedHTTP.Failure, .limit) }
        let reads = await source.reads
        XCTAssertEqual(reads, 1)
    }
}
