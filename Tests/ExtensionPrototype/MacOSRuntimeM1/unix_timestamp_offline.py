"""Run the three pinned Unix Timestamp bundles with a simulated clipboard."""
import json
import os
from pathlib import Path
import select
import sys
import time

from uuid_history_offline import View, launch


def verify(helper, bundles):
    read = lambda name: (bundles / (name + ".tsx.js")).read_text()
    current, decode, encode = map(read, ("current-timestamp", "timestamp-to-date", "date-to-timestamp"))
    prefs = dict(format="seconds", isUTC=True)
    for fmt, scale in [("seconds", 1), ("milliseconds", 1000)]:
        for allowed in [True, False]:
            proc, owner = launch(helper, "--reviewed-no-view-desktop")
            try:
                before = int(time.time() * scale)
                with proc:
                    proc.stdin.write(json.dumps(dict(source=current, arguments={},
                        preferences=dict(prefs, format=fmt), desktopGrants=["clipboard.write"],
                        clipboard=False, toast=True)) + "\n")
                    proc.stdin.flush()
                    assert select.select([proc.stdout], [], [], 8)[0]
                    frame = json.loads(proc.stdout.readline())
                    payload = json.loads(frame["payload"])
                    assert frame["id"] == 1 and frame["method"] == "operation" and payload["kind"] == "copy"
                    assert before <= int(payload["text"]) <= int(time.time() * scale)
                    out, _ = proc.communicate(input=json.dumps("{}" if allowed else None) + "\n", timeout=8)
            finally:
                os.close(owner)
            if allowed:
                assert proc.returncode == 0 and out
                data = json.loads(out)["result"]
                assert [effect["kind"] for effect in data["effects"]] == ["toast"]
            else:
                assert proc.returncode != 0 and not out

    def submit(view, values):
        action, = view.frame["actions"]
        assert action["title"] == "Convert" and action["submitsForm"]
        assert {field["id"] for field in view.frame["form"]["fields"]} == set(values)
        view.send(dict(event=dict(kind="formSubmit", actionID=action["id"], values=values)))

    view_caps = ["view.render", "preferences.read"]
    with View(helper, decode, capabilities=view_caps, preferences=prefs) as view:
        for value in ["1700000000", "1700000000000"]:
            submit(view, {"timestamp": value})
            notice = view.frame["toast"]
            assert notice["style"] == "success" and "Nov 14, 2023" in notice["title"] and "UTC" in notice["title"], notice
            assert not view.frame.get("dataRequests")
        for value in ["", "not-a-time", "-1", "99999999999999999"]:
            submit(view, {"timestamp": value})
            assert view.frame["toast"]["style"] == "failure" and not view.frame.get("dataRequests")
    with View(helper, decode, capabilities=view_caps, preferences=dict(prefs, isUTC=False)) as view:
        submit(view, {"timestamp": "0"})
        assert "Dec 31, 1969" in view.frame["toast"]["title"], view.frame["toast"]

    epoch = dict(year="1970", month="1", day="1", hours="0", minutes="0", seconds="1")
    for fmt, utc, expected in [("seconds", True, "1"), ("milliseconds", True, "1000"), ("seconds", False, "28801")]:
        with View(helper, encode, capabilities=view_caps + ["clipboard.write"], preferences=dict(format=fmt, isUTC=utc)) as view:
            submit(view, dict(epoch, hours="24"))
            assert view.frame["toast"]["style"] == "failure" and not view.frame.get("dataRequests")
            submit(view, epoch)
            request, = view.frame["dataRequests"]
            assert request["method"] == "operation" and json.loads(request["url"]) == {"kind": "copy", "text": expected}
            assert view.frame.get("toast", {}).get("style") != "success"
            view.event("data", data=dict(id=request["id"], status=200, headers={}, url="desktop", body="e30="))
            assert view.frame["toast"]["style"] == "success"
    with View(helper, encode, capabilities=view_caps + ["clipboard.write"], preferences=prefs) as view:
        submit(view, epoch)
        request, = view.frame["dataRequests"]
        assert view.frame.get("toast", {}).get("style") != "success"
        view.event("data", data=dict(id=request["id"], error="denied"))
        assert view.frame["toast"]["style"] == "failure"
    print("Unix Timestamp: three commands, seconds/milliseconds, UTC/local, invalid input and clipboard denial/acknowledgment passed")


if __name__ == "__main__":
    os.environ["TZ"] = "America/Los_Angeles"
    verify(sys.argv[1], Path(sys.argv[2]))
