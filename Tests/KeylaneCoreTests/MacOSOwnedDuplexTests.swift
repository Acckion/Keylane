import Darwin
import Foundation
import XCTest
import os
@testable import KeylaneCore

final class MacOSOwnedDuplexTests: XCTestCase {
    private func ticket(_ lease: OSAllocatedUnfairLock<Bool>, capabilities: Set<String>) -> StoreGuestRunTicket {
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
        let provenance = StoreRuntimeBridge.Provenance(installation: installation, entry: "src/test.js", projectDigest: String(repeating: "a", count: 64), runtimeDigest: String(repeating: "b", count: 64))
        let receipt = StoreRuntimeBridge.Receipt(provenance: provenance, artifactDigest: String(repeating: "c", count: 64))
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: installation, receipt: receipt, commandID: "synthetic", capabilities: capabilities, launchContext: .init(), macOSLease: lease, liveLease: { lease.withLock { $0 } })
        XCTAssertTrue(ticket.consumeForStart()); return ticket
    }
    func testActualTicketAtomicWritesAndCapabilities() throws {
        var fd: [Int32] = [0, 0]; XCTAssertEqual(pipe(&fd), 0); defer { close(fd[0]); close(fd[1]) }
        XCTAssertEqual(fcntl(fd[0], F_SETFL, O_NONBLOCK), 0); XCTAssertEqual(fcntl(fd[1], F_SETFL, O_NONBLOCK), 0)
        let lease = OSAllocatedUnfairLock(initialState: true)
        let ticket = ticket(lease, capabilities: [MacOSNoViewCapabilities.timers])
        let process = MacOSOwnedHelperProcess(), bytes = Data("ok\n".utf8)
        XCTAssertEqual(ticket.writeDuplexFrame(fd: fd[1], bytes: bytes, capability: "synthetic.other", process: process, deadline: .now + .seconds(2)), .retired)
        var buffer = [UInt8](repeating: 0, count: 32); XCTAssertEqual(read(fd[0], &buffer, buffer.count), -1); XCTAssertEqual(errno, EAGAIN)
        let limit = Int(fpathconf(fd[1], _PC_PIPE_BUF)); XCTAssertGreaterThan(limit, 0)
        XCTAssertEqual(ticket.writeDuplexFrame(fd: fd[1], bytes: Data(repeating: 65, count: limit) + Data([10]), capability: MacOSNoViewCapabilities.timers, process: process, deadline: .now + .seconds(2)), .failed)
        XCTAssertEqual(read(fd[0], &buffer, buffer.count), -1); XCTAssertEqual(errno, EAGAIN)
        lease.withLock { $0 = false }
        XCTAssertEqual(ticket.writeDuplexFrame(fd: fd[1], bytes: bytes, capability: MacOSNoViewCapabilities.timers, process: process, deadline: .now + .seconds(2)), .retired)
        XCTAssertEqual(read(fd[0], &buffer, buffer.count), -1); XCTAssertEqual(errno, EAGAIN)
    }
    func testActualProcessDuplexSuccess() throws {
        guard let path = ProcessInfo.processInfo.environment["DUPLEX_SYNTHETIC_HELPER"] else { throw XCTSkip("build duplex-helper.c and set DUPLEX_SYNTHETIC_HELPER") }
        let lease = OSAllocatedUnfairLock(initialState: true), ticket = ticket(lease, capabilities: [MacOSNoViewCapabilities.timers])
        var frames = [String]()
        let callbacks = MacOSOwnedHelperProcess.Duplex(ticket: ticket, capability: MacOSNoViewCapabilities.timers, receive: { data in
            let line = String(decoding: data, as: UTF8.self); frames.append(line)
            switch line { case "request\n": return .wait; case "cancel\n": return .send(Data("reply\n".utf8)); case "finish\n": return .finish; default: throw MacOSOwnedHelperProcess.Failure.transport }
        }, poll: { .wait })
        _ = try MacOSOwnedHelperProcess().run(helper: URL(fileURLWithPath: path), input: Data("start\n".utf8), timeout: .seconds(3), outputLimit: 4096, duplex: callbacks)
        XCTAssertEqual(frames, ["request\n", "cancel\n", "finish\n"])
    }
    func testActualProcessRevocationBetweenCoalescedFrames() throws {
        guard let path = ProcessInfo.processInfo.environment["DUPLEX_SYNTHETIC_HELPER"] else { throw XCTSkip("build duplex-helper.c and set DUPLEX_SYNTHETIC_HELPER") }
        let lease = OSAllocatedUnfairLock(initialState: true), ticket = ticket(lease, capabilities: [MacOSNoViewCapabilities.timers])
        var frames = [String]()
        let callbacks = MacOSOwnedHelperProcess.Duplex(ticket: ticket, capability: MacOSNoViewCapabilities.timers, receive: { data in
            frames.append(String(decoding: data, as: UTF8.self)); lease.withLock { $0 = false }; return .send(Data("reply\n".utf8))
        }, poll: { .wait })
        XCTAssertThrowsError(try MacOSOwnedHelperProcess().run(helper: URL(fileURLWithPath: path), input: Data("start\n".utf8), timeout: .seconds(3), outputLimit: 4096, duplex: callbacks))
        XCTAssertEqual(frames, ["request\n"])
    }
    func testProcessCancellationStopsCoalescedDeliveryWithCurrentTicket() throws {
        guard let path = ProcessInfo.processInfo.environment["DUPLEX_SYNTHETIC_HELPER"] else {
            throw XCTSkip("build duplex-helper.c and set DUPLEX_SYNTHETIC_HELPER")
        }
        let lease = OSAllocatedUnfairLock(initialState: true)
        let ticket = ticket(lease, capabilities: [MacOSNoViewCapabilities.timers])
        let process = MacOSOwnedHelperProcess()
        var frames: [String] = []
        let callbacks = MacOSOwnedHelperProcess.Duplex(
            ticket: ticket, capability: MacOSNoViewCapabilities.timers,
            receive: { bytes in
                frames.append(String(decoding: bytes, as: UTF8.self))
                process.cancel()
                return .wait
            },
            poll: { .wait }
        )
        XCTAssertThrowsError(try process.run(helper: URL(fileURLWithPath: path),
            input: Data("start\n".utf8), timeout: .seconds(3), outputLimit: 4096, duplex: callbacks)) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertTrue(ticket.isCurrent())
        XCTAssertEqual(frames, ["request\n"])
    }

    func testStrictModeAndBootstrapLimit() throws {
        guard let path = ProcessInfo.processInfo.environment["DUPLEX_SYNTHETIC_HELPER"] else { throw XCTSkip("build duplex-helper.c and set DUPLEX_SYNTHETIC_HELPER") }
        let helper = URL(fileURLWithPath: path)
        XCTAssertThrowsError(try MacOSOwnedHelperProcess().run(helper: helper, input: Data("start\n".utf8), timeout: .seconds(3), outputLimit: 4096, nextFrame: { _ in .wait }, pollFrame: { .wait }))
        let lease = OSAllocatedUnfairLock(initialState: true), ticket = ticket(lease, capabilities: [MacOSNoViewCapabilities.timers])
        var callbacks = 0
        let duplex = MacOSOwnedHelperProcess.Duplex(ticket: ticket, capability: MacOSNoViewCapabilities.timers, receive: { _ in callbacks += 1; return .wait }, poll: { .wait })
        XCTAssertThrowsError(try MacOSOwnedHelperProcess().run(helper: helper, input: Data("too long\n".utf8), timeout: .seconds(3), outputLimit: 4096, frameInputLimit: 4, duplex: duplex))
        XCTAssertEqual(callbacks, 0)
    }
}
