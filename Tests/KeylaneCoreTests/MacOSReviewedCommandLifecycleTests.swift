import Foundation
import JavaScriptCore
import XCTest
import os
@testable import KeylaneCore

final class MacOSReviewedCommandLifecycleTests: XCTestCase {
    typealias Lifecycle = MacOSReviewedCommandLifecycle

    func testGuestLifecycleUsesCurrentOwnerAndDefaultLaunchType() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        \(Lifecycle.javascript)
        const effects = [], rejected = [];
        const api = reviewedLifecycle((kind, data) => effects.push([kind, JSON.parse(data)]),
                                      { ownerOrAuthorName: "owner", extensionName: "demo" });
        api.launchCommand({ name: "next", extensionName: "demo", ownerOrAuthorName: "owner", arguments: { q: "0" } });
        api.launchCommand({ name: "other", type: "background" });
        api.launchCommand({ name: "next", extensionName: "different" }).catch(() => rejected.push("extension"));
        api.launchCommand({ name: "next", ownerOrAuthorName: "different" }).catch(() => rejected.push("owner"));
        api.updateCommandMetadata({});
        api.updateCommandMetadata({ subtitle: null });
        """)
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("effects.length")?.toInt32(), 3)
        XCTAssertEqual(context.evaluateScript("effects[0][1].type")?.toString(), "userInitiated")
        XCTAssertEqual(context.evaluateScript("effects[0][1].arguments.q")?.toString(), "0")
        XCTAssertEqual(context.evaluateScript("effects[1][1].type")?.toString(), "background")
        XCTAssertEqual(context.evaluateScript("JSON.stringify(effects[2])")?.toString(),
                       #"["commandMetadata",{"subtitle":null}]"#)
        XCTAssertEqual(context.evaluateScript("rejected.sort().join(',')")?.toString(), "extension,owner")
    }

    func testLinksBoundToOwnedSchemeAndExactPath() throws {
        let raw = "keylane://extensions/owner/extension/run?context=%7B%22test%22%3A1%7D&fallbackText=%E4%B8%AD%E6%96%87"
        let value = try XCTUnwrap(Lifecycle.Link.parse(try XCTUnwrap(URL(string: raw))))
        XCTAssertEqual(value.commandID, "extension:raycast:owner/extension/run")
        XCTAssertEqual(value.input.context, #"{"test":1}"#)
        XCTAssertEqual(value.input.fallbackText, "中文")
        for rejected in [
            raw + "&context=%7B%7D", raw + "&launchType=background", raw + "#extra",
            raw.replacingOccurrences(of: "keylane:", with: "raycast:"),
            raw.replacingOccurrences(of: "/run", with: "/%2Frun"),
            raw.replacingOccurrences(of: "/run", with: "/.."),
            raw.replacingOccurrences(of: "extensions/", with: "user@extensions/"),
        ] {
            XCTAssertNil(Lifecycle.Link.parse(try XCTUnwrap(URL(string: rejected))))
        }
    }

    func testLaunchIsAuthorizedAndRestrictedToSiblingAndOneHop() throws {
        func ticket(_ capabilities: Set<String>, forwarded: Bool = false, background: Bool = false) -> StoreGuestRunTicket {
            let id = UUID().uuidString
            let install = StoreRuntimeBridge.Installation(id: id, generation: 9)
            let receipt = StoreRuntimeBridge.Receipt(
                provenance: .init(installation: install, entry: "src/test.js", projectDigest: "", runtimeDigest: ""),
                artifactDigest: "")
            var context = StoreGuestLaunchContext()
            context.destinations = ["extension:raycast:owner/ext/allowed"]
            context.invocation = .init(type: background ? .background : .userInitiated, forwarded: forwarded)
            return .init(id: UUID(), profileID: UUID(), installation: install, receipt: receipt,
                         commandID: "extension:raycast:owner/ext/start", capabilities: capabilities,
                         launchContext: context, liveLease: { true })
        }
        let valid = try JSONDecoder().decode(MacOSNoViewCapabilities.Response.self, from: Data(
            #"{"effects":[{"kind":"launchCommand","value":"{\"command\":\"allowed\",\"type\":\"background\",\"context\":\"{\\\"value\\\":123}\",\"fallbackText\":\"search\"}"}]}"#.utf8))
        let grant: Set<String> = [MacOSNoViewCapabilities.commandLaunch]
        let outputs = try MacOSNoViewCapabilities.validate(valid, ticket: ticket(grant)).0
        guard case let .launchCommand(_, generation, source, launch)? = outputs.first else { return XCTFail("No launch") }
        XCTAssertEqual(generation, 9)
        XCTAssertEqual(source, "extension:raycast:owner/ext/start")
        XCTAssertEqual(launch.command, "allowed")
        XCTAssertEqual(launch.input.type, .background)
        XCTAssertTrue(launch.input.forwarded)
        XCTAssertEqual(launch.fallbackText, "search")
        XCTAssertThrowsError(try MacOSNoViewCapabilities.validate(valid, ticket: ticket([])))
        XCTAssertThrowsError(try MacOSNoViewCapabilities.validate(valid, ticket: ticket(grant, forwarded: true)))
        XCTAssertThrowsError(try MacOSNoViewCapabilities.validate(valid, ticket: ticket(grant, background: true)))
        let missing = try JSONDecoder().decode(MacOSNoViewCapabilities.Response.self, from: Data(
            #"{"effects":[{"kind":"launchCommand","value":"{\"command\":\"missing\",\"type\":\"userInitiated\"}"}]}"#.utf8))
        XCTAssertThrowsError(try MacOSNoViewCapabilities.validate(missing, ticket: ticket(grant)))
    }

    func testOnlyEnabledMenuLeafCanBeInvoked() throws {
        let frame = try JSONDecoder().decode(MacOSReviewedViewSession.Detail.self, from: Data(
            #"{"markdown":"","actions":[],"menu":{"visible":true,"items":[{"kind":"submenu","id":"s","title":"Menu","children":[{"kind":"item","id":"yes","title":"Yes","enabled":true},{"kind":"item","id":"no","title":"No","enabled":false}]}]}}"#.utf8))
        XCTAssertTrue(frame.menu?.valid == true)
        XCTAssertTrue(MacOSReviewedViewSession.Event.menuAction("yes").allowed(in: frame))
        XCTAssertFalse(MacOSReviewedViewSession.Event.menuAction("no").allowed(in: frame))
        XCTAssertFalse(MacOSReviewedViewSession.Event.menuAction("s").allowed(in: frame))
    }
}
