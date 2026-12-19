import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class ClipboardInputTests: XCTestCase {
    #if KEYLANE_LOCAL_STORE_TEST
    func testTrialClipboardUsesEmptyTextOnlyForCurrentReadsAndNullWrites() throws {
        for view in [false, true] {
            let files = view ? MacOSReviewedRaycastViewAdapter.files(for: .tinycast) : MacOSReviewedRaycastAPI.files(for: .tinycast)
            let path = view ? MacOSReviewedRaycastViewAdapter.modulePath : "node_modules/@raycast/api/index.js"
            let source = String(decoding: try XCTUnwrap(files.first { $0.path == path }).body, as: UTF8.self)
            let start = try XCTUnwrap(source.range(of: "const trialClipboard =")).lowerBound
            let end = try XCTUnwrap(source.range(of: "const copyTextToClipboard =", range: start..<source.endIndex)).lowerBound
            let context = try XCTUnwrap(JSContext())
            context.evaluateScript(#"""
            globalThis.keylane = { desktopGrants: ["clipboard.write", "clipboard.paste"] };
            const grants = new Set(["clipboard.history.read"]);
            const writes = [], reads = [];
            let current = {}, historyAllowed = true;
            const historyCalls = [];
            function desktopRequest(kind, grant, payload) {
              if (kind === "operation") writes.push(JSON.parse(payload));
              if (kind === "clipboardHistory") {
                historyCalls.push([grant, payload]);
                if (!historyAllowed) throw Error("consent denied");
                return payload === "5" ? {text:"older", html:"<b>older</b>"} : {};
              }
              if (kind === "clipboardText") return {text:"restricted"};
              if (kind === "clipboard") { reads.push(kind); return current; }
              return {};
            }
            const desktopRead = desktopRequest, desktopQuery = desktopRequest;
            \#(String(source[start..<end]).replacingOccurrences(of: "export ", with: ""))
            var result = "pending";
            (async () => {
              let calls = 0;
              const text = await Clipboard.readText({ get offset() { calls++; return 0; } });
              if (calls !== 1 || text !== "" || await Clipboard.readText(1) !== undefined) throw Error("read");
              for (const offset of [6, -1, {}, {offset: 0}]) {
                let rejected = false;
                try { await Clipboard.readText({offset}); } catch (e) { rejected = e instanceof RangeError; }
                if (!rejected) throw Error("offset");
              }
              await Clipboard.copy(null, {transient:true});
              await Clipboard.paste(undefined);
              if (writes.length !== 2 || writes[0].concealed !== true ||
                  writes.some(v => v.text !== "")) throw Error("write");
              grants.delete("clipboard.history.read");
              grants.add("clipboard.read");
              globalThis.keylane.desktopGrants.push("clipboard.read");
              if (await Clipboard.readText(1) !== "") throw Error("current empty");
              const file = "/selection/00000000-0000-0000-0000-0000000000ab";
              current = { text:"value", file, html:"<b>value</b>" };
              if (await Clipboard.readText({offset:2}) !== "value" ||
                  (await Clipboard.read(3)).file !== file || reads.length !== 4) throw Error("current item");
              for (const op of ["copy","paste"]) {
                await Clipboard[op](current);
                const copied = writes.pop();
                if (copied.target !== file || copied.text != null || copied.html != null) throw Error("file precedence");
                await Clipboard[op]({html:"<i>value</i>"});
                const rich = writes.pop();
                if (rich.text !== rich.html || rich.text !== "<i>value</i>") throw Error("html fallback");
                await Clipboard[op]({file:"", text:0, html:false});
                const scalar = writes.pop();
                if (scalar.target != null || scalar.text !== "0" || scalar.html !== "false") throw Error("scalar");
                await Clipboard[op]({text:false, html:"fallback"});
                if (writes.pop().text !== "false") throw Error("boolean");
                let denied = false;
                try { await Clipboard[op]({file:"/tmp/invalid", text:"invalid"}); } catch { denied = true; }
                if (!denied || writes.length !== 2) throw Error("untrusted path");
              }
              if (!\#(view)) {
                globalThis.keylane.desktopGrants = ["clipboard.text.read"];
                if (await Clipboard.readText(2) !== "restricted") throw Error("text only");
              }
              grants.add("clipboard.history.read");
              globalThis.keylane.desktopGrants.push("clipboard.history.read");
              if ((await Clipboard.read(5)).html !== "<b>older</b>" ||
                  await Clipboard.readText({offset:5}) !== "older") throw Error("history");
              historyAllowed = false;
              let refused = false;
              try { await Clipboard.readText(3); } catch (e) { refused = e.message === "consent denied"; }
              if (!refused || reads.length !== 4 || historyCalls.some(([grant]) => grant !== "clipboard.history.read") ||
                  historyCalls.map(([,offset]) => offset).join() !== "1,5,5,3") throw Error("history consent");
              result = "ok";
            })().catch(e => result = String(e));
            """#)
            XCTAssertNil(context.exception)
            XCTAssertEqual(context.objectForKeyedSubscript("result")?.toString(), "ok")
        }
    }
    #endif

    func testReviewedClipboardRejectsBeforeDispatch() throws {
        for view in [false, true] {
            let files = view ? MacOSReviewedRaycastViewAdapter.files : MacOSReviewedRaycastAPI.files
            let path = view ? MacOSReviewedRaycastViewAdapter.modulePath : "node_modules/@raycast/api/index.js"
            let source = String(decoding: try XCTUnwrap(files.first { $0.path == path }).body, as: UTF8.self)
            let start = try XCTUnwrap(source.range(of: "const trialClipboard =")).lowerBound
            let end = try XCTUnwrap(source.range(of: "const copyTextToClipboard =", range: start..<source.endIndex)).lowerBound
            let clipboard = String(source[start..<end]).replacingOccurrences(of: "export ", with: "")
            let context = try XCTUnwrap(JSContext())
            context.evaluateScript(#"""
            var calls = [];
            globalThis.keylane = { desktopGrants: ["clipboard.write", "clipboard.paste"] };
            function record(method, grant, payload) { calls.push(payload); return {}; }
            function desktopRequest(...args) { return record(...args); }
            async function desktopRead(...args) { return record(...args); }
            \#(clipboard)
            var outcome = "pending";
            (async () => {
              const file = "/selection/00000000-0000-0000-0000-0000000000aB";
              for (const kind of ["copy", "paste"]) {
                const before = calls.length;
                for (const value of [{file:"/tmp/synthetic"}, {file:"/selection/bad"}, {file,text:""},
                    {file,html:"x"}, {}, null, {text:1}, {html:false}, "😀".repeat(1025),
                    {html:"x".repeat(4097)}, "\0".repeat(3000), "\ud800"]) {
                  let rejected = false;
                  try { await Clipboard[kind](value); } catch { rejected = true; }
                  if (!rejected || calls.length !== before) throw Error(kind + " invalid dispatch");
                }
                try { await Clipboard[kind]("x", {concealed:1}); } catch {}
                if (calls.length !== before) throw Error("invalid option");
                await Clipboard[kind](0);
                await Clipboard[kind]("");
                await Clipboard[kind]({file});
                await Clipboard[kind]({text:"😀".repeat(1024), html:"x".repeat(4096)}, {concealed:true});
                const batch = calls.slice(before).map(value => JSON.parse(value));
                if (batch.length !== 4 || batch.some(v => v.kind !== kind || v.copyAction != null) ||
                    batch[0].text !== "0" || batch[1].text !== "" || batch[2].target !== file ||
                    batch[3].concealed !== true) throw Error(kind + " valid dispatch");
              }
              outcome = "ok";
            })().catch(error => { outcome = String(error); });
            """#)
            XCTAssertNil(context.exception)
            XCTAssertEqual(context.objectForKeyedSubscript("outcome")?.toString(), "ok", path)
            let calls = try XCTUnwrap(context.objectForKeyedSubscript("calls")?.toArray() as? [String])
            XCTAssertEqual(calls.count, 8)
            for payload in calls {
                XCTAssertNotNil(MacOSReviewedDesktopAction.Interaction(method: "operation", payload: payload))
            }
        }
    }
}
