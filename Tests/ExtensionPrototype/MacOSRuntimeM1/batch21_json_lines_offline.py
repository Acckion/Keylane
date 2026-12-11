"""Exercise the signed JSON Lines view with synthetic form input and desktop replies."""
import json
from pathlib import Path
import sys

from uuid_history_offline import View


CAPS = ["view.render", "clipboard.write", "clipboard.paste", "preferences.read"]
INPUT = r'''[
  {"中文": 123456789012345678901, "esc": "a\"b\\c", "structure": [1, {"note": "]},"}]},
  false,
  "word space",
  null
]'''
OUTPUT = r'''{"中文":123456789012345678901,"esc":"a\"b\\c","structure":[1,{"note":"]},"}]}
false
"word space"
null'''


def action(view, title):
    return next(item for item in view.frame["actions"] if item["title"] == title)


def submit(view, title, value):
    item = action(view, title)
    assert item["submitsForm"]
    view.send({"event": {"kind": "formSubmit", "actionID": item["id"], "values": {"input": value}}})


def awaiting(view, kind, text):
    request, = view.frame["dataRequests"]
    assert request["method"] == "operation", request
    assert json.loads(request["url"]) == {"kind": kind, "text": text}, request
    return request["id"]


def reply(view, request, granted):
    data = {"id": request, "status": 200, "headers": {}, "url": "desktop", "body": "e30="} if granted else {
        "id": request, "error": "denied",
    }
    view.event("data", data=data)


def verify(helper, bundle):
    with View(helper, bundle, capabilities=CAPS, preferences={"autopaste": False}) as view:
        # This is an array-to-JSONL converter, not an importer that skips bad rows.
        for invalid in ("", "[]", "null", '{"x":1}', '[{"good":1},\n{"broken":}]', '{"good":1}\n{"broken":}'):
            submit(view, "Format", invalid)
            assert view.frame["toast"]["style"] == "failure"
            assert "form" in view.frame and not view.frame.get("dataRequests")

        view.send({"event": {"kind": "formEdit", "actionID": "input", "values": {"input": INPUT}}})
        assert action(view, "View Result")["shortcut"] == {"key": "return", "modifiers": ["cmd", "shift"]}
        submit(view, "View Result", INPUT)
        assert view.frame["markdown"] == "```json\n" + OUTPUT + "\n```"
        assert not view.frame.get("dataRequests")
        view.action("Copy to Clipboard")
        reply(view, awaiting(view, "copy", OUTPUT), False)
        assert view.frame["toast"]["style"] == "failure" and view.frame["depth"] == 1
        view.action("Copy to Clipboard")
        reply(view, awaiting(view, "copy", OUTPUT), True)
        assert view.frame["toast"]["title"] == "Copied JSON Lines"
        view.event("back")
        assert view.frame["depth"] == 0 and view.frame["form"]["fields"][0]["value"] == INPUT
        submit(view, "Format", INPUT)
        reply(view, awaiting(view, "copy", OUTPUT), True)
        assert view.frame["toast"]["style"] == "success" and view.frame["depth"] == 0

    with View(helper, bundle, capabilities=CAPS, preferences={"autopaste": True}) as view:
        submit(view, "Format", INPUT)
        assert not view.frame.get("toast"), view.frame
        reply(view, awaiting(view, "paste", OUTPUT), False)
        assert view.frame["toast"]["title"] == "Could Not Paste JSON Lines" and view.frame["depth"] == 0
        submit(view, "View Result", INPUT)
        assert not view.frame.get("dataRequests")
        view.action("Paste")
        reply(view, awaiting(view, "paste", OUTPUT), True)
        assert view.frame["toast"]["title"] == "Pasted JSON Lines"

    without_paste = [capability for capability in CAPS if capability != "clipboard.paste"]
    with View(helper, bundle, capabilities=without_paste, preferences={"autopaste": True}) as view:
        submit(view, "Format", INPUT)
        assert not view.frame.get("dataRequests")
        assert view.frame["toast"]["title"] == "Could Not Paste JSON Lines"

    print("PASS JSON Lines: whole-array validation, exact tokens, preview/back, copy and paste with rejected and accepted receipts")


if __name__ == "__main__":
    verify(sys.argv[1], Path(sys.argv[2]).read_text())
