"""Build the opt-in Safari preview, without registering or running it."""
from pathlib import Path
import plistlib
import re
import shutil
import subprocess

from extension_builder import team_for

HOST = "org.keylane.launcher"
EXTENSION = HOST + ".safari"
RELAY = HOST + ".safarirelay"
AGENT = EXTENSION + ".plist"
PROGRAM = "Contents/Helpers/keylane-safari-relay"
APPEX = "Contents/PlugIns/KeylaneSafari.appex"
WEB_FILES = ("background.js", "manifest.json", "popup.html", "popup.js")
SOURCES = (
    "MacOSReviewedBrowserSession.swift",
    "MacOSReviewedSafariConnection.swift",
    "MacOSReviewedSafariRelay.swift",
    "MacOSReviewedSafariNativeEndpoint.swift",
)


def service_layout(team):
    if not re.fullmatch(r"[A-Z0-9]{10}", team):
        raise ValueError("Safari preview requires an Apple signing team")
    group = f"{team}.org.keylane.safari"
    # An on-demand service, not a program launched on sign-in by this plist.
    return group, dict(Label=EXTENSION, BundleProgram=PROGRAM, MachServices={
        group + ".relay": True, group + ".control": True,
    })


def _write_plist(path, values):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(plistlib.dumps(values))


def _requirement(team, identifier):
    service_layout(team)
    return f'-R=anchor apple generic and identifier "{identifier}" and certificate leaf[subject.OU] = "{team}"'


def package_safari_preview(app, root, work, identity, architectures, version, metadata):
    if identity == "-" or architectures not in ("arm64", "x86_64"):
        raise ValueError("Safari preview requires a single-architecture Apple Development build")
    sources = [str(root / "Sources/KeylaneCore" / name) for name in SOURCES]
    web = root / "Extensions/KeylaneSafari"
    contents = app / "Contents"
    relay = app / PROGRAM
    relay.parent.mkdir(parents=True, exist_ok=True)
    swift = ["xcrun", "swiftc", "-parse-as-library", "-module-name", "KeylaneSafari",
             "-package-name", "Keylane", "-target", architectures + "-apple-macos26.0", "-O",
             "-module-cache-path", str(work / "safari-module-cache")]
    sign = ["codesign", "--force", "--sign", identity, "--options", "runtime", "--timestamp=none"]
    subprocess.run([*swift, *sources, str(web / "SafariRelayMain.swift"), "-o", str(relay)], check=True)
    subprocess.run([*sign, "--identifier", RELAY, str(relay)], check=True)
    team = team_for(relay)
    group, launchd = service_layout(team)
    entitlements = work / "safari-sandbox.plist"
    _write_plist(entitlements, {
        "com.apple.security.app-sandbox": True,
        "com.apple.security.application-groups": [group],
    })
    subprocess.run([*sign, "--identifier", RELAY, "--entitlements", str(entitlements), str(relay)], check=True)
    _write_plist(contents / "Library/LaunchAgents" / AGENT, launchd)

    extension = app / APPEX
    extension_contents = extension / "Contents"
    executable = extension_contents / "MacOS/KeylaneSafari"
    executable.parent.mkdir(parents=True)
    resources = extension_contents / "Resources"
    resources.mkdir()
    for name in WEB_FILES:
        shutil.copyfile(web / name, resources / name)
    _write_plist(extension_contents / "Info.plist", dict(
        CFBundleExecutable="KeylaneSafari", CFBundleIdentifier=EXTENSION, CFBundleName="Keylane Safari",
        CFBundleDisplayName="Keylane Safari", CFBundlePackageType="XPC!", CFBundleVersion=str(version["build"]),
        CFBundleShortVersionString=version["version"], LSMinimumSystemVersion="26.0",
        KeylaneSafariTeamIdentifier=team, NSExtension=dict(
            NSExtensionPointIdentifier="com.apple.Safari.web-extension",
            NSExtensionPrincipalClass="KeylaneSafariNativeHandler",
        ),
    ))
    subprocess.run([*swift, "-application-extension", *sources, "-framework", "Foundation",
                    "-Xlinker", "-e", "-Xlinker", "_NSExtensionMain", "-o", str(executable)], check=True)
    subprocess.run([*sign, "--identifier", EXTENSION, "--entitlements", str(entitlements), str(extension)], check=True)
    for component, identifier in ((relay, RELAY), (extension, EXTENSION)):
        subprocess.run(["codesign", "--verify", "--strict", _requirement(team, identifier), str(component)], check=True)
    metadata["KeylaneSafariPreview"] = True
    return group


def verify_safari_preview(app, root, metadata, architectures, *, distribution=False):
    if metadata.get("KeylaneSafariPreview") is not True:
        return set()
    if distribution:
        raise ValueError("Safari preview cannot be shipped in a distribution image")
    team = team_for(app)
    group, layout = service_layout(team)
    agent_path = "Contents/Library/LaunchAgents/" + AGENT
    extension = app / APPEX
    info_path = APPEX + "/Contents/Info.plist"
    executable = APPEX + "/Contents/MacOS/KeylaneSafari"
    extension_info = plistlib.loads((app / info_path).read_bytes())
    expected_info = {
        "CFBundleIdentifier": EXTENSION,
        "CFBundleExecutable": "KeylaneSafari",
        "CFBundleVersion": metadata["CFBundleVersion"],
        "CFBundleShortVersionString": metadata["CFBundleShortVersionString"],
        "LSMinimumSystemVersion": "26.0",
        "KeylaneSafariTeamIdentifier": team,
        "NSExtension": {
            "NSExtensionPointIdentifier": "com.apple.Safari.web-extension",
            "NSExtensionPrincipalClass": "KeylaneSafariNativeHandler",
        },
    }
    if any(extension_info.get(key) != value for key, value in expected_info.items()):
        raise ValueError("Safari extension metadata is inconsistent with the signed app")
    if plistlib.loads((app / agent_path).read_bytes()) != layout:
        raise ValueError("Unexpected Safari service registration")
    for component, identifier in ((app, HOST), (app / PROGRAM, RELAY), (extension, EXTENSION)):
        subprocess.run(["codesign", "--verify", "--strict", _requirement(team, identifier), str(component)], check=True)
        rights = subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", str(component)], stderr=subprocess.DEVNULL)
        entitlements = plistlib.loads(rights)
        if group not in entitlements.get("com.apple.security.application-groups", []):
            raise ValueError("Safari preview requires the signed shared group")
        if identifier != HOST and entitlements.get("com.apple.security.app-sandbox") is not True:
            raise ValueError("Safari helpers must be sandboxed")
    for path in (PROGRAM, executable):
        if subprocess.check_output(["lipo", "-archs", str(app / path)], text=True).strip() != architectures:
            raise ValueError("Safari helper architecture differs from Keylane")
    expected = {agent_path, PROGRAM, info_path, executable, APPEX + "/Contents/_CodeSignature/CodeResources"}
    for name in WEB_FILES:
        relative = APPEX + "/Contents/Resources/" + name
        if (app / relative).read_bytes() != (root / "Extensions/KeylaneSafari" / name).read_bytes():
            raise ValueError("Safari preview resource mismatch")
        expected.add(relative)
    return expected
