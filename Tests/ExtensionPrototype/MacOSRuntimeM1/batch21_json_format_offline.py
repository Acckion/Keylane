"""Run the sealed JSON value form with a disposable store and simulated clipboard."""
import json
from pathlib import Path
import sys
import tempfile

from uuid_history_offline import View, read_storage


def check_form(view, text, formatted):
    fields = view.frame["form"]["fields"]
    assert len(fields) == 2, fields
    assert fields[0]["id"] == "input" and fields[0]["value"] == text, fields
    assert fields[1]["kind"] == "description" and fields[1]["info"] == formatted, fields


def verify(helper, bundle):
    text = '中文 🚀 "quoted"\\path\nsecond\tline'
    formatted = json.dumps(text, ensure_ascii=False)
    with tempfile.TemporaryDirectory(prefix="keylane-json-value-") as directory:
        disk = Path(directory) / "installation-storage"
        with View(helper, bundle, "[]") as view:
            check_form(view, "", '""')
            view.send(dict(event=dict(kind="formEdit", actionID="input", values={"input": text})))
            check_form(view, text, formatted)
            assert view.write
            assert json.loads(read_storage(view.write)["json-format/format-to-json-value"]) == {"value": text}
            disk.write_text(view.write)
            assert not view.frame.get("dataRequests")
        with View(helper, bundle, disk.read_text()) as view:
            check_form(view, text, formatted)
            assert view.write is None
            view.action("Copy")
            request, = view.frame["dataRequests"]
            assert request["method"] == "operation" and json.loads(request["url"]) == {"kind": "copy", "text": formatted}
            view.event("data", data=dict(id=request["id"], error="denied"))
            assert view.frame["toast"]["style"] == "failure"
            view.action("Copy")
            request, = view.frame["dataRequests"]
            view.event("data", data=dict(id=request["id"], status=200, headers={}, url="desktop", body="e30="))
            assert not view.frame.get("dataRequests") and view.write is None
            check_form(view, text, formatted)
        with View(helper, bundle, "[]") as other_installation:
            check_form(other_installation, "", '""')
    print("PASS JSON value form: Unicode escaping, stored input, reopen, copy receipt and separate blank session")


if __name__ == "__main__":
    verify(sys.argv[1], Path(sys.argv[2]).read_text())
