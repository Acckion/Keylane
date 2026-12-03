import XCTest
@testable import KeylaneCore

final class AIPublicWebPageTests: XCTestCase {
    func testRejectsAmbiguousPrivateAndCredentialBearingURLs() throws {
        for raw in ["http://example.com", "https://user:pass@example.com", "https://example.com:8443",
                    "https://127.1", "https://[::1]", "https://2130706433", "https://localhost",
                    "https://a.local", "https://a.internal", "https://example.com?token=x",
                    "https://example.com/#fragment", "https://%65xample.com", "https://example.com\\@host.net",
                    "https://example.com."] {
            XCTAssertThrowsError(try AIPublicWebPage(["url": .string(raw)]), raw)
        }
        let page = try AIPublicWebPage(["url": .string("https://EXAMPLE.com:443/articles/")])
        XCTAssertEqual(page.url.absoluteString, "https://example.com/articles/")
        let arguments = page.fetchArguments(address: "93.184.216.34")
        XCTAssertEqual(arguments.first, "-q")
        XCTAssertTrue(arguments.contains("example.com:443:93.184.216.34"))
        XCTAssertTrue(arguments.contains("--noproxy"))
        XCTAssertFalse(arguments.contains("--location"))
    }

    func testDNSRejectsMixedPrivateAndPublicAnswers() throws {
        for ip in ["0.0.0.0", "127.0.0.1", "10.1.2.3", "172.31.0.2", "192.168.1.2",
                   "169.254.169.254", "100.100.100.200", "192.0.2.8", "198.18.0.2",
                   "203.0.113.2", "224.0.0.1", "255.255.255.255", "::ffff:127.0.0.1", "0177.0.0.1"] {
            XCTAssertThrowsError(try AIPublicWebPage.address(from: "ip_address: 93.184.216.34\nip_address: " + ip), ip)
        }
        XCTAssertThrowsError(try AIPublicWebPage.address(from: "name: alias.example.com."))
        XCTAssertEqual(try AIPublicWebPage.address(from: "name: alias.example.com.\nipv6_address: 2001:db8::1\nip_address: 93.184.216.34\n"), "93.184.216.34")
    }

    private func response(_ body: String, code: String = "200", type: String = "text/html") -> Data {
        Data((body + AIPublicWebPage.responseMarker + code + "\n" + type).utf8)
    }

    func testRejectsRedirectsBinaryAndOversizedResponses() {
        XCTAssertThrowsError(try AIPublicWebPage.text(from: response("Untrusted redirect", code: "302")))
        XCTAssertThrowsError(try AIPublicWebPage.text(from: response("binary", type: "application/pdf")))
        XCTAssertThrowsError(try AIPublicWebPage.text(from: response(String(repeating: "x", count: AIPublicWebPage.maximumBytes + 1))))
    }

    func testExtractsTextWithoutActiveContentAndBoundsResult() throws {
        let html = "<head><title>ignored</title></head><h1>Heading</h1><!-- hidden --><script>fetch('http://localhost')</script><p>Hello &amp; world</p>"
        XCTAssertEqual(try AIPublicWebPage.text(from: response(html)), "Heading Hello & world")
        let capped = try AIPublicWebPage.text(from: response(String(repeating: "文", count: 5000), type: "text/plain"))
        XCTAssertTrue(capped.hasSuffix("（正文已截断）"))
        XCTAssertLessThan(capped.utf8.count, 12_050)
    }
}
