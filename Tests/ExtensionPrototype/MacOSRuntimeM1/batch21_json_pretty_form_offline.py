"""Exercise the shared formatted JSON view with synthetic host replies."""
import json
from pathlib import Path
import sys

from batch21_json_lines_offline import CAPS, awaiting, reply, submit
from uuid_history_offline import View


def verify(helper, bundle):
    source = '{"中文":123456789012345678901,"space":"a b","data":[true,null]}'
    formatted = '{\n    "中文": 123456789012345678901,\n    "space": "a b",\n    "data": [true, null]\n}'
    with View(helper, bundle, capabilities=CAPS, preferences={"autopaste": False, "indent": "4"}) as view:
        for invalid in ("", "{x:1}", '{"x":1,}'):
            submit(view, "Format", invalid)
            assert view.frame["toast"]["title"] == "Enter Valid JSON"
            assert not view.frame.get("dataRequests")
        oversized = "[" + ",".join("[0,0,0]" for _ in range(510)) + "]"
        assert len(oversized.encode()) <= 4096
        submit(view, "View Result", oversized)
        assert view.frame["toast"]["title"] == "Formatted Result Is Too Large"
        assert "form" in view.frame and not view.frame.get("dataRequests")

        view.send({"event": {"kind": "formEdit", "actionID": "input", "values": {"input": source}}})
        submit(view, "View Result", source)
        assert view.frame["markdown"] == "```json\n" + formatted + "\n```", view.frame
        assert not view.frame.get("dataRequests")
        view.action("Copy to Clipboard")
        reply(view, awaiting(view, "copy", formatted), False)
        assert view.frame["toast"]["title"] == "Could Not Copy JSON"
        view.action("Copy to Clipboard")
        reply(view, awaiting(view, "copy", formatted), True)
        assert view.frame["toast"]["title"] == "Copied JSON"
        view.event("back")
        assert view.frame["form"]["fields"][0]["value"] == source
        submit(view, "Format", json.dumps(source, ensure_ascii=False))
        reply(view, awaiting(view, "copy", formatted), True)
        assert view.frame["toast"]["title"] == "Copied JSON"

    with View(helper, bundle, capabilities=CAPS, preferences={"autopaste": True, "indent": "tab"}) as view:
        submit(view, "Format", '{"x":1}')
        request = awaiting(view, "paste", '{\n\t"x": 1\n}')
        assert not view.frame.get("toast")
        reply(view, request, False)
        assert view.frame["toast"]["title"] == "Could Not Paste JSON"
        submit(view, "Format", '{"x":1}')
        reply(view, awaiting(view, "paste", '{\n\t"x": 1\n}'), True)
        assert view.frame["toast"]["title"] == "Pasted JSON"

    print("PASS JSON format form: strict input, size bounds, Unicode and numbers, preview/back and copy/paste acknowledgment")


if __name__ == "__main__":
    verify(sys.argv[1], Path(sys.argv[2]).read_text())
