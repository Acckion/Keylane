import Foundation
import Network
import XCTest
import os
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

    func testPostSendsExactBinaryBodyAndRedirectRewritesMethod() async throws {
        let bytes = Data([0, 13, 10, 255])
        let ip = try XCTUnwrap(IPv4Address("93.184.216.34"))
        let client = MacOSReviewedHTTP(hosts: ["example.com"], resolve: { _ in [ip] }, exchange: { destination, _, request in
            if destination.target == "/initial" {
                XCTAssertTrue(request.starts(with: Data("POST /initial HTTP/1.1".utf8)))
                XCTAssertNotNil(request.range(of: Data("Content-Length: 4\r\n\r\n".utf8)))
                XCTAssertEqual(request.suffix(4), bytes)
                return Data("HTTP/1.1 303 See Other\r\nLocation: /land\r\nContent-Length: 0\r\n\r\n".utf8)
            }
            XCTAssertTrue(request.starts(with: Data("GET /land HTTP/1.1".utf8)))
            XCTAssertNil(request.range(of: Data("content-type:".utf8)))
            XCTAssertNil(request.range(of: Data("Content-Length:".utf8)))
            return Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8)
        })
        let value = try await client.fetch(.init(url: "https://example.com/initial", method: "POST",
                                                 headers: ["content-type": "application/octet-stream"], body: bytes))
        XCTAssertEqual(value.status, 200)
        XCTAssertEqual(value.body, Data("ok".utf8))
    }

    func test307RetainsWriteBodyOnlyAtApprovedOrigin() async throws {
        let ip = try XCTUnwrap(IPv4Address("93.184.216.34"))
        let trace = Trace()
        let client = MacOSReviewedHTTP(hosts: ["example.com", "example.net"], resolve: { _ in [ip] },
            exchange: { destination, _, bytes in
                await trace.append(destination.host + destination.target)
                XCTAssertTrue(String(decoding: bytes, as: UTF8.self).hasSuffix("\r\n\r\npayload"))
                XCTAssertTrue(bytes.starts(with: Data("PUT ".utf8)))
                switch destination.target {
                case "/same": return Data("HTTP/1.1 307 Temporary Redirect\r\nLocation: /target\r\nContent-Length: 0\r\n\r\n".utf8)
                case "/outside": return Data("HTTP/1.1 307 Temporary Redirect\r\nLocation: https://example.net/target\r\nContent-Length: 0\r\n\r\n".utf8)
                default: return Data("HTTP/1.1 204 No Content\r\n\r\n".utf8)
                }
            })
        let input = MacOSReviewedHTTP.Request(url: "https://example.com/same", method: "PUT", headers: [:], body: Data("payload".utf8))
        let result = try await client.fetch(input)
        XCTAssertEqual(result.status, 204)
        for (path, redirect) in [("same", "error"), ("outside", "follow")] {
            do {
                _ = try await client.fetch(.init(url: "https://example.com/" + path, method: "PUT",
                    headers: [:], body: input.body, redirect: redirect))
                XCTFail("Must not follow this redirect")
            } catch { XCTAssertEqual(error as? MacOSReviewedHTTP.Failure, .denied) }
        }
        let events = await trace.events
        XCTAssertEqual(events, ["example.com/same", "example.com/target", "example.com/same", "example.com/outside"])
    }

    func testWriteDenialAndInvalidBodyNeverDial() async throws {
        let ip = try XCTUnwrap(IPv4Address("93.184.216.34"))
        let client = MacOSReviewedHTTP(hosts: ["example.com"], resolve: { _ in [ip] }, exchange: { _, _, _ in
            XCTFail("Denied requests must not reach the network")
            return Data()
        })
        for (url, method, headers, body, expected) in [
            ("http://example.com/", "POST", [:], Data(), MacOSReviewedHTTP.Failure.denied),
            ("https://example.com/", "PUT", ["content-length": "1"], Data(), .denied),
            ("https://example.com/", "PATCH", [:], Data(repeating: 0, count: 4097), .limit),
            ("https://example.com/", "GET", [:], Data(), .denied),
        ] {
            do {
                _ = try await client.fetch(.init(url: url, method: method, headers: headers, body: body))
                XCTFail("Expected rejection")
            } catch { XCTAssertEqual(error as? MacOSReviewedHTTP.Failure, expected) }
        }
        let broker = MacOSReviewedDataBroker(transport: client, authorized: { true })
        defer { broker.stop() }
        let frame = Data(#"[{"kind":"fetch","id":1,"url":"https://example.com/","method":"POST","headers":{},"body":"eA=="}]"#.utf8)
        try broker.accept(JSONDecoder().decode([MacOSReviewedDataBroker.Command].self, from: frame))
        for _ in 0..<50 {
            if let reply = broker.take() { XCTAssertEqual(reply.error, "denied"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("No authorization result")
    }

    func testExplicitAuthRequiresHTTPSAndNeverFollowsOtherOrigin() async throws {
        let ip = try XCTUnwrap(IPv4Address("93.184.216.34"))
        let trace = Trace()
        let client = MacOSReviewedHTTP(hosts: ["example.com", "example.net"], resolve: { host in
            await trace.append("resolve:" + host)
            return [ip]
        }, exchange: { destination, _, data in
            await trace.append("exchange:" + destination.host + destination.target)
            let wire = String(decoding: data, as: UTF8.self)
            XCTAssertTrue(wire.contains("authorization: "))
            if destination.target == "/outside" {
                return Data("HTTP/1.1 302 Found\r\nLocation: https://example.net/other\r\nContent-Length: 0\r\n\r\n".utf8)
            }
            return Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8)
        })
        for (scheme, header, allowed) in [
            ("https", "Bearer synthetic-only", false),
            ("http", "Bearer synthetic-only", true),
            ("https", "Bearer wrong=padding", true),
            ("https", "Basic bm9jb2xvbg==", true),
            ("https", "Bearer value\r\nCookie: fixture", true),
        ] {
            do {
                _ = try await client.fetch(.init(url: "\(scheme)://example.com/", method: "GET", headers: ["authorization": header]),
                    allowAuthentication: allowed)
                XCTFail("Expected authentication rejection")
            } catch { XCTAssertEqual(error as? MacOSReviewedHTTP.Failure, .denied) }
        }
        let before = await trace.events
        XCTAssertTrue(before.isEmpty)
        let accepted = try await client.fetch(.init(url: "https://example.com/", method: "GET", headers: ["Authorization": "Basic Zml4dHVyZTpwdXJlbHktc3ludGhldGlj"]),
                                              allowAuthentication: true)
        XCTAssertEqual(accepted.status, 200)
        do {
            _ = try await client.fetch(.init(url: "https://example.com/outside", method: "GET", headers: ["authorization": "Bearer synthetic-only"]),
                allowAuthentication: true)
            XCTFail("A credential must not cross origin")
        } catch { XCTAssertEqual(error as? MacOSReviewedHTTP.Failure, .denied) }
        let events = await trace.events
        XCTAssertEqual(events, ["resolve:example.com", "exchange:example.com/", "resolve:example.com", "exchange:example.com/outside"])
    }

    func testAuthGrantDoesNotReplaceReadOrWriteGrant() async throws {
        let network = MacOSReviewedHTTP(hosts: ["example.com"], resolve: { _ in
            XCTFail("An authentication grant is not a method grant")
            throw MacOSReviewedHTTP.Failure.denied
        })
        let broker = MacOSReviewedDataBroker(transport: network, authenticationAuthorized: { true }, authorized: { false })
        defer { broker.stop() }
        let frame = Data(#"[{"kind":"fetch","id":1,"url":"https://example.com/","method":"GET","headers":{"Authorization":"Bearer synthetic"}}]"#.utf8)
        try broker.accept(JSONDecoder().decode([MacOSReviewedDataBroker.Command].self, from: frame))
        for _ in 0..<50 {
            if let reply = broker.take() { XCTAssertEqual(reply.error, "denied"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("No authorization result")
    }

    func testBufferedHTTPReplyRechecksAuthorizationAtDelivery() async throws {
        let isCurrent = OSAllocatedUnfairLock(initialState: true)
        let fixtureIP = try XCTUnwrap(IPv4Address("93.184.216.34"))
        let mock = MacOSReviewedHTTP(hosts: ["example.com"], resolve: { _ in [fixtureIP] }, exchange: { _, _, _ in
            Data("HTTP/1.1 200 OK\r\nContent-Length: 7\r\n\r\nfixture".utf8)
        })
        let broker = MacOSReviewedDataBroker(transport: mock, authorized: { isCurrent.withLock { $0 } })
        defer { broker.stop() }

        let command = Data(#"[{"kind":"fetch","id":1,"url":"https://example.com/","method":"GET","headers":{}}]"#.utf8)
        try broker.accept(JSONDecoder().decode([MacOSReviewedDataBroker.Command].self, from: command))
        var buffered: MacOSReviewedDataBroker.Reply?
        for _ in 0..<50 {
            if let reply = broker.take() { buffered = reply; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let reply = try XCTUnwrap(buffered)
        XCTAssertEqual(reply.checkedForDelivery().body, Data("fixture".utf8))
        isCurrent.withLock { $0 = false }
        let retired = reply.checkedForDelivery()
        XCTAssertNil(retired.body)
        XCTAssertNil(retired.status)
        XCTAssertNil(retired.url)
        XCTAssertEqual(retired.error, "unavailable")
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
