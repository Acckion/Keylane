"""Run the fixed selection preview using synthetic selection and desktop replies."""
import base64
import json
from pathlib import Path
import sys

from batch21_json_lines_offline import awaiting, reply
from uuid_history_offline import View


CAPS = ["view.render", "clipboard.write", "desktop.selection.read", "preferences.read"]


def read_request(view):
    view.action("Read Selection")
    request, = view.frame["dataRequests"]
    assert request["method"] == "selectedText" and not request.get("url"), request
    return request["id"]


def selected_reply(view, request, text):
    body = base64.b64encode(json.dumps(text, ensure_ascii=False).encode()).decode()
    view.event("data", data={"id": request, "status": 200, "headers": {}, "url": "desktop", "body": body})


def verify(helper, bundle):
    with View(helper, bundle, capabilities=CAPS, preferences={"indent": "2"}) as view:
        assert not view.frame.get("dataRequests") and view.frame["depth"] == 0
        reply(view, read_request(view), False)
        assert view.frame["toast"]["title"] == "Could Not Read Selection"
        selected_reply(view, read_request(view), "{x:1}")
        assert view.frame["toast"]["title"] == "Selection Does Not Contain Valid JSON"
        assert view.frame["depth"] == 0 and not view.frame.get("dataRequests")
        formatted = '{\n  "中文": 123456789012345678901\n}'
        selected_reply(view, read_request(view), '{"中文":123456789012345678901}')
        assert view.frame["depth"] == 1 and view.frame["markdown"] == "```json\n" + formatted + "\n```"
        assert not view.frame.get("dataRequests")
        assert [action["title"] for action in view.frame["actions"]] == ["Copy to Clipboard"]
        view.action("Copy to Clipboard")
        reply(view, awaiting(view, "copy", formatted), False)
        assert view.frame["toast"]["title"] == "Could Not Copy JSON"
        view.action("Copy to Clipboard")
        reply(view, awaiting(view, "copy", formatted), True)
        assert view.frame["toast"]["title"] == "Copied JSON"
        view.event("back")
        assert view.frame["depth"] == 0 and not view.frame.get("dataRequests")

    without_read = [capability for capability in CAPS if capability != "desktop.selection.read"]
    with View(helper, bundle, capabilities=without_read, preferences={"indent": "tab"}) as view:
        view.action("Read Selection")
        assert not view.frame.get("dataRequests")
        assert view.frame["toast"]["title"] == "Could Not Read Selection"

    print("PASS JSON selection preview: no read on mount, explicit selection, denial, strict format, copy-only and back")


if __name__ == "__main__":
    verify(sys.argv[1], Path(sys.argv[2]).read_text())
