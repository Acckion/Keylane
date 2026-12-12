"""Offline prebuilt package -> local CLI -> BuildHelper -> JSC; never installs or applies effects."""
import base64
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import uuid

products, esbuild, archives = map(Path, sys.argv[1:])
cli = products / "keylane-extension"
runner = products / "keylane-extension-run"


def request(program, body, *options, expected=0):
    read, write = os.pipe()
    try:
        def inherit():
            os.dup2(read, 3)
            os.set_inheritable(3, True)

        result = subprocess.run([program, *options], input=json.dumps(body).encode() + b"\n",
                                capture_output=True, preexec_fn=inherit, close_fds=False,
                                env={"PATH": "/usr/bin:/bin"}, timeout=40)
        assert result.returncode == expected and not result.stderr, (program, result.returncode, result.stderr)
        if expected:
            assert not result.stdout
            return
        return json.loads(result.stdout)
    finally:
        os.close(read)
        os.close(write)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


with tempfile.TemporaryDirectory(dir="/private/tmp") as tmp:
    root = Path(tmp)
    builder = root / "keylane-extension-build"
    compiler = root / "esbuild"
    shutil.copy(products / builder.name, builder)
    shutil.copy(esbuild, compiler)
    recipe = dict(schema=1, policy="restricted-jsc-build-v1", target="darwin-arm64", compilerVersion="0.25.5",
                  compilerSHA256=digest(compiler), helperSHA256=digest(builder))
    source = root / "raycast-x/extensions/sample"
    inbox = root / "inbox"
    inbox.mkdir()
    library = source / "node_modules/fixture"
    library.mkdir(parents=True)
    (library / "index.js").write_text('module.exports = require("path").basename("/demo/PASS");')
    commands = [dict(name=name, title=name, mode=mode) for name, mode in
                [("display", "view"), ("status", "menu-bar"), ("quiet", "no-view")]]
    (source / "package.json").write_text(json.dumps(dict(author="demo", name="fixture", title="Offline", commands=commands)))
    for name, component, prop in [("display", "Detail", "markdown"), ("status", "MenuBarExtra", "title")]:
        export = "module.exports.default" if name == "display" else "module.exports"
        (source / (name + ".js")).write_text(
            'const React=require("react"), api=require("@raycast/api");'
            f'{export}=()=>React.createElement(api.{component}, {{{prop}:require("fixture")}});')
    (source / "quiet.js").write_text(
        'const {showToast}=require("@raycast/api"); module.exports.default=async()=>await showToast({title:require("fixture")});')
    result = json.loads(subprocess.check_output([cli, "import-raycast", root, inbox]))
    assert len(result) == 1 and result[0]["name"] == "fixture"
    plan = json.loads(subprocess.check_output([cli, "plan-prebuilt", inbox / "fixture", archives]))
    direct = root / "direct"
    direct.mkdir()
    subprocess.check_output([cli, "import-folder", source, direct])
    single = json.loads(subprocess.check_output([cli, "plan-prebuilt", direct / "fixture", archives]))
    assert single == plan, "direct and channel imports produced different build inputs"
    built = request(builder, dict(id=str(uuid.uuid4()), recipe=recipe, plan=plan))
    scripts = {entry["path"]: base64.b64decode(entry["body"]).decode() for entry in built["commands"]}
    for mode, name in [("view", "display"), ("menu-bar", "status")]:
        payload = dict(session=str(uuid.uuid4()), sequence=0, source=scripts["src/" + name + ".js"],
                       capabilities=[], mode=mode)
        frame = request(runner, payload, "--reviewed-view-session")
        snapshot = json.loads(frame["snapshot"])
        assert (snapshot["markdown"] if mode == "view" else snapshot["menu"]["title"]) == "PASS", snapshot
        assert not snapshot.get("effects") and not snapshot.get("dataRequests")
        print("PASS", mode)
    payload = dict(source=scripts["src/quiet.js"], preferences={}, toast=True, clipboard=False)
    reply = request(runner, payload)
    assert len(reply["effects"]) == 1 and reply["effects"][0]["kind"] == "toast" and "PASS" in reply["effects"][0]["value"]
    request(runner, dict(payload, toast=False), expected=71)
    print("PASS no-view, synthetic toast and missing grant")
