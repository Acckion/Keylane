"""Run the first-party fixture against simulated native selection and paste receipts."""
import json
import os
from pathlib import Path
import sys

from batch19_offline import frame
from uuid_history_offline import launch


def verify(helper, bundle):
    for mode in ("confirmed", "changed", "unreadable", "ungranted"):
        proc, owner = launch(helper, "--reviewed-no-view-desktop")
        try:
            with proc:
                grants = ["clipboard.paste"]
                if mode != "ungranted":
                    grants.append("desktop.selection.transform")
                response = frame(proc, dict(source=bundle, preferences={}, toast=True, clipboard=False,
                                            desktopGrants=grants))
                if mode != "ungranted":
                    assert response == {"id": 1, "method": "query", "payload": "transformSelection"}, response
                    response = frame(proc, None if mode == "unreadable" else json.dumps("你好 ab"))
                if mode in ("confirmed", "changed"):
                    assert response["id"] == 2 and response["method"] == "operation", response
                    assert json.loads(response["payload"]) == {"kind": "paste", "text": "你好 AB"}, response
                    response = frame(proc, "{}" if mode == "confirmed" else None)
                notices = [json.loads(effect["value"]) for effect in response["result"]["effects"] if effect["kind"] == "toast"]
                assert len(notices) == 1 and notices[0]["title"] == (
                    "Replaced selection" if mode == "confirmed" else "No replacement"
                ), notices
                assert proc.wait(timeout=5) == 0
        finally:
            os.close(owner)
        print("PASS", mode)


if __name__ == "__main__":
    verify(sys.argv[1], Path(sys.argv[2]).read_text())
