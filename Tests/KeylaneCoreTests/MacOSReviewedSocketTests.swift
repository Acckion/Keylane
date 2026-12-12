import CryptoKit
import Foundation
import Network
import XCTest
import os
@testable import KeylaneCore

final class MacOSReviewedSocketTests: XCTestCase {
    typealias Broker = MacOSReviewedDataBroker
    typealias Packet = MacOSReviewedSockets.Packet
    typealias Socket = MacOSReviewedSocketTransport

    private final class Echo: ReviewedSocketWire, @unchecked Sendable {
        let authorized: @Sendable () -> Bool = { true }
        let messages = OSAllocatedUnfairLock(initialState: [Data]())
        let closed = OSAllocatedUnfairLock(initialState: false)
        let closeFrame = OSAllocatedUnfairLock<Data?>(initialState: nil)
        func didUpgrade() {}
        func guarded<T: Sendable>(_ work: () async throws -> T) async throws -> T { try await work() }
        func write(_ data: Data) async throws {
            if data.starts(with: "GET ".utf8) {
                let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
                XCTAssertEqual(lines.first, "GET /feed HTTP/1.1")
                XCTAssertTrue(lines.contains("Host: socket.example.test"))
                XCTAssertTrue(lines.contains("Sec-WebSocket-Protocol: chat"))
                let prefix = "Sec-WebSocket-Key: "
                let key = try XCTUnwrap(lines.first { $0.hasPrefix(prefix) }).dropFirst(prefix.count)
                let challenge = Data((String(key) + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)
                let accept = Data(Insecure.SHA1.hash(data: challenge)).base64EncodedString()
                let reply = "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Protocol: chat\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
                messages.withLock { $0.append(Data(reply.utf8.prefix(25))); $0.append(Data(reply.utf8.dropFirst(25))) }
            } else {
                let payload = try unmask(data)
                messages.withLock { $0.append(Data([data[0], UInt8(payload.count)]) + payload) }
            }
        }
        func unmask(_ data: Data) throws -> Data {
            guard data.count >= 6, data[1] >= 128, Int(data[1] & 127) == data.count - 6
            else { throw MacOSReviewedHTTP.Failure.response }
            return Data(data.dropFirst(6).enumerated().map { $0.element ^ data[2 + $0.offset % 4] })
        }
        func read() async throws -> Data {
            while !closed.withLock({ $0 }) {
                if let value = messages.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { return value }
                try await Task.sleep(for: .milliseconds(1))
            }
            throw MacOSReviewedHTTP.Failure.unavailable
        }
        func stop(finalFrame: Data?) {
            if let finalFrame { closeFrame.withLock { $0 = finalFrame } }
            closed.withLock { $0 = true }
        }
    }

    private func broker(_ channel: Echo, grant: OSAllocatedUnfairLock<Bool>) -> Broker {
        let transport = MacOSReviewedHTTP(hosts: ["socket.example.test"], resolve: { _ in [IPv4Address("1.1.1.1")!] })
        return Broker(transport: transport, socketOpen: { destination, ip, protocols, _ in
            XCTAssertEqual(destination.host, "socket.example.test")
            XCTAssertEqual(destination.target, "/feed")
            XCTAssertEqual(ip, IPv4Address("1.1.1.1"))
            XCTAssertEqual(protocols, ["chat"])
            return try await Socket.upgrade(destination, protocols: protocols, wire: channel)
        }, writeAuthorized: { grant.withLock { $0 } }, authorized: { true })
    }

    func testGuestEchoThroughViewSession() throws {
        try exerciseEcho(bundleKey: "KEYLANE_SOCKET_BUNDLE", timers: false)
    }

    func testNodeWSEchoThroughViewSession() throws {
        try exerciseEcho(bundleKey: "KEYLANE_NODE_SOCKET_BUNDLE", timers: true)
    }

    private func exerciseEcho(bundleKey: String, timers: Bool) throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env[bundleKey], let helper = env["KEYLANE_SOCKET_HELPER"] else {
            throw XCTSkip("Build the synthetic WebSocket fixture with the reviewed renderer")
        }
        let echo = Echo()
        let broker = broker(echo, grant: .init(initialState: true))
        defer { broker.stop() }
        let mailbox = MacOSReviewedViewSession.Mailbox()
        var launch = StoreGuestLaunchContext()
        launch.mode = .view
        var capabilities: Set<String> = ["view.render", "data.http.read", "data.http.write"]
        var ticket: StoreGuestRunTicket?
        if timers {
            capabilities.insert(MacOSNoViewCapabilities.timers)
            let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
            let provenance = StoreRuntimeBridge.Provenance(installation: installation, entry: "src/test.js",
                projectDigest: String(repeating: "a", count: 64), runtimeDigest: String(repeating: "b", count: 64))
            let receipt = StoreRuntimeBridge.Receipt(provenance: provenance, artifactDigest: String(repeating: "c", count: 64))
            ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: installation, receipt: receipt,
                commandID: "synthetic", capabilities: capabilities, launchContext: launch,
                macOSLease: .init(initialState: true), liveLease: { true })
            XCTAssertTrue(ticket?.consumeForStart() == true)
        }
        try MacOSReviewedViewSession.run(helper: URL(fileURLWithPath: helper),
            source: String(contentsOfFile: bundle, encoding: .utf8), process: MacOSOwnedHelperProcess(),
            timeout: .seconds(6), capabilities: capabilities,
            launch: launch, timerTicket: ticket, broker: broker, mailbox: mailbox, isCurrent: { true }, publish: { frame, revision in
                try broker.accept(frame.dataRequests ?? [])
                if frame.markdown != "WAIT" {
                    XCTAssertEqual(frame.markdown, "PASS")
                    XCTAssertTrue(mailbox.submit(.finish, revision: revision))
                }
            })
        XCTAssertTrue(echo.closed.withLock { $0 })
        let close = try XCTUnwrap(echo.closeFrame.withLock { $0 })
        XCTAssertEqual(close.first, 0x88)
        XCTAssertEqual(try echo.unmask(close), Data([3, 232]) + Data("done".utf8))
    }

    func testAdmissionAndLateRevocation() async throws {
        let grant = OSAllocatedUnfairLock(initialState: true)
        let echo = Echo()
        let broker = broker(echo, grant: grant)
        defer { broker.stop() }
        let open = Packet(op: .open, url: "wss://socket.example.test/feed", protocols: ["chat"])
        let command = Broker.Command(kind: .socket, id: 1, url: nil, method: nil, headers: nil, body: nil,
                                     redirect: nil, stream: nil, statement: nil, socket: open)
        try broker.accept([command])
        for _ in 0..<200 {
            if let reply = broker.take() {
                XCTAssertEqual(reply.status, 200)
                grant.withLock { $0 = false }
                XCTAssertNil(reply.checkedForDelivery().body)
                XCTAssertEqual(reply.checkedForDelivery().error, "unavailable")
                return
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("No reply")
    }

    func testInvalidOriginsAndPackets() async throws {
        let http = MacOSReviewedHTTP(hosts: ["socket.example.test"], resolve: { _ in
            [IPv4Address("1.1.1.1")!, IPv4Address("127.0.0.1")!]
        })
        for url in ["ws://socket.example.test", "wss://other.example.test", "wss://socket.example.test:8888",
                    "wss://socket.example.test/feed", "wss://a@socket.example.test/"] {
            do { _ = try await http.socketEndpoint(url, allowed: { true }); XCTFail(url) }
            catch MacOSReviewedHTTP.Failure.denied {}
        }
        let id = UUID().uuidString
        XCTAssertFalse(Packet(op: .send, socketID: id, text: "x", base64: Data()).valid)
        XCTAssertFalse(Packet(op: .send, socketID: id, text: String(repeating: "x", count: 4097)).valid)
        XCTAssertFalse(Packet(op: .close, socketID: id, code: 1006, reason: "").valid)
        XCTAssertFalse(Packet(op: .receive, socketID: id, text: "bad").valid)
    }

    func testChallengeAndFrameDecoder() throws {
        let nonce = "dGhlIHNhbXBsZSBub25jZQ=="
        let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
        XCTAssertEqual(try Socket.validate(Data(head.utf8), [], nonce), "")
        XCTAssertThrowsError(try Socket.validate(Data((head + "x").utf8), [], nonce))
        var decoder = Socket.Decoder()
        decoder.pending = Data([1,1,0xc3,137,1,42,128])
        guard case .ping(let ping) = try decoder.pop() else { return XCTFail() }
        XCTAssertEqual(ping, Data([42]))
        XCTAssertNil(try decoder.pop())
        decoder.pending += Data([1,0xa9])
        guard case .message(let message) = try decoder.pop() else { return XCTFail() }
        XCTAssertEqual(message.bytes, Data("é".utf8))
        for invalid: [UInt8] in [[129,128],[193,0],[129,1,255],[128,0],[130,126,16,1],[136,1,0],[9,0]] {
            var bad = Socket.Decoder()
            bad.pending = Data(invalid)
            XCTAssertThrowsError(try bad.pop())
        }
    }

    func testCloseWhileOpeningReleasesLateChannelAndReadOnlyCannotOpen() async throws {
        let echo = Echo()
        let grant = OSAllocatedUnfairLock(initialState: false)
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let endpoint = MacOSReviewedHTTP(hosts: ["socket.example.test"], resolve: { _ in [IPv4Address("1.1.1.1")!] })
        let sockets = MacOSReviewedSockets(transport: endpoint, allowed: { grant.withLock { $0 } },
            open: { destination, _, protocols, _ in
                attempts.withLock { $0 += 1 }
                while grant.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
                return try await Socket.upgrade(destination, protocols: protocols, wire: echo)
            })
        let open = Packet(op: .open, url: "wss://socket.example.test/feed", protocols: ["chat"])
        do { _ = try await sockets.perform(open); XCTFail() }
        catch MacOSReviewedHTTP.Failure.denied {}
        XCTAssertEqual(attempts.withLock { $0 }, 0)
        grant.withLock { $0 = true }
        let pending = Task { try await sockets.perform(open) }
        for _ in 0..<200 {
            if attempts.withLock({ $0 > 0 }) { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        await sockets.stop()
        grant.withLock { $0 = false }
        do { _ = try await pending.value; XCTFail() }
        catch MacOSReviewedHTTP.Failure.denied {}
        XCTAssertTrue(echo.closed.withLock { $0 })
    }
}
