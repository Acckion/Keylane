import Foundation
import JavaScriptCore
import XCTest

@testable import KeylaneCore

final class FormFocusResetProductTests: XCTestCase {
    func testSubmitSnapshotsTagsBeforeCallbackAndRejectsFailedWrites() throws {
        let context = try XCTUnwrap(JSContext())
        let script = """
        (() => {
          const grants = new Set(["cache.write"]), component = type => ({type});
          const writes = [];
          const require = () => ({Cache: class {
            set(key, encoded) { writes.push([key, ...JSON.parse(encoded)]); }
          }});
          \(MacOSReviewedRaycastFormAdapter.source)
          activeFields = {wire:[{id:"tags", kind:"tags"}], storageKeys:new Map([["tags","stored"]])};
          submitForm(values => { values.tags.reverse(); }, {tags:["b","a"]});
          submitForm(() => false, {tags:["rejected"]});
          return JSON.stringify(writes);
        })()
        """
        let result = context.evaluateScript(script)
        XCTAssertNil(context.exception, context.exception?.toString() ?? "")
        XCTAssertEqual(result?.toString(), #"[["stored","b","a"]]"#)
    }

    func testResetUsesLiveDefaultWithoutReplacingEditsOnRender() throws {
        let context = try XCTUnwrap(JSContext())
        let script = """
        (() => {
          const grants = new Set(), component = type => ({type}), visible = node => node.children;
          const events = new Map(), bind = (key, fn) => events.set(key, fn);
          \(MacOSReviewedRaycastFormAdapter.source)
          const props = {id:"name", kind:"text", defaultValue:"original"};
          const field = {type:"field", props, children:[]};
          const render = () => formProjection({props:{},children:[field]}, "form").form.fields[0].value;
          const values = [render()];
          events.get("edit:name")("edited");
          props.defaultValue = "latest";
          values.push(render());
          field.resetRequest = 1;
          values.push(render());
          delete props.defaultValue;
          values.push(render());
          field.resetRequest = 2;
          values.push(render());
          return values;
        })()
        """
        let result = context.evaluateScript(script)
        XCTAssertNil(context.exception, context.exception?.toString() ?? "")
        XCTAssertEqual(result?.toArray() as? [String], ["original", "edited", "latest", "latest", ""])
    }

    #if KEYLANE_LOCAL_STORE_TEST
    func testFormRestoresStoredDraftOncePerMountAndRespectsControlledValues() throws {
        let context = try XCTUnwrap(JSContext())
        let result = context.evaluateScript("""
        (() => {
          const grants = new Set(["cache.write"]), host = {identity:{entryPointName:"example"}};
          const component = type => ({type}), visible = node => node.children;
          const events = new Map(), bind = (key, fn) => events.set(key, fn);
          const TextEncoder = class { encode(text) { return Array.from(text); } };
          const stored = new Map(), require = () => ({Cache: class {
            set(key, value) { stored.set(key,value); }
            __keylanePeek(key) { return stored.get(key); }
          }});
          \(MacOSReviewedRaycastFormAdapter.source(for: .tinycast))
          const props = {id:"item",kind:"text",defaultValue:"seed",storeValue:true};
          const mount = () => ({type:"field", props, children:[]});
          const render = field => formProjection({props:{},children:[field]}, 1).form.fields[0].value;
          const field = mount();
          if (render(field) !== "seed") return false;
          events.get("edit:item")("draft");
          if (render(field) !== "draft" || stored.size) return false;
          submitForm(() => true, {item:"draft"});
          const reopened = mount();
          if (render(reopened) !== "draft" || stored.size !== 1) return false;
          stored.clear();
          if (render(reopened) !== "draft" || render(mount()) !== "seed") return false;
          submitForm(() => true, {item:"saved"});
          props.value = "";
          if (render(mount()) !== "") return false;
          delete props.value;
          props.kind = "checkbox";
          props.defaultValue = false;
          return render(reopened) === false;
        })()
        """)
        XCTAssertNil(context.exception, context.exception?.toString() ?? "")
        XCTAssertEqual(result?.toBool(), true)
    }

    func testTrialPasswordCallbacksAndDefaultNeverEnterStoredValues() throws {
        let context = try XCTUnwrap(JSContext())
        let result = context.evaluateScript("""
        (() => {
          const grants = new Set(["cache.write"]), host = {identity:{entryPointName:"example"}};
          const component = type => ({type}), visible = node => node.children;
          const events = new Map(), bind = (key, fn) => events.set(key, fn);
          const calls = [], TextEncoder = class { encode(text) { return Array.from(text); } };
          const require = () => ({Cache: class {
            set() { calls.push("stored"); }
            __keylanePeek() { calls.push("read"); }
          }});
          \(MacOSReviewedRaycastFormAdapter.source(for: .tinycast))
          const props = {id:"p",kind:"password",defaultValue:"seed",storeValue:true,
            onChange:value => calls.push(value), onBlur:e => calls.push(e.target.value),
            onFocus:e => calls.push(e.target.value)};
          const field = {type:"field",props,children:[]};
          const render = () => {
            events.clear();
            return formProjection({props:{},children:[field]}, 1).form.fields[0];
          };
          const first = render();
          if (first.value !== undefined || first.secure.seed !== "seed" || first.secure.controlled) return false;
          events.get("focus:p")("seed");
          events.get("edit:p")("edited");
          props.defaultValue = "later";
          if (render().secure.seed !== "seed" || formValues.get(1).has("p")) return false;
          events.get("blur:p")("edited");
          submitForm(values => calls.push(values.p), {p:"edited"});
          field.resetRequest = 1;
          if (render().secure.seed !== "later") return false;
          props.value = "";
          const controlled = render();
          if (!controlled.secure.controlled || controlled.secure.seed !== "") return false;
          events.get("edit:p")("candidate");
          events.get("blur:p")("candidate");
          delete props.onChange;
          render();
          return !events.has("edit:p") && calls.join("|") === "seed|edited|edited|edited|candidate|";
        })()
        """)
        XCTAssertNil(context.exception, context.exception?.toString() ?? "")
        XCTAssertEqual(result?.toBool(), true)
    }
    #endif

    func testActualFramesAndSessionGates() throws {
        guard let path = ProcessInfo.processInfo.environment["FORM_FOCUS_RESET_FRAMES"] else {
            throw XCTSkip("Run the synthetic BuildHelper/JSC focus and reset probe first")
        }
        let raw = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: [String: Any]]
        )
        func frame(_ name: String) throws -> MacOSReviewedViewSession.Detail {
            try JSONDecoder().decode(
                MacOSReviewedViewSession.Detail.self, from: JSONSerialization.data(withJSONObject: XCTUnwrap(raw[name]))
            )
        }
        typealias S = MacOSReviewedViewSession
        let first = try frame("initial")
        let one = try frame("focus1")
        let two = try frame("focus2")
        let reset = try frame("reset")
        let repeatFrame = try frame("repeat")
        let hidden = try frame("hidden")
        XCTAssertTrue([first, one, two, reset, repeatFrame, hidden].allSatisfy { $0.form?.valid == true })
        XCTAssertEqual(one.form?.fields.first { $0.id == "a" }?.focusRequest, 1)
        XCTAssertEqual(two.form?.fields.first { $0.id == "a" }?.focusRequest, 2)
        XCTAssertTrue(S.Event.formFocus("a", value: .text("A")).allowed(in: two))
        XCTAssertFalse(S.Event.formFocus("a", value: .text("A")).allowed(in: hidden))
        XCTAssertFalse(S.Event.formFocus("a", value: .toggle(false)).allowed(in: two))
        let fields = try XCTUnwrap(reset.form?.fields)
        XCTAssertNil(fields.first { $0.id == "p" }?.value)
        XCTAssertEqual(fields.first { $0.id == "p" }?.resetRequest, 6)
        XCTAssertEqual(fields.first { $0.id == "c" }?.initial, .toggle(false))
        let values: [String: S.FieldValue] = [
            "a": .text("A"), "b": .text("B"), "c": .toggle(false), "d": .text("2026-03-05"), "e": .tags(["one"]),
            "p": .text("synthetic-secret"),
        ]
        XCTAssertTrue(S.Event.formSubmit(reset.actions[0].id, values: values).allowed(in: reset))
        XCTAssertFalse(S.Event.formSubmit("stale", values: values).allowed(in: reset))
        XCTAssertFalse(S.Event.formEdit("p", value: .text("synthetic-secret")).allowed(in: reset))
        var legacy = try XCTUnwrap(raw["initial"])
        var form = try XCTUnwrap(legacy["form"] as? [String: Any])
        var oldFields = try XCTUnwrap(form["fields"] as? [[String: Any]])
        for index in oldFields.indices {
            oldFields[index].removeValue(forKey: "focusRequest")
            oldFields[index].removeValue(forKey: "resetRequest")
        }
        form["fields"] = oldFields
        legacy["form"] = form
        let old = try JSONDecoder().decode(S.Detail.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(old.form?.valid, true)
    }

    func testRepeatedResetThroughActualMailboxAndHelper() throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["FORM_FOCUS_RESET_BUNDLE"], let helper = env["FORM_FOCUS_RESET_HELPER"] else {
            throw XCTSkip("Supply the synthetic form runtime bundle")
        }
        typealias S = MacOSReviewedViewSession
        var launch = StoreGuestLaunchContext()
        launch.mode = .view
        let source = try String(contentsOfFile: bundle, encoding: .utf8)
        let mailbox = S.Mailbox()
        try S.run(
            helper: URL(fileURLWithPath: helper), source: source, process: MacOSOwnedHelperProcess(),
            timeout: .seconds(8), capabilities: ["view.render"], launch: launch, mailbox: mailbox,
            isCurrent: { true },
            publish: { detail, revision in
                XCTAssertTrue((detail.effects ?? []).isEmpty && (detail.dataRequests ?? []).isEmpty)
                if revision == 10 {
                    let values = try XCTUnwrap(
                        JSONSerialization.jsonObject(with: Data(detail.markdown.utf8)) as? [String: Any])
                    XCTAssertEqual(values["a"] as? String, "A")
                    XCTAssertEqual(values["b"] as? String, "B")
                    XCTAssertEqual(values["c"] as? Bool, false)
                    XCTAssertEqual(values["d"] as? String, "2026-03-05T00:00:00.000Z")
                    XCTAssertEqual(values["e"] as? [String], ["one"])
                    XCTAssertEqual(values["p"] as? String, "accepted")
                    XCTAssertTrue(mailbox.submit(.finish, revision: revision))
                    return
                }
                func action(_ title: String) throws -> String {
                    try XCTUnwrap(detail.actions.first { $0.title == title }).id
                }
                let form = try XCTUnwrap(detail.form)
                let field = try XCTUnwrap(form.fields.first { $0.id == "a" })
                XCTAssertNil(form.fields.first { $0.id == "p" }?.value)
                let event: S.Event
                switch revision {
                case 0: event = .formEdit("a", value: .text("edited"))
                case 1: event = .formEdit("b", value: .text("editedB"))
                case 2: event = .formEdit("c", value: .toggle(true))
                case 3: event = .formEdit("d", value: .text("2026-03-09"))
                case 4: event = .formEdit("e", value: .tags(["two"]))
                case 5: event = .action(try action("Focus"))
                case 6:
                    XCTAssertEqual(field.focusRequest, 1)
                    event = .action(try action("Focus Again"))
                case 7:
                    XCTAssertEqual(field.focusRequest, 2)
                    event = .action(try action("Reset"))
                case 8, 9:
                    XCTAssertEqual(field.initial, .text("A"))
                    let info = try XCTUnwrap(form.fields.first { $0.id == "display:6" }?.info)
                    let log = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(info.utf8)) as? [Any])
                    XCTAssertEqual(log.count, 10, "A same-value reset must not append another callback")
                    event =
                        revision == 8
                        ? .action(try action("Reset"))
                        : .formSubmit(
                            try action("Submit"),
                            values: [
                                "a": .text("A"), "b": .text("B"), "c": .toggle(false), "d": .text("2026-03-05"),
                                "e": .tags(["one"]), "p": .text("synthetic-secret"),
                            ])
                default: throw NSError(domain: "Unexpected form fixture revision", code: revision)
                }
                XCTAssertTrue(event.allowed(in: detail))
                XCTAssertTrue(mailbox.submit(.action(event), revision: revision))
            })
    }
}
