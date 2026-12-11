"""Run pinned public Raycast examples in disposable Keylane helpers, not in the Store."""
import argparse
import base64
import hashlib
import importlib.util
import io
import json
import os
import re
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile

from uuid_history_offline import View, launch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
from extension_builder import archive_bytes

spec = importlib.util.spec_from_file_location("fixtures", ROOT / "scripts/verify-macos-run-m2.py")
fixtures = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fixtures)

# Only these exact, reviewed fixture inputs may be bundled. No package scripts.
SOURCE = {
    "package.json": "bbad9735036669643ac388a6c334ad6616e41ef3b02d425f11f8e7c6514d2571",
    "markdown.tsx": "e2942ea4175527b3b5a059ffca7ebbeda38817030b5c33f19919cae3851a34ea",
    "state.tsx": "cee2f2c247732a045f945a4d23f68eb681148fab02efa0afcacc513f29ffa8cb",
    "navigation.tsx": "5fdd93fb8d24275a7ebc386f18b69535683c3c869702393a3556081b2ba8c629",
    "javascript.js": "2de398ce5d023fd795c3f09cf31f02c18a0d422eb699f4c89cc730b2b1d8b3ae",
    "preferences.tsx": "5e63e73d7864d91722dd5d929cda0466b0de8296cd143146d3651b90ba069a81",
    "script.js": "5a466ee07ee34fb93f2f3153d444c05592246948c718ca6e60def02b3b0c4946",
    "app-picker.tsx": "19142a19b7b8020f0c5d8627879e49dd11a9f67c62b7d408863503396ffc6e0f",
    "typeahead-search.tsx": "b2cc79821275e4d967b1034d5ba2cabcc1e2040511b55fca47373cc189b10ab5",
    "static-list.tsx": "eeb18303f09ad1b86b44252460301e34ef0a74805567f05c5eea190f0b28b60d",
    "actions.tsx": "e75fabfaab69666e7ec3b418348b1669494d688ab4f9aaddf8cf6892d037792e",
    "notifications.tsx": "87685de4cd806ae1ddcfbd7d81c61019da92507cfe70754acaa99d0ce4e88d7d",
    "icons.tsx": "77e890f9a52d0dd33f423f8821360ed22932e4510f960053238cf0e949a2c63c",
    "form.tsx": "c9b613624fdb83db280a1e3fda3aee61803bce6a1ae8459ef7a535754961a2f5",
}
VIEW_NAMES = ("markdown", "state", "navigation", "preferences", "form", "app-picker", "static-list",
              "actions", "notifications", "icons", "typeahead-search")
EXPECTED = {
    "markdown", "javascript", "static-list", "state", "actions", "notifications", "form",
    "typeahead-search", "navigation", "script", "preferences", "icons", "app-picker", "oauth", "oauth-no-view",
}


def checked_file(directory, name):
    with (directory / name).open("rb") as stream:
        contents = stream.read(64 * 1024 + 1)
    if hashlib.sha256(contents).hexdigest() != SOURCE[name]:
        raise ValueError(f"Unexpected pinned API Examples source: {name}")
    return contents


def build(args, root):
    pinned = {name: checked_file(args.sources, name) for name in SOURCE}
    names = [command["name"] for command in json.loads(pinned["package.json"])["commands"]]
    if len(names) != len(EXPECTED) or set(names) != EXPECTED:
        raise ValueError("Pinned manifest and API Examples coverage inventory diverge")
    emit = root / "emit-adapter"
    products = args.products.resolve()
    subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "6", "-package-name", "Keylane",
                    "-module-cache-path", str(root / "module-cache"), "-I", str(products),
                    str(products / "KeylaneCore.o"), str(Path(__file__).with_name("APIExamplesAdapter.swift")),
                    "-lsqlite3", "-o", str(emit)], check=True, timeout=90)
    subprocess.run([str(emit), str(root), *VIEW_NAMES], check=True, timeout=10)
    with tarfile.open(fileobj=io.BytesIO(archive_bytes(args.compiler))) as archive:
        compiler = root / "esbuild"
        compiler.write_bytes(archive.extractfile("package/bin/esbuild").read())
        compiler.chmod(0o700)
    view = root / "view"
    fixtures.stage_react_fixture_packages(view, args.react)
    (view / "src").mkdir()
    for name, contents in pinned.items():
        target = view / "src" / name
        if name == "package.json":
            target = view / name
        elif name in ("javascript.js", "script.js"):
            target = root / "no-view" / name
        target.write_bytes(contents)
    # Fixture-only substitutes. These cannot read any files or send requests.
    fixtures_folder = view / "fixture"
    fixtures_folder.mkdir()
    (fixtures_folder / "fs.mjs").write_text("""
        export const readdirSync = path => {
          if (path !== "/fixture/Downloads") throw Error("Unexpected path");
          return ["older.txt", "newer"];
        };
        export const lstatSync = path => {
          if (!["/fixture/Downloads/older.txt", "/fixture/Downloads/newer"].includes(path)) throw Error("Unexpected file");
          const folder = path.endsWith("/newer");
          return { isDirectory: () => folder, mtime: new Date(folder ? 2000 : 1000) };
        };
    """)
    (fixtures_folder / "os.mjs").write_text('export const homedir = () => "/fixture";')
    (fixtures_folder / "path.mjs").write_text('export const resolve = (...parts) => parts.join("/");')
    (fixtures_folder / "timers.mjs").write_text("export const setTimeout = async () => {};")
    (fixtures_folder / "query.mjs").write_text("""
        export class URLSearchParams {
          entries = [];
          append(key, value) { this.entries.push([key, value]); }
          toString() {
            return this.entries.map(pair => pair.map(encodeURIComponent).join("=")).join("&");
          }
        }
    """)
    substitutes = {
        "static-list": ["--alias:fs=./fixture/fs.mjs", "--alias:os=./fixture/os.mjs", "--alias:path=./fixture/path.mjs"],
        "actions": ["--alias:os=./fixture/os.mjs", "--alias:path=./fixture/path.mjs"],
        "notifications": ["--alias:timers/promises=./fixture/timers.mjs"],
        "icons": ['--define:__dirname="/fixture"', '--define:__filename="/fixture/icons.tsx"'],
        "typeahead-search": ["--inject:./fixture/query.mjs"],
    }

    def bundle(folder, entry, name):
        output = root / (name + ".bundle.js")
        subprocess.run([str(compiler), entry, "--bundle", "--platform=neutral", "--format=iife",
                        "--global-name=__keylaneCommandExports", "--jsx=automatic", "--main-fields=module,main",
                        '--define:process.env.NODE_ENV="production"', "--legal-comments=inline", f"--outfile={output}", *substitutes.get(name, [])],
                       cwd=folder, capture_output=True, check=True, timeout=20)
        return output.read_text()
    return {name: bundle(view, name + "-entry.mjs", name) for name in VIEW_NAMES} | {
        name: bundle(root / "no-view", name + ".js", name) for name in ("javascript", "script")
    }


def check_views(helper, bundles):
    basic = ["view.render"]
    with View(helper, bundles["markdown"], capabilities=basic) as view:
        assert "# Markdown" in view.frame["markdown"]
        assert "**Bold**" in view.frame["markdown"] and not view.frame["actions"]
    with View(helper, bundles["state"], capabilities=basic) as view:
        assert view.frame["markdown"] == "0"
        view.action("Increment Counter")
        view.action("Increment Counter")
        assert view.frame["markdown"] == "2"
        view.action("Decrement Counter")
        assert view.frame["markdown"] == "1"
    with View(helper, bundles["navigation"], capabilities=basic) as view:
        root = view.frame["pageID"]
        view.action("Show Details")
        assert view.frame["depth"] == 1 and view.frame["navigationTitle"] == "Details"
        assert view.frame["markdown"] == "# Hello there"
        view.event("back")
        assert view.frame["depth"] == 0 and view.frame["pageID"] == root
        view.event("listSelect", view.rows[1]["id"])
        view.action("Open Detail with Hook")
        assert view.frame["markdown"] == "#Details" and view.frame["depth"] == 1
        view.action("Pop Back")
        assert view.frame["depth"] == 0 and view.frame["pageID"] == root
    with View(helper, bundles["form"], capabilities=[*basic, "feedback.toast"]) as view:
        fields = lambda: {field.get("id") for field in view.frame["form"]["fields"]}
        assert {"nameField", "birthDate", "password", "gender", "hobbies"} <= fields()
        assert "custom_gender" not in fields()
        view.send({"event": {"kind": "formEdit", "actionID": "gender", "values": {"gender": "custom"}}})
        assert "custom_gender" in fields()
        submit, = view.frame["actions"]
        view.send({"event": {"kind": "formSubmit", "actionID": submit["id"], "values": {"nameField": "Synthetic"}}})
        assert view.frame["toast"]["title"] == "Submitted form"
    print("PASS official Markdown, React state, navigation and form")


def check_preference_views(helper, bundles):
    basic = ["view.render"]
    with View(helper, bundles["preferences"], capabilities=[*basic, "preferences.read"],
              preferences={"name": "Fixture Name"}) as view:
        rows = {row["title"]: row.get("subtitle") for row in view.rows}
        assert rows.get("name") == "Fixture Name" and "(not defined)" in rows.values(), rows
    with View(helper, bundles["app-picker"], capabilities=[*basic, "preferences.read"],
              preferences={"openWithRequired": {"path": "/Applications/Fixture.app", "bundleId": "example.fixture"}}) as view:
        assert [row["title"] for row in view.rows] == ["Open https://raycast.com"]
        assert [action["title"] for action in view.frame["actions"]] == ['Open In "/Applications/Fixture.app"']
    print("PASS official preference and App Picker projection")


def check_javascript(helper, source):
    for granted in (True, False):
        proc, owner = launch(helper)
        try:
            with proc:
                output, _ = proc.communicate(input=json.dumps(dict(
                    source=source, preferences={}, toast=granted, clipboard=False,
                )), timeout=8)
                if not granted:
                    assert not output or not json.loads(output)["effects"]
                    continue
                assert proc.returncode == 0
                toast, = json.loads(output)["effects"]
                assert toast["kind"] == "toast"
                assert json.loads(toast["value"])["title"] == "Hello from JavaScript 👋"
        finally:
            os.close(owner)
    print("PASS official top-level JavaScript notification and denial")


def check_script(helper, source):
    proc, owner = launch(helper)
    try:
        with proc:
            output, _ = proc.communicate(input=json.dumps(dict(
                source=source, preferences={}, toast=True, clipboard=True,
            )), timeout=8)
            assert proc.returncode == 0
            copied, toast = json.loads(output)["effects"]
            assert copied["kind"] == "copy" and re.search(r"\d", copied["value"])
            assert toast["kind"] == "toast" and json.loads(toast["value"])["title"] == "Copied date to clipboard"
    finally:
        os.close(owner)
    print("PASS official no-view script, buffered copy and HUD feedback")


def check_fixture_views(helper, bundles):
    basic = ["view.render"]
    with View(helper, bundles["static-list"], capabilities=basic) as view:
        assert [row["title"] for row in view.rows] == ["newer", "older.txt"]
    with View(helper, bundles["icons"], capabilities=basic) as view:
        assert len(view.rows) == 10
        assert [row["title"] for row in view.rows if row["title"].startswith("Icon")] == [
            "Icon", "Icon with standard color", "Icon with custom color",
        ]
        plain, standard, custom = [row["icon"] for row in view.rows[:3]]
        assert plain["source"] == standard["source"] == custom["source"]
        assert [row["icon"].get("mask") for row in view.rows[4:6]] == ["circle", "roundedRectangle"]
        assert view.rows[6]["icon"]["darkSource"] == "avatar-dark.png"
    with View(helper, bundles["notifications"], capabilities=[*basic, "feedback.toast"]) as view:
        view.action("Show Success Toast")
        assert view.frame["toast"]["style"] == "success"
        view.action("Show Failure Toast with Message")
        assert view.frame["toast"]["style"] == "failure"
        assert view.frame["toast"]["message"] == "Message with additional information"
        view.action("Show Animated Toast")
        assert view.frame["toast"]["title"] == "Updated something"
    with View(helper, bundles["actions"], capabilities=[*basic, "clipboard.write", "feedback.toast", "ui.confirm"]) as view:
        view.action("Copy to Clipboard")
        request, = view.frame["dataRequests"]
        assert json.loads(request["url"]) == {"kind": "copy", "text": "Text copied to the clipboard"}
        view.event("data", data=dict(id=request["id"], error="denied"))
        view.action("Custom Action")
        assert view.frame["toast"]["title"] == "Performed custom action"
        assert not view.frame.get("dataRequests")
    print("PASS official list, icons, notifications and actions with fixture-only inputs")


def check_typeahead(helper, source):
    with View(helper, source, capabilities=["view.render"]) as view:
        assert not view.frame.get("dataRequests")
        view.send({"event": {"kind": "listQuery", "query": "not granted"}})
        assert not view.frame.get("dataRequests")
    with View(helper, source, capabilities=["view.render", "data.http.read"]) as view:
        old, = view.frame["dataRequests"]
        assert old["url"] == "https://api.npms.io/v2/search?q=%40raycast%2Fapi"
        view.send({"event": {"kind": "listQuery", "query": "latest + 中文"}})
        requests = view.frame["dataRequests"]
        assert any(request["kind"] == "cancel" and request["id"] == old["id"] for request in requests)
        latest, = (request for request in requests if request["kind"] == "fetch")
        assert latest["url"].endswith("?q=latest%20%2B%20%E4%B8%AD%E6%96%87")
        def reply(request, name):
            payload = dict(results=[{"package": {"name": name, "links": {"npm": "https://fixture.invalid/package"}}}])
            view.event("data", data=dict(id=request["id"], status=200, headers={}, url=request["url"],
                                         body=base64.b64encode(json.dumps(payload).encode()).decode()))
        reply(latest, "fresh")
        assert [row["title"] for row in view.rows] == ["fresh"]
        reply(old, "stale")
        assert [row["title"] for row in view.rows] == ["fresh"]
    print("PASS official typeahead with fixture query encoder and reply: cancel old lookup and discard stale data")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--products", type=Path, required=True)
    for flag in ("sources", "compiler", "react", "sealed-directory"):
        parser.add_argument("--" + flag, type=Path)
    args = parser.parse_args()
    helper = str(args.products.resolve() / "keylane-extension-run")
    if args.sealed_directory:
        if args.sources or args.compiler or args.react:
            parser.error("--sealed-directory is separate from source staging")
        names = ("markdown", "state", "navigation", "form", "javascript")
        bundles = {name: (args.sealed_directory / (name + ".js")).read_text() for name in names}
        check_views(helper, bundles)
        check_javascript(helper, bundles["javascript"])
        return
    if not (args.sources and args.compiler and args.react):
        parser.error("supply --sources, --compiler and --react, or --sealed-directory")
    with tempfile.TemporaryDirectory(prefix="keylane-api-examples-") as directory:
        bundles = build(args, Path(directory))
        check_views(helper, bundles)
        check_preference_views(helper, bundles)
        check_javascript(helper, bundles["javascript"])
        check_script(helper, bundles["script"])
        check_fixture_views(helper, bundles)
        check_typeahead(helper, bundles["typeahead-search"])


if __name__ == "__main__":
    main()
