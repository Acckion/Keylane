"""Exercise the signed custom dice bundle without opening the real launcher."""
import json
import os
from pathlib import Path
import sys
import time

from batch18_offline import line
from uuid_history_offline import launch


def check(helper, source, minimum, maximum, *, invalid=False, denied=False):
    proc, owner = launch(helper, "--reviewed-no-view-feedback")
    try:
        with proc:
            started = time.monotonic()
            proc.stdin.write(json.dumps(dict(source=source, preferences={"min": minimum, "max": maximum},
                                            toast=True, clipboard=False, liveToast=True, shortTimers=True, commandMetadata=True)) + "\n")
            proc.stdin.flush()
            event = line(proc)
            toast = json.loads(event["toast"])
            assert event["id"] == 1 and toast["operation"] == "show"
            assert toast["style"] == ("FAILURE" if invalid else "ANIMATED")
            proc.stdin.write("false\n" if denied else "true\n")
            proc.stdin.flush()
            if denied:
                assert not proc.communicate(timeout=7)[0] and proc.returncode != 0
                return
            event = line(proc)
            if not invalid:
                assert event["id"] == 2
                update = json.loads(event["toast"])
                assert update["style"] == "ANIMATED"
                roll = int(update["title"].removeprefix("🎲 "))
                assert int(minimum) <= roll <= int(maximum)
                assert time.monotonic() - started >= 0.45
                proc.stdin.write("true\n")
                proc.stdin.flush()
                event = line(proc)
                assert event["id"] == 3 and json.loads(event["toast"])["style"] == "SUCCESS"
                proc.stdin.write("true\n")
                proc.stdin.flush()
                event = line(proc)
            payload, = event["result"]["effects"]
            assert payload["kind"] == "commandMetadata"
            assert json.loads(payload["value"])["subtitle"] == ("Dice & Coin" if invalid else f"Dice & Coin: {minimum} to {maximum}")
            assert proc.wait(timeout=7) == 0
    finally:
        os.close(owner)


if __name__ == "__main__":
    helper, path = sys.argv[1:]
    bundle = Path(path).read_text()
    check(helper, bundle, "-3", "-1")
    check(helper, bundle, "1", "6")
    check(helper, bundle, "1", "6", denied=True)
    for minimum, maximum in [("5", "5"), ("7", "2"), ("1.5", "9"), ("", "6"),
                             ("0x10", "20"), ("0", "9007199254740992"),
                             ("-9007199254740991", "9007199254740991")]:
        check(helper, bundle, minimum, maximum, invalid=True)
    print("PASS custom dice: integer range, negative inputs, live result and denial, invalid ranges and subtitle")
