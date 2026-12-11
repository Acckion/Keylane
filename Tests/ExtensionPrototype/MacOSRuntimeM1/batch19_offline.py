"""Exercise the fixed Store command bundles with simulated desktop replies."""
import json
import os
from pathlib import Path
import sys

from batch18_offline import line
from uuid_history_offline import launch


def frame(proc, answer):
    proc.stdin.write(json.dumps(answer) + "\n")
    proc.stdin.flush()
    return line(proc)


def check(helper, bundle, text, output, *, args=None, denied=False):
    proc, owner = launch(helper, "--reviewed-no-view-desktop")
    try:
        with proc:
            request = frame(proc, dict(source=bundle, preferences={}, toast=True, clipboard=False,
                closeWindow=True, arguments=args or {}, desktopGrants=["clipboard.text.read", "clipboard.write"]))
            assert request == {"id": 1, "method": "query", "payload": "clipboardText"}, request
            request = frame(proc, json.dumps({"text": text} if text is not None else {}))
            if output is not None:
                assert request["id"] == 2 and request["method"] == "operation", request
                assert json.loads(request["payload"]) == {"kind": "copy", "text": output}, request
                request = frame(proc, None if denied else "{}")
            effects = request["result"]["effects"]
            assert all(effect["kind"] in ("close", "toast") for effect in effects), effects
            notices = [json.loads(effect["value"]) for effect in effects if effect["kind"] == "toast"]
            assert notices, effects
            expected = "FAILURE" if denied or output is None else "SUCCESS"
            assert notices[-1]["style"] == expected, notices
            assert proc.wait(timeout=5) == 0
    finally:
        os.close(owner)


def base64(helper, path):
    encode = (path / "encode.js").read_text()
    decode = (path / "decode.js").read_text()
    check(helper, encode, "你好", "5L2g5aW9")
    check(helper, decode, "5L2g5aW9", "你好")
    check(helper, decode, "$&&", None)
    check(helper, encode, None, None)
    check(helper, encode, "", None)
    check(helper, encode, "你好", "5L2g5aW9", denied=True)
    print("PASS Base64 Unicode round-trip, malformed and empty input, and rejected write")


def slugify(helper, path):
    command = (path / "slugify.js").read_text()
    check(helper, command, "Hello!", "hello!", args={"strict": "0"})
    check(helper, command, "Hello!", "hello", args={"strict": "1"})
    check(helper, command, "Hello!", "hello")
    print("PASS Slugify non-strict, strict and omitted parameter")


if __name__ == "__main__":
    helper, output = sys.argv[1:3]
    (slugify if sys.argv[3:] == ["slugify"] else base64)(helper, Path(output))
