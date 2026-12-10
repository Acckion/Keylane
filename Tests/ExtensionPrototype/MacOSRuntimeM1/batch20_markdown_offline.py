"""Verify the sealed Markdown fixture with simulated paste acknowledgements."""
import json
import os
from pathlib import Path
import sys

from batch19_offline import frame
from uuid_history_offline import launch


def check(helper, bundle, text, expected=None, *, denied=False, notice=None):
    proc, owner = launch(helper, "--reviewed-no-view-desktop")
    try:
        with proc:
            reply = frame(proc, dict(source=bundle, preferences={}, toast=True, clipboard=False,
                                     desktopGrants=["clipboard.text.read", "clipboard.paste"]))
            assert reply == dict(id=1, method="query", payload="clipboardText"), reply
            reply = frame(proc, json.dumps({"text": text} if text is not None else {}))
            if expected is not None:
                assert reply["id"] == 2 and reply["method"] == "operation", reply
                assert json.loads(reply["payload"]) == dict(kind="paste", text=expected), reply
                if denied:
                    proc.stdin.write("null\n")
                    proc.stdin.flush()
                    assert proc.stdout.readline() == "" and proc.wait(timeout=5) != 0
                    return
                reply = frame(proc, "{}")
            effects = [json.loads(effect["value"])["title"] for effect in reply["result"]["effects"]
                       if effect["kind"] == "toast"]
            assert effects == ([notice] if notice else []), effects
            assert proc.wait(timeout=5) == 0
    finally:
        os.close(owner)


if __name__ == "__main__":
    helper, path = sys.argv[1:]
    body = Path(path).read_text()
    check(helper, body, "**你好** [Keylane](https://example.invalid)", "你好 Keylane ")
    check(helper, body, "**abc**", "abc ", denied=True)
    check(helper, body, None, notice="❌ No text in clipboard")
    check(helper, body, "---", notice="No plain text to paste")
    print("PASS Markdown: plain-text paste, rejected receipt, empty clipboard and empty rendering")
