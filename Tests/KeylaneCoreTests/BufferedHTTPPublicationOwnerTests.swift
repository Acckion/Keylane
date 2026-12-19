import Darwin
import Foundation
import XCTest
import os
@testable import KeylaneCore

final class BufferedHTTPPublicationOwnerTests: XCTestCase {
    private func ticket(_ lease: OSAllocatedUnfairLock<Bool>, caps: Set<String>) -> StoreGuestRunTicket {
        let i = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
        let p = StoreRuntimeBridge.Provenance(installation: i, entry: "test.js", projectDigest: String(repeating: "a", count: 64), runtimeDigest: String(repeating: "b", count: 64))
        let r = StoreRuntimeBridge.Receipt(provenance: p, artifactDigest: String(repeating: "c", count: 64))
        let t = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: i, receipt: r, commandID: "synthetic", capabilities: caps, launchContext: .init(), macOSLease: lease, liveLease: { lease.withLock { $0 } })
        XCTAssertTrue(t.consumeForStart()); return t
    }
    func testCancelRetireAndNextRequestOnActualTicket() throws {
        var f: [Int32] = [0,0]; XCTAssertEqual(pipe(&f), 0); defer { close(f[0]); close(f[1]) }
        XCTAssertEqual(fcntl(f[0], F_SETFL, O_NONBLOCK), 0); XCTAssertEqual(fcntl(f[1], F_SETFL, O_NONBLOCK), 0)
        let lease = OSAllocatedUnfairLock(initialState: true)
        let t = ticket(lease, caps: [MacOSReviewedHTTP.capability]), process = MacOSOwnedHelperProcess()
        XCTAssertNil(t.beginBufferedHTTP(request: 99, http: .init(url: "https://example.invalid", method: "GET", headers: ["Authorization": "synthetic"])))
        XCTAssertNil(t.beginBufferedHTTP(request: 99, http: .init(url: "https://example.invalid", method: "POST", headers: [:])))
        let first = try XCTUnwrap(t.beginBufferedHTTP(request: 1, http: .init(url: "https://example.invalid", method: "GET", headers: [:])))
        t.cancelBufferedHTTP(first)
        XCTAssertEqual(t.writeBufferedHTTPFinal(first, fd: f[1], bytes: Data("E\n".utf8), process: process, deadline: .now + .seconds(2)), .retired)
        var buffer = [UInt8](repeating: 0, count: 8); XCTAssertEqual(read(f[0], &buffer, buffer.count), -1); XCTAssertEqual(errno, EAGAIN)
        let next = try XCTUnwrap(t.beginBufferedHTTP(request: 1, http: .init(url: "https://example.invalid", method: "GET", headers: [:])))
        t.cancelBufferedHTTP(first) // stale cancellation cannot retire the new generation
        XCTAssertEqual(t.writeBufferedHTTPFinal(next, fd: f[1], bytes: Data("E\n".utf8), process: process, deadline: .now + .seconds(2)), .sent)
        XCTAssertEqual(read(f[0], &buffer, buffer.count), 2)
        XCTAssertEqual(t.writeBufferedHTTPFinal(next, fd: f[1], bytes: Data("E\n".utf8), process: process, deadline: .now + .seconds(2)), .retired)
        let last = try XCTUnwrap(t.beginBufferedHTTP(request: 2, http: .init(url: "https://example.invalid", method: "GET", headers: [:])))
        lease.withLock { $0 = false }
        XCTAssertEqual(t.writeBufferedHTTPFinal(last, fd: f[1], bytes: Data("E\n".utf8), process: process, deadline: .now + .seconds(2)), .retired)
        XCTAssertEqual(read(f[0], &buffer, buffer.count), -1); XCTAssertEqual(errno, EAGAIN)
    }
    func testBoundedRequestsAndWrongTicket() throws {
        let l = OSAllocatedUnfairLock(initialState: true), otherLease = OSAllocatedUnfairLock(initialState: true)
        let t = ticket(l, caps: [MacOSReviewedHTTP.capability]), other = ticket(otherLease, caps: [MacOSReviewedHTTP.capability])
        let first = try XCTUnwrap(t.beginBufferedHTTP(request: 1, http: .init(url: "https://example.invalid", method: "GET", headers: [:])))
        for id in 2...8 { XCTAssertNotNil(t.beginBufferedHTTP(request: id, http: .init(url: "https://example.invalid", method: "GET", headers: [:]))) }
        XCTAssertNil(t.beginBufferedHTTP(request: 9, http: .init(url: "https://example.invalid", method: "GET", headers: [:])))
        XCTAssertTrue(t.matchesBufferedHTTP(first, request: 1))
        XCTAssertFalse(t.matchesBufferedHTTP(first, request: 2))
        XCTAssertFalse(other.matchesBufferedHTTP(first, request: 1))
        other.cancelBufferedHTTP(first)
        t.cancelBufferedHTTP(first)
        XCTAssertNotNil(t.beginBufferedHTTP(request: 9, http: .init(url: "https://example.invalid", method: "GET", headers: [:])))
    }
    func testFullPipeRetryThenCancelOrRunRetirement() throws {
        for revoke in [false, true] {
            var fd: [Int32] = [0, 0]; XCTAssertEqual(pipe(&fd), 0)
            defer { close(fd[0]); close(fd[1]) }
            XCTAssertEqual(fcntl(fd[0], F_SETFL, O_NONBLOCK), 0)
            XCTAssertEqual(fcntl(fd[1], F_SETFL, O_NONBLOCK), 0)
            let lease = OSAllocatedUnfairLock(initialState: true)
            let t = ticket(lease, caps: [MacOSReviewedHTTP.capability]), process = MacOSOwnedHelperProcess()
            let proof = try XCTUnwrap(t.beginBufferedHTTP(request: 1, http: .init(url: "https://example.invalid", method: "GET", headers: [:])))
            let filler = [UInt8](repeating: 88, count: 512)
            var filled = 0
            while true {
                let n = filler.withUnsafeBytes { Darwin.write(fd[1], $0.baseAddress!, $0.count) }
                if n < 0 { XCTAssertEqual(errno, EAGAIN); break }
                XCTAssertGreaterThan(n, 0); filled += n
                XCTAssertLessThan(filled, 10_000_000)
            }
            XCTAssertEqual(t.writeBufferedHTTPFinal(proof, fd: fd[1], bytes: Data("E\n".utf8), process: process, deadline: .now + .seconds(2)), .retry)
            if revoke { lease.withLock { $0 = false } } else { t.cancelBufferedHTTP(proof) }
            var buffer = [UInt8](repeating: 0, count: 1024), drained = 0
            while true {
                let n = read(fd[0], &buffer, buffer.count)
                if n < 0 { XCTAssertEqual(errno, EAGAIN); break }
                XCTAssertGreaterThan(n, 0); XCTAssertTrue(buffer.prefix(n).allSatisfy { $0 == 88 }); drained += n
            }
            XCTAssertEqual(drained, filled)
            XCTAssertEqual(t.writeBufferedHTTPFinal(proof, fd: fd[1], bytes: Data("E\n".utf8), process: process, deadline: .now + .seconds(2)), .retired)
            XCTAssertEqual(read(fd[0], &buffer, buffer.count), -1); XCTAssertEqual(errno, EAGAIN)
        }
    }

}
