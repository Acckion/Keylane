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

    func testDeliveredExtensionLinksAndInitialSearch() throws {
        let target = "extension:raycast:owner/demo/find"
        let query = "?arguments=%7B%22strict%22%3A%220%22%7D&launchContext=%7B%22n%22%3A1%7D&fallbackText=a%2Bb"
        func resolve(_ raw: String, _ ids: [String]) throws -> Lifecycle.Link? {
            Lifecycle.Link.parseExtensionURL(try XCTUnwrap(URL(string: raw)), installedIDs: ids)
        }
        for scheme in ["keylane", "raycast", "com.raycast"] {
            for route in ["owner/demo/find", "demo/find"] {
                let raw = scheme + "://extensions/" + route + query
                let link = try XCTUnwrap(resolve(raw, [target]))
                XCTAssertEqual(link.commandID, target)
                XCTAssertEqual(link.arguments, ["strict": "0"])
                XCTAssertEqual(link.input.context, #"{"n":1}"#)
                XCTAssertEqual(link.input.initialSearchText(depth: 0, controlled: nil, isNew: true), "a+b")
                XCTAssertEqual(link.input.initialSearchText(depth: 0, controlled: "", isNew: true), "a+b")
                XCTAssertNil(link.input.initialSearchText(depth: 1, controlled: nil, isNew: true))
                XCTAssertNil(link.input.initialSearchText(depth: 0, controlled: "custom", isNew: true))
                XCTAssertNil(link.input.initialSearchText(depth: 0, controlled: nil, isNew: false))
                XCTAssertNil(try resolve(raw + "&context=%7B%7D", [target]))
            }
        }
        let short = "keylane://extensions/demo/find"
        func destination(_ url: String, _ ids: [String]) throws -> String? {
            switch Lifecycle.Link.destination(try XCTUnwrap(URL(string: url)), installedIDs: ids) {
            case .command(let link): return link.commandID
            case .unavailable: return "unavailable"
            case .launcher: return "launcher"
            case nil: return nil
            }
        }
        XCTAssertEqual(try destination(short, [target]), target)
        XCTAssertEqual(try destination(short, []), "unavailable")
        XCTAssertEqual(try destination(short, [target, "extension:raycast:other/demo/find"]), "unavailable")
        XCTAssertEqual(try destination("raycast://extensions/other/demo/find", [target]), "unavailable")
        XCTAssertEqual(try destination("com.raycast://unsupported", [target]), "launcher")
        XCTAssertNil(try destination("keylane://ai/chat/test", [target]))
        XCTAssertNil(try resolve(short, []))
        XCTAssertNil(try resolve(short, [target, "extension:raycast:other/demo/find"]))
        XCTAssertNil(try resolve(short + "?source=webstore", [target]))
        XCTAssertNil(try resolve(short + "?launchType=background", [target]))
        XCTAssertNil(try resolve("https://extensions/owner/demo/find", [target]))
        XCTAssertEqual(try resolve("keylane://extensions/other/demo/find", [target])?.commandID,
                       "extension:raycast:other/demo/find")
        XCTAssertNil(Lifecycle.Input(fallbackText: String(repeating: "字", count: 86))
            .initialSearchText(depth: 0, controlled: nil, isNew: true))
    }

    #if KEYLANE_LOCAL_STORE_TEST
    func testTrialExternalLaunchRequiresUniqueDestination() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        \(Lifecycle.javascript(for: .tinycast))
        let result;
        reviewedLifecycle((kind, data) => { result = data; }, {extensionName:"source"})
          .launchCommand({extensionName:"other",name:"go",arguments:{n:0},context:{x:1}});
        """)
        XCTAssertNil(context.exception)
        let raw = try XCTUnwrap(context.evaluateScript("result")?.toString())
        let launch = try JSONDecoder().decode(Lifecycle.Launch.self, from: Data(raw.utf8))
        let source = "extension:raycast:one/source/start"
        let first = "extension:raycast:one/other/go"
        let second = "extension:raycast:two/other/go"
        XCTAssertNil(launch.target(source: source, candidates: []))
        XCTAssertNil(launch.target(source: source, candidates: [first, second]))
        XCTAssertEqual(launch.target(source: source, candidates: [source, second]), second)
        XCTAssertEqual(launch.arguments?["n"], "0")
        XCTAssertEqual(launch.input.context, #"{"x":1}"#)
        XCTAssertTrue(launch.input.forwarded)
    }
    #endif

    func testLaunchRequiresAuthorizationAndHostTrackedTrialChain() throws {
        func ticket(_ capabilities: Set<String>, forwarded: Bool = false, background: Bool = false, external: Bool = false,
                    source: String = "extension:raycast:owner/ext/start", input: Lifecycle.Input? = nil) -> StoreGuestRunTicket {
            let id = UUID().uuidString
            let install = StoreRuntimeBridge.Installation(id: id, generation: 9)
            let receipt = StoreRuntimeBridge.Receipt(
                provenance: .init(installation: install, entry: "src/test.js", projectDigest: "", runtimeDigest: ""),
                artifactDigest: "")
            var context = StoreGuestLaunchContext()
            context.isLocalTrialCommand = external
            context.destinations = ["extension:raycast:owner/ext/allowed"]
            context.invocation = input ?? .init(type: background ? .background : .userInitiated, forwarded: forwarded)
            return .init(id: UUID(), profileID: UUID(), installation: install, receipt: receipt,
                         commandID: source, capabilities: capabilities,
                         launchContext: context, liveLease: { true })
        }
        let valid = try JSONDecoder().decode(MacOSNoViewCapabilities.Response.self, from: Data(
            #"{"effects":[{"kind":"launchCommand","value":"{\"command\":\"allowed\",\"type\":\"background\",\"context\":\"{\\\"value\\\":123}\",\"fallbackText\":\"search\"}"}]}"#.utf8))
        let grant: Set<String> = [MacOSNoViewCapabilities.commandLaunch]
        let external = try JSONDecoder().decode(MacOSNoViewCapabilities.Response.self, from: Data(
            #"{"effects":[{"kind":"launchCommand","value":"{\"command\":\"run\",\"extensionName\":\"other\",\"type\":\"userInitiated\"}"}]}"#.utf8))
        XCTAssertThrowsError(try MacOSNoViewCapabilities.validate(external, ticket: ticket(grant)))
        XCTAssertThrowsError(try MacOSNoViewCapabilities.validate(external, ticket: ticket([], external: true)))
        XCTAssertThrowsError(try MacOSNoViewCapabilities.validate(external, ticket: ticket(grant, forwarded: true, external: true)))
        XCTAssertNoThrow(try MacOSNoViewCapabilities.validate(external, ticket: ticket(grant, external: true)))

        func hop(_ index: Int, from source: String, input: Lifecycle.Input, grants: Set<String>) throws -> Lifecycle.Launch {
            #if KEYLANE_LOCAL_STORE_TEST
            let guest = try XCTUnwrap(JSContext())
            let wire = try XCTUnwrap(guest.evaluateScript("""
                \(Lifecycle.javascript(for: .tinycast))
                const effects = [];
                const api = reviewedLifecycle((kind,value) => effects.push({kind,value}),
                    {extensionName:"\(source.split(separator: "/")[1])"});
                api.launchCommand({extensionName:"ext\(index)", name:"run", context:{step:\(index)}, arguments:{n:0}});
                ({effects})
                """)?.toDictionary())
            XCTAssertNil(guest.exception)
            #else
            let payload = ["command": "run", "extensionName": "ext\(index)", "type": "userInitiated"]
            let value = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
            let wire = ["effects": [["kind": "launchCommand", "value": value]]]
            #endif
            let response = try JSONDecoder().decode(MacOSNoViewCapabilities.Response.self,
                                                    from: JSONSerialization.data(withJSONObject: wire))
            #if KEYLANE_LOCAL_STORE_TEST
            if let helper = ProcessInfo.processInfo.environment["TEST_RUN_HELPER"] {
                // Carry the previous invocation through a new helper, as for distinct extensions.
                let script = """
                \(Lifecycle.javascript(for: .tinycast))
                var __keylaneCommandExports = { default: async () => {
                  const api = reviewedLifecycle((kind, data) => keylane[kind](data), keylane.environment);
                  const last = JSON.parse(keylane.invocation.context || '{"step":0}');
                  if (last.step !== \(input.depth)) throw Error("lost context");
                  await api.launchCommand({extensionName:"ext\(index)",name:"run",context:{step:\(index)},arguments:{n:0}});
                }};
                """
                let request = try MacOSRestrictedNoViewDriver.prebuiltRequest(source: script)
                var frame = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
                frame["environment"] = ["extensionName": String(source.split(separator: "/")[1])]
                frame["invocation"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(input))
                frame["commandLaunch"] = true
                let reply = try MacOSOwnedHelperProcess().run(helper: URL(fileURLWithPath: helper),
                    input: JSONSerialization.data(withJSONObject: frame), timeout: .seconds(4), outputLimit: 192*1024)
                let result = try JSONDecoder().decode(MacOSNoViewCapabilities.Response.self, from: reply)
                XCTAssertEqual(result.effects.map(\.value), response.effects.map(\.value))
                XCTAssertEqual(result.effects.map(\.kind), response.effects.map(\.kind))
            }
            #endif
            let outputs = try MacOSNoViewCapabilities.validate(response, ticket: ticket(
                grants, external: true, source: source, input: input)).0
            guard case let .launchCommand(_, _, _, launch)? = outputs.first else {
                XCTFail("Expected a validated command launch")
                throw CocoaError(.coderInvalidValue)
            }
            return launch
        }
        let ids = (0...8).map { "extension:raycast:owner/ext\($0)/run" }
        var current = Lifecycle.Input()
        for index in 1...8 {
            let source = ids[index - 1]
            let next = try hop(index, from: source, input: current, grants: grant)
            XCTAssertEqual(next.target(source: source, candidates: ids), ids[index])
            current = next.input
            XCTAssertTrue(current.forwarded && current.valid)
            XCTAssertEqual(current.depth, index)
            #if KEYLANE_LOCAL_STORE_TEST
            XCTAssertEqual(next.arguments?["n"], "0")
            XCTAssertEqual(current.context, #"{"step":\#(index)}"#)
            #endif
            if index == 2 {
                let cycle = try hop(0, from: ids[index], input: current, grants: grant)
                XCTAssertNil(cycle.target(source: ids[index], candidates: ids))
                XCTAssertThrowsError(try hop(3, from: ids[index], input: current, grants: []))
                let restored = try JSONDecoder().decode(Lifecycle.Input.self, from: JSONEncoder().encode(current))
                XCTAssertThrowsError(try hop(3, from: ids[index], input: restored, grants: grant))
                XCTAssertThrowsError(try MacOSNoViewCapabilities.validate(valid, ticket: ticket(grant, input: current)))
            }
        }
        XCTAssertThrowsError(try hop(9, from: ids[8], input: current, grants: grant))

        func effect(_ args: [String: Any]) throws -> MacOSNoViewCapabilities.Response {
            let json = try JSONSerialization.data(withJSONObject: [
                "command": "allowed", "type": "userInitiated", "arguments": args
            ])
            let wire = ["effects": [["kind": "launchCommand", "value": String(decoding: json, as: UTF8.self)]]]
            return try JSONDecoder().decode(MacOSNoViewCapabilities.Response.self,
                                            from: JSONSerialization.data(withJSONObject: wire))
        }
        let scalars = try effect(["strict": 0, "flag": false, "enabled": true, "ratio": 1.5, "text": "000"])
        let scalarOutputs = try MacOSNoViewCapabilities.validate(scalars, ticket: ticket(grant)).0
        guard case let .launchCommand(_, _, _, scalarLaunch)? = scalarOutputs.first else { return XCTFail("Missing launch") }
        XCTAssertEqual(scalarLaunch.arguments,
                       ["strict": "0", "flag": "false", "enabled": "true", "ratio": "1.5", "text": "000"])
        XCTAssertThrowsError(try MacOSNoViewCapabilities.validate(scalars, ticket: ticket([])))
        for value: Any in [NSNull(), [0], ["nested": true], String(repeating: "x", count: 257)] {
            XCTAssertThrowsError(try MacOSNoViewCapabilities.validate(effect(["arg": value]), ticket: ticket(grant)))
        }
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
