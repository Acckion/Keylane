"""Exercise exact staged bundles without launching Keylane or writing a pasteboard."""
import base64
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import uuid


def storage(entries):
    return json.dumps([[key.encode("utf-16-be").hex(), "s" + val.encode("utf-16-be").hex()]
                       for key, val in entries.items()], separators=(",", ":"))


def read_storage(encoded):
    return {bytes.fromhex(key).decode("utf-16-be"): bytes.fromhex(val[1:]).decode("utf-16-be")
            for key, val in json.loads(encoded)}


def launch(helper, *arguments, **kwargs):
    read_fd, write_fd = os.pipe()
    try:
        process = subprocess.Popen(
            ["/bin/sh", "-c", 'fd=$2; shift 2; exec "$0" "$@" 3<&"$fd"', helper, "ownership", str(read_fd), *arguments],
            pass_fds=(read_fd,), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            text=True, **kwargs,
        )
        return process, write_fd
    except BaseException:
        os.close(write_fd)
        raise
    finally:
        os.close(read_fd)


class View:
    def __init__(self, helper, bundle, snapshot=None, *, capabilities=None, preferences=None):
        self.process, self.owner = launch(helper, "--reviewed-view-session")
        self.session = str(uuid.uuid4())
        self.sequence = 0
        try:
            self.send(dict(source=bundle, mode="view", invocation={"type": "userInitiated"},
                           arguments={}, capabilities=capabilities or ["view.render", "clipboard.write", "storage.request"],
                           **({"storage": {"localStorage": snapshot}} if snapshot is not None else {}),
                           **({"preferencesJSON": json.dumps(preferences)} if preferences is not None else {})))
        except BaseException:
            self.process.kill()
            self.process.communicate()
            os.close(self.owner)
            raise

    def send(self, fields):
        self.process.stdin.write(json.dumps(dict(session=self.session, sequence=self.sequence, **fields)) + "\n")
        self.process.stdin.flush()
        ready, _, _ = select.select([self.process.stdout], [], [], 8)
        assert ready, "runner timed out"
        reply = json.loads(self.process.stdout.readline())
        assert reply["sequence"] == self.sequence and reply["session"].lower() == self.session
        self.sequence += 1
        self.frame = json.loads(reply["snapshot"])
        self.write = base64.b64decode(reply["localStorage"]).decode() if "localStorage" in reply else None

    @property
    def rows(self):
        return [row for section in self.frame["list"]["sections"] for row in section["rows"]]

    def event(self, kind, action_id=None, **fields):
        event = {"kind": kind}
        if action_id is not None:
            event["actionID"] = action_id
        self.send(dict(event=event, **fields))

    def action(self, title):
        def find(actions):
            for action in actions:
                if action.get("title") == title:
                    return action["id"]
                match = find(action.get("children", []))
                if match:
                    return match
            return None

        action_id = find(self.frame["actions"])
        assert action_id, title
        self.event("action", action_id)

    def __enter__(self):
        return self

    def __exit__(self, error, *_):
        try:
            if error:
                self.process.kill()
            self.process.communicate(timeout=8)
            if not error:
                assert self.process.returncode == 0
        finally:
            os.close(self.owner)


def verify(helper, generator, history):
    with tempfile.TemporaryDirectory(prefix="keylane-uuid-history-") as directory:
        disk = Path(directory) / "installation-storage"
        disk.write_text(storage({"unrelated": "keep"}))
        command, owner = launch(helper)
        try:
            with command:
                out, _ = command.communicate(input=json.dumps(dict(
                    source=generator, arguments={"name": "www.example.com", "numberOfUUIDsToGenerate": "2"},
                    preferences={"defaultAction": "copy", "uuidNamespace": "6ba7b810-9dad-11d1-80b4-00c04fd430c8"},
                    localStorageSnapshot=disk.read_text(), clipboard=True, toast=True,
                )), timeout=8)
                assert command.returncode == 0
        finally:
            os.close(owner)
        generated = json.loads(out)
        disk.write_bytes(base64.b64decode(generated["localStorage"]))
        identifier = "2ed6657d-e927-568b-95e1-2665a8aea6a2"
        assert [e["value"] for e in generated["effects"] if e["kind"] == "copy"] == [identifier + "\r\n" + identifier]
        expected = json.loads(read_storage(disk.read_text())["uuidHistory"])
        assert len(expected) == 2 and expected[0] == expected[1]
        with View(helper, history, disk.read_text()) as view:
            assert [(row["id"], row["title"]) for row in view.rows] == [("history-1", identifier), ("history-0", identifier)]
            assert view.write is None
            for label, text in [("Copy to Clipboard", identifier), ("Copy All UUIDs", identifier + "\r\n" + identifier)]:
                view.action(label)
                request, = view.frame["dataRequests"]
                assert request["method"] == "operation" and json.loads(request["url"]) == dict(kind="copy", text=text)
                assert view.write is None
                view.event("data", data=dict(id=request["id"], status=200, headers={}, url="desktop", body="e30="))
            view.action("Copy to Clipboard")
            denied, = view.frame["dataRequests"]
            view.event("data", data=dict(id=denied["id"], error="denied"))
            assert view.frame["toast"]["style"] == "failure" and view.write is None
            view.event("listSelect", "history-0")
            view.action("Delete Entry")
            assert [row["id"] for row in view.rows] == ["history-1"]
            assert read_storage(view.write) == dict(unrelated="keep", uuidHistory=json.dumps(expected[1:], separators=(",", ":")))
            disk.write_text(view.write)
            view.action("Clear History")
            assert view.frame["confirmation"]["destructive"] and view.write is None
            view.event("dismiss")
            assert view.frame.get("confirmation") is None and len(view.rows) == 1 and view.write is None
        with View(helper, history, disk.read_text()) as reopened:
            assert [row["title"] for row in reopened.rows] == [identifier]
            reopened.action("Clear History")
            assert reopened.write is None
            reopened.event("confirm")
            assert not reopened.rows and read_storage(reopened.write) == {"unrelated": "keep"}
            disk.write_text(reopened.write)
        with View(helper, history, disk.read_text()) as cleared:
            assert not cleared.rows and cleared.frame["list"]["empty"]["title"] == "No UUID History"
            assert cleared.write is None
        with View(helper, history, storage({"uuidHistory": "malformed"})) as malformed:
            assert malformed.frame["list"]["empty"]["title"] == "Could Not Read UUID History"
            assert not malformed.frame["actions"] and malformed.write is None
    print("UUID history: generator sharing, copy and denial, duplicate-safe deletion, cancel/confirm, restart and malformed input passed")


if __name__ == "__main__":
    runner, generation_bundle, history_bundle = sys.argv[1:]
    verify(runner, Path(generation_bundle).read_text(), Path(history_bundle).read_text())
