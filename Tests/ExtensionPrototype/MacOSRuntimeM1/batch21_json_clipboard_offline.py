"""Verify the pinned JSON clipboard command with simulated native completions."""
import json
import os
from pathlib import Path
import sys

from batch19_offline import frame
from uuid_history_offline import launch


def check(helper, bundle, input_text, expected, *, preferences=None, denied=False, unavailable=False,
          selection=False, read_allowed=True):
    operation = "paste" if (preferences or {}).get("autopaste") else "copy"
    proc, owner = launch(helper, "--reviewed-no-view-desktop")
    try:
        with proc:
            source_grant = "desktop.selection.transform" if selection else "clipboard.text.read"
            grants = ["clipboard.write", "clipboard.paste"] + ([source_grant] if read_allowed else [])
            reply = frame(proc, dict(source=bundle, preferences=preferences or {}, toast=True,
                                     clipboard=False, closeWindow=True, desktopGrants=grants))
            if read_allowed:
                query = "transformSelection" if selection else "clipboardText"
                assert reply == {"id": 1, "method": "query", "payload": query}, reply
                value = input_text if selection else ({} if input_text is None else {"text": input_text})
                reply = frame(proc, None if unavailable else json.dumps(value))
            if expected is not None:
                assert reply["id"] == 2 and reply["method"] == "operation", reply
                assert json.loads(reply["payload"]) == {"kind": operation, "text": expected}, reply
                reply = frame(proc, None if denied else "{}")

            success = expected is not None and not denied
            effects = reply["result"]["effects"]
            toasts = [json.loads(effect["value"]) for effect in effects if effect["kind"] == "toast"]
            assert [effect["kind"] for effect in effects] == (["close", "toast"] if success else ["toast"]), effects
            assert [toast["style"] for toast in toasts] == (["SUCCESS"] if success else ["FAILURE"]), toasts
            assert proc.wait(timeout=5) == 0
    finally:
        os.close(owner)


if __name__ == "__main__":
    helper, path, *extra = sys.argv[1:]
    bundle = Path(path).read_text()
    check(helper, bundle, '{"x":1}', '{\n\t"x": 1\n}')
    check(helper, bundle, '{"中文":123456789012345678901}', '{\n  "中文": 123456789012345678901\n}', preferences={"indent": "2"})
    check(helper, bundle, json.dumps('{"x":1}'), '{\n    "x": 1\n}', preferences={"indent": "4", "autopaste": True})
    check(helper, bundle, '{"x":1}', '{\n        "x": 1\n}', preferences={"indent": "8", "autopaste": True}, denied=True)
    check(helper, bundle, '{"x":1}', '{\n\t"x": 1\n}', denied=True)
    check(helper, bundle, '{x:1}', None)
    check(helper, bundle, '{"x":1,}', None)
    check(helper, bundle, None, None)
    check(helper, bundle, None, None, unavailable=True)
    print("PASS JSON Clipboard: indentation, Unicode and large numbers, copy/paste receipts, invalid and unavailable input")

    if extra:
        selected = Path(extra[0]).read_text()
        check(helper, selected, '{"中文":123456789012345678901}', '{\n  "中文": 123456789012345678901\n}',
              preferences={"indent": "2"}, selection=True)
        check(helper, selected, '{"x":1}', '{\n\t"x": 1\n}', preferences={"autopaste": True}, selection=True)
        check(helper, selected, '{"x":1}', '{\n\t"x": 1\n}', preferences={"autopaste": True}, denied=True, selection=True)
        check(helper, selected, '{"x":1}', '{\n\t"x": 1\n}', denied=True, selection=True)
        check(helper, selected, '{x:1}', None, selection=True)
        check(helper, selected, None, None, selection=True, unavailable=True)
        check(helper, selected, None, None, selection=True, read_allowed=False)
        print("PASS JSON Selection: only selection access, copy/paste, changed-target denial and no fallback")
