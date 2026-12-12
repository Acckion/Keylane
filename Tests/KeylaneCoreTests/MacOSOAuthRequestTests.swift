import XCTest
@testable import KeylaneCore

final class MacOSOAuthRequestTests: XCTestCase {
    private let app = "raycast://oauth?package_name=Extension"
    private let web = "https://raycast.com/redirect?packageName=Extension"
    private let challenge = String(repeating: "A", count: 43)

    private func request(_ redirect: String, state: String = "nonce") -> String {
        let path = redirect.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        return "https://example.invalid/auth?client_id=test&response_type=code&redirect_uri=\(path)&state=\(state)&code_challenge=\(challenge)&code_challenge_method=S256&scope=a+b"
    }

    private func envelope(_ scheme: String) -> String {
        Data("{\"nonce\":\"test\",\"providerName\":\"Example\",\"scheme\":\"\(scheme)\"}".utf8)
            .base64EncodedString().replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    func testGeneratedRoutesAndWebRelay() throws {
        for (route, target) in [(app, "raycast://oauth"), (web, "raycast://oauth"),
                                ("com.raycast:/oauth", "com.raycast:/oauth"),
                                ("com.raycast:/oauth?package_name=Extension", "com.raycast:/oauth")] {
            let state = route == web ? envelope("raycast") : "nonce"
            let raw = request(route, state: state)
            let policy = try MacOSOAuthRequest(raw)
            XCTAssertEqual(policy.url.absoluteString, raw)
            let callback = try XCTUnwrap(URL(string: target + "?package_name=Extension&code=a%2Bb%26c&state=" + state))
            XCTAssertEqual(policy.callbackScheme, callback.scheme)
            XCTAssertEqual(try policy.validate(callback), callback.absoluteString)
        }
    }

    func testInvalidRequests() {
        for (source, replacement) in [
            ("https://", "http://"), ("example.invalid", "u@example.invalid"),
            ("example.invalid", ""), ("example.invalid", "example.invalid:65536"),
            ("client_id=test", "client_id=+"), ("client_id=test", "client_id=t&client_id=t"),
            ("state=nonce", "state="), ("state=nonce", "state=test&%73tate=nonce"),
            ("state=nonce", "state=%FF"), ("S256", "plain"), (challenge, "short"),
            ("response_type=code", "response_type=token"), ("scope=a+b", "scope=x#fragment")
        ] {
            XCTAssertThrowsError(try MacOSOAuthRequest(request(app).replacingOccurrences(of: source, with: replacement)))
        }
        XCTAssertThrowsError(try MacOSOAuthRequest(request(app + "x")))
        XCTAssertThrowsError(try MacOSOAuthRequest(request(web)))
        XCTAssertThrowsError(try MacOSOAuthRequest(request(web, state: envelope("other"))))
    }

    func testRejectsWrongTargetsAndAmbiguousCallbacks() throws {
        let policy = try MacOSOAuthRequest(request(app))
        for target in ["raycast://oauth/", "raycast://user@oauth", "raycast://oauth:42", "raycast://oauth.invalid",
                       "com.raycast:/oauth", "https://raycast.com/redirect", "raycast:/oauth"] {
            let url = try XCTUnwrap(URL(string: target + "?code=x&state=nonce"))
            XCTAssertThrowsError(try policy.validate(url))
        }
        let uri = try MacOSOAuthRequest(request("com.raycast:/oauth"))
        XCTAssertThrowsError(try uri.validate(URL(string: "com.raycast:///oauth?code=x&state=nonce")!))
        for query in ["state=nonce", "code=x", "state=wrong&code=x", "state=nonce&code=+", "state=nonce&code=%00",
                      "state=nonce&code=x&%63ode=y", "state=nonce&code=x&state=nonce", "state=nonce&code=x#error",
                      "state=nonce&error=&code=x", "state=nonce&code=x&package_name=Other",
                      "state=nonce&code=" + String(repeating: "x", count: 8192)] {
            let url = try XCTUnwrap(URL(string: "raycast://oauth?" + query))
            XCTAssertThrowsError(try policy.validate(url)) { error in
                XCTAssertFalse(String(describing: error).contains("nonce"))
                XCTAssertFalse(String(describing: error).contains("code="))
            }
        }
    }

    func testAuthorizationRequiresSeparateViewGrant() throws {
        typealias Interaction = MacOSReviewedDesktopAction.Interaction
        let action = try XCTUnwrap(Interaction(method: "oauthAuthorize", payload: request(app)))
        XCTAssertEqual(action.capability, "oauth.authorize")
        XCTAssertFalse(Interaction.noViewCapabilities.contains(action.capability))
        XCTAssertTrue(MacOSReviewedViewSession.canRun(["view.render", action.capability]))
        XCTAssertNil(Interaction(method: "oauthAuthorize", payload: "http://example.invalid"))
    }

    @MainActor
    func testBrowserCancellationAndLateCallbacks() async throws {
        let callback = try XCTUnwrap(URL(string: "raycast://oauth?state=nonce&code=ok"))
        let cancelled = MacOSOAuthBrowser.Attempt()
        var cancels = 0
        let started = AsyncStream<Void>.makeStream()
        let task = Task { @MainActor in
            try await cancelled.wait(isValid: { true }, start: {
                started.continuation.yield(())
                return true
            }, cancel: { cancels += 1 })
        }
        var iterator = started.stream.makeAsyncIterator()
        await iterator.next()
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled authorization returned a URL") }
        catch is CancellationError {}
        cancelled.receive(callback, nil)
        XCTAssertEqual(cancels, 1)

        let closed = MacOSOAuthBrowser.Attempt()
        closed.invalidate()
        closed.receive(callback, nil)
        do {
            _ = try await closed.wait(isValid: { true }, start: { true }, cancel: { cancels += 1 })
            XCTFail("Closed window accepted callback")
        } catch MacOSOAuthBrowser.Failure.unavailableWindow {}
        XCTAssertEqual(cancels, 2)
        let fresh = MacOSOAuthBrowser.Attempt()
        fresh.receive(callback, nil)
        let result = try await fresh.wait(isValid: { true }, start: { true }, cancel: { XCTFail() })
        XCTAssertEqual(result, callback)
    }
}
