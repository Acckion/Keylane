import Foundation
import Network
import XCTest
@testable import KeylaneCore

final class MacOSReviewedHTTPTests: XCTestCase {
    private actor Trace {
        var events: [String] = []
        func append(_ value: String) { events.append(value) }
    }

    func testReviewedDestinationAndPublicAddressPolicy() throws {
        let hosts: Set<String> = ["example.com"]
        for denied in ["file:///assets/db.sqlite", "https://example.com:8080/", "https://wrong.example/",
                       "https://name@example.com/", "https://example.com./", "https://example.com/#hash",
                       "https://example.com/a\r\nb", "https://example.com/%\u{5c}host"] {
            XCTAssertThrowsError(try MacOSReviewedHTTP.Destination(denied, allowing: hosts), denied)
        }
        let dest = try MacOSReviewedHTTP.Destination("https://EXAMPLE.COM/a?b=2", allowing: hosts)
        XCTAssertEqual(dest.target, "/a?b=2")
        XCTAssertEqual(dest.host, "example.com")
        XCTAssertEqual(dest.port, 443)
        for ip in ["0.1.0.1", "10.1.0.1", "100.64.0.1", "127.0.0.1", "169.254.1.1", "172.16.0.1",
                   "192.0.2.1", "192.168.0.1", "198.18.0.1", "198.51.100.1", "203.0.113.1", "224.0.0.1"] {
            XCTAssertFalse(MacOSReviewedHTTP.isPublic(try XCTUnwrap(IPv4Address(ip))), ip)
        }
        XCTAssertTrue(MacOSReviewedHTTP.isPublic(try XCTUnwrap(IPv4Address("93.184.216.34"))))
    }

    func testSameOriginRedirectResolvesAgainAndDialsTheCheckedAddress() async throws {
        let trace = Trace()
        let first = try XCTUnwrap(IPv4Address("93.184.216.34"))
        let second = try XCTUnwrap(IPv4Address("93.184.216.35"))
        let client = MacOSReviewedHTTP(hosts: ["example.com"], resolve: { host in
            await trace.append("dns:" + host)
            return await trace.events.count == 1 ? [first] : [second]
        }, exchange: { destination, address, bytes in
            await trace.append("dial:" + address.debugDescription)
            XCTAssertTrue(String(decoding: bytes, as: UTF8.self).contains("Host: example.com\r\n"))
            let response = destination.target == "/one"
                ? "HTTP/1.1 302 Found\r\nLocation: /two\r\nContent-Length: 0\r\n\r\n"
                : "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"
            return Data(response.utf8)
        })
        let result = try await client.fetch(.init(url: "https://example.com/one", method: "GET", headers: [:]))
        XCTAssertEqual(result.body, Data("ok".utf8))
        let events = await trace.events
        XCTAssertEqual(events, ["dns:example.com", "dial:" + first.debugDescription, "dns:example.com", "dial:" + second.debugDescription])
    }

    func testNonPublicAnswersRedirectAndCredentialHeadersDoNotSend() async throws {
        let trace = Trace()
        let publicIP = try XCTUnwrap(IPv4Address("93.184.216.34"))
        let localIP = try XCTUnwrap(IPv4Address("127.0.0.1"))
        let client = MacOSReviewedHTTP(hosts: ["example.com"], resolve: { _ in [publicIP, localIP] },
                                       exchange: { _, _, _ in await trace.append("sent"); return Data() })
        for headers in [[:], ["authorization": "deny"]] {
            do {
                _ = try await client.fetch(.init(url: "http://example.com/", method: "GET", headers: headers))
                XCTFail("Request should have been denied")
            } catch { XCTAssertEqual(error as? MacOSReviewedHTTP.Failure, .denied) }
        }
        let calls = await trace.events
        XCTAssertTrue(calls.isEmpty)

        let redirect = MacOSReviewedHTTP(hosts: ["example.com", "example.net"], resolve: { _ in [publicIP] },
            exchange: { _, _, _ in
                await trace.append("sent")
                return Data("HTTP/1.1 302 Found\r\nLocation: https://example.net/\r\nContent-Length: 0\r\n\r\n".utf8)
            })
        do { _ = try await redirect.fetch(.init(url: "https://example.com/", method: "GET", headers: [:])); XCTFail() }
        catch { XCTAssertEqual(error as? MacOSReviewedHTTP.Failure, .denied) }
        let redirectCalls = await trace.events
        XCTAssertEqual(redirectCalls, ["sent"])
    }

    func testBoundedResponseFramingAndBinary() throws {
        var wire = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Type: image/x-icon\r\n\r\n3\r\n".utf8)
        wire.append(contentsOf: [0, 128, 255])
        wire.append(Data("\r\n0\r\n\r\n".utf8))
        let reply = try MacOSReviewedHTTP.decode(wire, url: "https://example.com/favicon.ico")
        XCTAssertEqual(reply.body, Data([0, 128, 255]))
        XCTAssertEqual(reply.headers["content-type"], "image/x-icon")
        for invalid in [
            "HTTP/1.1 200 OK\r\nContent-Length: 1\r\nContent-Length: 1\r\n\r\nx",
            "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nx",
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n10001\r\n",
            "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\n\r\nx",
        ] {
            XCTAssertThrowsError(try MacOSReviewedHTTP.decode(Data(invalid.utf8), url: "https://example.com/"))
        }
    }

    func testRedirectRejectsChangedDNSBeforeSecondDial() async throws {
        let trace = Trace()
        let publicIP = try XCTUnwrap(IPv4Address("93.184.216.34"))
        let localIP = try XCTUnwrap(IPv4Address("192.168.1.1"))
        let client = MacOSReviewedHTTP(hosts: ["example.com"], resolve: { host in
            await trace.append("dns:" + host)
            return await trace.events.count == 1 ? [publicIP] : [localIP]
        }, exchange: { destination, _, _ in
            await trace.append(destination.target)
            return Data("HTTP/1.1 302 Found\r\nLocation: /other\r\nContent-Length: 0\r\n\r\n".utf8)
        })
        do { _ = try await client.fetch(.init(url: "https://example.com/start", method: "GET", headers: [:])); XCTFail() }
        catch { XCTAssertEqual(error as? MacOSReviewedHTTP.Failure, .denied) }
        let events = await trace.events
        XCTAssertEqual(events, ["dns:example.com", "/start", "dns:example.com"])
    }

    func testBrokerRejectsMalformedFrameBeforeAnyRequestIsAdmitted() throws {
        let client = MacOSReviewedHTTP(hosts: ["example.com"], resolve: { _ in
            XCTFail("No request may be started from a malformed frame")
            throw MacOSReviewedHTTP.Failure.denied
        })
        let broker = MacOSReviewedDataBroker(transport: client, authorized: { true })
        defer { broker.stop() }
        let payload = #"""
        [{"kind":"fetch","id":1,"url":"https://example.com/","method":"GET","headers":{}},
         {"kind":"cancel","id":2}]
        """#
        let commands = try JSONDecoder().decode([MacOSReviewedDataBroker.Command].self, from: Data(payload.utf8))
        XCTAssertThrowsError(try broker.accept(commands))
        XCTAssertNil(broker.take())
    }

    func testOptionalRealPublicHTTPS() async throws {
        guard ProcessInfo.processInfo.environment["KEYLANE_TEST_PUBLIC_HTTP"] == "1" else {
            throw XCTSkip("Opt-in public endpoint smoke test")
        }
        let client = MacOSReviewedHTTP(hosts: ["example.com"])
        let result = try await client.fetch(.init(url: "https://example.com/", method: "GET", headers: [:]))
        XCTAssertEqual(result.status, 200)
        XCTAssertTrue(String(decoding: result.body, as: UTF8.self).contains("Example Domain"))
    }
}
