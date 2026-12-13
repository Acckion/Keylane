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

#if KEYLANE_LOCAL_STORE_TEST
extension MacOSOAuthRequestTests {
    func testViewLoginRequiresForegroundAction() {
        typealias Driver = MacOSRestrictedNoViewDriver
        XCTAssertFalse(Driver.canSignInFromView(.init(), explicitAction: false))
        XCTAssertTrue(Driver.canSignInFromView(.init(), explicitAction: true))
        XCTAssertFalse(Driver.canSignInFromView(.init(type: .background), explicitAction: true))
        XCTAssertFalse(Driver.canSignInFromView(.init(forwarded: true), explicitAction: true))
    }

    func testTrialNoViewSignInAdmission() throws {
        typealias Driver = MacOSRestrictedNoViewDriver
        XCTAssertTrue(Driver.canSignIn(.init()))
        XCTAssertFalse(Driver.canSignIn(.init(type: .background)))
        XCTAssertFalse(Driver.canSignIn(.init(forwarded: true)))
        let grants: Set<String> = ["oauth.authorize", "storage.request"]
        XCTAssertEqual(try Driver.desktopGrants(commandID: "test", capabilities: grants, foreground: true), ["oauth.authorize"])
        XCTAssertEqual(try Driver.desktopGrants(commandID: "test", capabilities: grants, foreground: false), [])
    }

    func testTrialDesktopHelperCallback() throws {
        guard let path = ProcessInfo.processInfo.environment["TEST_RUN_HELPER"] else {
            throw XCTSkip("Set TEST_RUN_HELPER to a trial helper")
        }
        let script = """
        globalThis.__keylaneCommandExports = {default: () => {
          const result = keylane.desktop("oauthAuthorize", "\(request(app))");
          if (JSON.parse(result) !== "raycast://oauth?state=nonce&code=fixture") throw Error();
          keylane.toast("ok");
        }};
        """
        let data = try MacOSRestrictedNoViewDriver.prebuiltRequest(source: script)
        var input = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        input["desktopGrants"] = ["oauth.authorize"]
        var calls = 0
        var finished = false
        _ = try MacOSOwnedHelperProcess().run(helper: URL(fileURLWithPath: path),
            input: JSONSerialization.data(withJSONObject: input) + Data([10]), timeout: .seconds(5),
            outputLimit: 192 * 1024, arguments: ["--reviewed-no-view-desktop"], nextFrame: { data in
                let frame = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                if let result = frame["result"] as? [String: Any] {
                    XCTAssertEqual((result["effects"] as? [[String: String]])?.first?["value"], "ok")
                    finished = true
                    return .finish
                }
                calls += 1
                let interaction = MacOSReviewedDesktopAction.Interaction(method: frame["method"] as? String,
                                                                         payload: frame["payload"] as? String)
                guard case .oauthAuthorize(let oauth) = interaction else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
                let callback = try oauth.validate(URL(string: "raycast://oauth?state=nonce&code=fixture")!)
                let json = try JSONEncoder().encode(callback)
                return .send(try JSONEncoder().encode(String(decoding: json, as: UTF8.self)) + Data([10]))
            })
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(finished)
    }
}
#endif
