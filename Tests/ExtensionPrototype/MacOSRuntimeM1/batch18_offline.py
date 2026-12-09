"""Run command bundles reopened from the batch-18 offline receipt fixture."""
import json
import os
from pathlib import Path
import re
import select
import sys

from uuid_history_offline import View, launch


def line(proc):
    assert select.select([proc.stdout], [], [], 7)[0], "missing helper response"
    return json.loads(proc.stdout.readline())


def dice(helper, directory):
    for name, result in [("toss-coin", r"Heads|Tails"), ("throw-dice", r"[1-6]")]:
        source = (directory / (name + ".js")).read_text()
        for allow in [True, False]:
            proc, owner = launch(helper, "--reviewed-no-view-feedback")
            try:
                with proc:
                    proc.stdin.write(json.dumps(dict(source=source, preferences={}, toast=True, clipboard=False,
                                                     shortTimers=True, liveToast=True)) + "\n")
                    proc.stdin.flush()
                    frame = line(proc)
                    first = json.loads(frame["toast"])
                    assert frame["id"] == 1 and first["operation"] == "show" and first["style"] == "ANIMATED"
                    if not allow:
                        proc.stdin.write("false\n")
                        proc.stdin.flush()
                        assert not proc.communicate(timeout=7)[0] and proc.returncode != 0
                        continue
                    for sequence in [2, 3]:
                        proc.stdin.write("true\n")
                        proc.stdin.flush()
                        frame = line(proc)
                        update = json.loads(frame["toast"])
                        assert frame["id"] == sequence and update["operation"] == "update" and update["style"] == "SUCCESS"
                    assert re.search(result, update["title"]), update
                    proc.stdin.write("true\n")
                    proc.stdin.flush()
                    assert line(proc) == {"result": {"effects": []}}
                    assert proc.wait(timeout=7) == 0
            finally:
                os.close(owner)
    print("PASS actual Dice & Coin bundles and negative acknowledgment")


def dates(helper, directory):
    source = (directory / "generate.js").read_text()
    caps = ["view.render", "clipboard.write", "preferences.read", "preferences.open"]
    preferences = dict(startDate="2025-01-01", endDate="2030-12-31", dateFormat="YYYY-MM-DD")
    with View(helper, source, capabilities=caps, preferences=preferences) as view:
        def displayed():
            value = re.search(r"^## (\d{4}-\d{2}-\d{2})$", view.frame["markdown"], re.M).group(1)
            assert "2025-01-01" <= value <= "2030-12-31"
            return value
        original = displayed()
        for _ in range(5):
            view.action("Generate New Date")
            if displayed() != original:
                break
        else:
            raise AssertionError("Refresh did not change the date")
        selected = displayed()
        view.action("Copy Date")
        request, = view.frame["dataRequests"]
        assert request["method"] == "operation"
        assert json.loads(request["url"]) == {"kind": "copy", "text": selected}
        view.event("data", data=dict(id=request["id"], status=200, headers={}, url="desktop", body="e30="))
        assert not view.frame.get("dataRequests") and displayed() == selected
        view.action("Open Extension Preferences")
        effect, = view.frame["effects"]
        assert effect == {"kind": "openPreferences", "value": "extension"}, effect
    with View(helper, source, capabilities=caps, preferences=dict(preferences, startDate="invalid")) as view:
        assert "Invalid date format" in view.frame["markdown"] and not view.frame["actions"]
    print("PASS actual date bundle refresh, clipboard receipt, settings and invalid input")


if __name__ == "__main__":
    os.environ["TZ"] = "UTC"
    helper, slug, directory = sys.argv[1:]
    (dice if slug == "dice-and-coin" else dates)(helper, Path(directory))
