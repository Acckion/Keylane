"""Run verified Change Case fixture bundles with simulated native replies."""
import json
import os
from pathlib import Path
import sys

from batch19_offline import frame
from uuid_history_offline import launch


def run(helper, source, defaults, prefer, operation, reads, expected, *, denied=False):
    proc, owner = launch(helper, "--reviewed-no-view-desktop")
    try:
        with proc:
            reply = frame(proc, dict(source=source, preferences=dict(defaults, source=prefer, action=operation),
                                     toast=True, clipboard=False, desktopGrants=[
                                         "clipboard.text.read", "desktop.selection.transform", "clipboard.write", "clipboard.paste",
                                     ]))
            for index, (kind, text) in enumerate(reads, 1):
                assert reply == dict(id=index, method="query", payload=kind), reply
                value = {"text": text} if kind == "clipboardText" else text
                reply = frame(proc, None if text is None else json.dumps(value))
            if expected is not None:
                assert reply["method"] == "operation" and reply["id"] == len(reads) + 1, reply
                value = json.loads(reply["payload"])
                assert value["kind"] == operation
                assert bool(value["text"]) if expected is True else value["text"] == expected, value
                if denied:
                    # Unhandled rejection terminates without a success frame.
                    proc.stdin.write("null\n")
                    proc.stdin.flush()
                    assert proc.stdout.readline() == "" and proc.wait(timeout=5) != 0
                    return
                reply = frame(proc, "{}")
            notices = [json.loads(effect["value"])["title"] for effect in reply["result"]["effects"]
                       if effect["kind"] == "toast"]
            assert any(title.startswith("Converted") for title in notices) == (expected is not None), notices
            assert proc.wait(timeout=5) == 0
    finally:
        os.close(owner)


def verify(helper, directory, manifest):
    defaults = {field["name"]: field["default"] for field in manifest["preferences"] if "default" in field}
    names = [command["name"] for command in manifest["commands"] if command["mode"] == "no-view"]
    assert len(names) == 21 and set(p.stem for p in directory.glob("*.js")) == set(names)
    for name in names:
        bundle = (directory / f"{name}.js").read_text()
        run(helper, bundle, defaults, "selected", "copy", [("transformSelection", "Hello mixed WORLD")], True)

    bundle = (directory / "convert-upper-case.js").read_text()
    run(helper, bundle, defaults, "clipboard", "paste", [("clipboardText", "Hi there")], "HI THERE")
    run(helper, bundle, defaults, "selected", "paste", [("transformSelection", None), ("clipboardText", "abc")], "ABC")
    run(helper, bundle, defaults, "clipboard", "copy", [("clipboardText", None), ("transformSelection", "abc")], "ABC")
    run(helper, bundle, defaults, "clipboard", "paste", [("clipboardText", "abc")], "ABC", denied=True)
    run(helper, bundle, defaults, "selected", "paste", [("transformSelection", None), ("clipboardText", None)], None)
    print("PASS Change Case: 21 fixed commands plus five source, paste, and failure checks")


if __name__ == "__main__":
    verify(sys.argv[1], Path(sys.argv[2]), json.loads(Path(sys.argv[3]).read_text()))
