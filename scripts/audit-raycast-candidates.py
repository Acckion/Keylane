"""Read-only triage of local Raycast source. Results never grant Store admission."""
import argparse
import json
from pathlib import Path
import re

SDK = "@raycast/api"
ENTRY = re.compile(r"[A-Za-z0-9_-]+")
IMPORT = re.compile(r"""(?:\bfrom\s*|\bimport\s*|\b(?:require|import)\(\s*)["']([^"']+)["']""")
CUES = {
    "clipboard.read": r"\bClipboard\s*\.\s*(?:read|readText)\b",
    "clipboard.write": r"\bClipboard\s*\.\s*(?:copy|paste|clear)\b|\bAction\s*\.\s*(?:CopyToClipboard|Paste)\b",
    "selection.read": r"\bgetSelectedText\b",
    "timers": r"\b(?:setTimeout|setInterval)\b",
    "feedback": r"\b(?:showToast|showHUD|Toast)\b",
    "storage": r"\b(?:LocalStorage|useLocalStorage|useCachedState|Cache)\b",
    "network": r"\b(?:fetch|useFetch)\s*\(",
    "authentication": r"\b(?:OAuth|OAuthService)\b",
}


def read_text(root, path, limit=2_000_000):
    if path.is_symlink() or not path.resolve().is_relative_to(root) or not path.is_file():
        raise ValueError(f"Missing or unsafe file {path.name}")
    with path.open("rb") as handle:
        data = handle.read(limit + 1)
    if len(data) > limit:
        raise ValueError(f"Oversized {path.name}")
    return data.decode("utf-8")


def scan_entry(root, name):
    if not isinstance(name, str) or not ENTRY.fullmatch(name):
        return [], [], ["unsupported_entry_name"]
    src = root / "src"
    variants = (".ts", ".tsx", ".js", ".jsx")
    entry = [src / (name + ext) for ext in variants if (src / (name + ext)).is_file()]
    if len(entry) != 1:
        return [], [], ["missing_or_ambiguous_entry"]
    imports, cues, findings, visited = set(), set(), set(), set()
    while entry:
        path = entry.pop()
        if path in visited:
            continue
        if len(visited) == 128:
            findings.add("source_scan_limit")
            break
        visited.add(path)
        try:
            body = read_text(root, path, 512_000)
        except (OSError, ValueError):
            findings.add("source_unreadable")
            continue
        cues.update(k for k, pattern in CUES.items() if re.search(pattern, body))
        for spec in IMPORT.findall(body):
            if not spec.startswith("."):
                imports.add(spec)
                continue
            target = (path.parent / spec).resolve()
            if not target.is_relative_to(root):
                findings.add("local_import_outside_source")
                continue
            base = target.with_suffix("") if target.suffix in variants else target
            possibilities = {target} | {base.with_suffix(ext) for ext in variants} | {
                target / ("index" + ext) for ext in variants
            }
            matches = sorted(p for p in possibilities if p.is_file())
            if len(matches) == 1:
                entry.extend(matches)
            else:
                findings.add("local_import_unresolved")
    return sorted(imports), sorted(cues), sorted(findings)


def audit(root, sdk_versions):
    root = root.resolve()
    manifest = json.loads(read_text(root, root / "package.json"))
    findings = []
    try:
        lock = json.loads(read_text(root, root / "package-lock.json"))
        packages = lock.get("packages", {})
    except (OSError, ValueError):
        findings.append("missing_or_unreadable_npm_lock")
        packages = {}
    sdk = packages.get("node_modules/" + SDK, {}).get("version")
    declared = manifest.get("dependencies", {})
    if sdk is None:
        findings.append("sdk_not_locked")
    elif sdk not in sdk_versions:
        findings.append("sdk_not_qualified_by_supplied_list")
    for field in ("dependencies", "optionalDependencies", "peerDependencies"):
        if manifest.get(field, {}) != packages.get("", {}).get(field, {}):
            findings.append("root_lock_declaration_mismatch:" + field)
    dependencies = []
    for path, node in sorted(packages.items()):
        if not path or node.get("dev"):
            continue
        dependencies.append({"path": path, "version": node.get("version"), "os": node.get("os"),
                             "cpu": node.get("cpu"), "has_install_script": bool(node.get("hasInstallScript")),
                             "integrity_declared": bool(node.get("integrity")),
                             "registry_archive_declared": str(node.get("resolved", "")).startswith("https://registry.npmjs.org/")})
    commands = []
    for item in manifest.get("commands", []):
        name = item.get("name")
        mode = item.get("mode")
        imports, cues, notes = scan_entry(root, name)
        if mode not in ("no-view", "view", "menu-bar"):
            notes.append("unknown_mode")
        commands.append({"name": name, "mode": mode, "imports": imports, "capability_cues": cues, "findings": notes})
    return {"extension": manifest.get("name"), "sdk_version": sdk, "findings": findings,
            "declared_dependencies": declared, "locked_dependencies": dependencies, "commands": commands,
            "tools_declared": len(manifest.get("tools", []) or []), "evidence": "static_only", "admission": "not_evaluated"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directories", type=Path, nargs="+", help="Local extension directories from a known revision")
    parser.add_argument("--qualified-sdk", action="append", required=True,
                        help="Repeat for each version in the target Keylane build profile")
    parser.add_argument("--revision", required=True, help="Source revision recorded by the caller")
    args = parser.parse_args()
    reports = []
    for directory in args.directories:
        try:
            reports.append(audit(directory, set(args.qualified_sdk)))
        except (OSError, ValueError, AttributeError, TypeError) as exc:
            reports.append({"extension": directory.name, "error": str(exc), "evidence": "static_only",
                            "admission": "not_evaluated"})
    print(json.dumps({"source_revision": args.revision, "extensions": reports}, ensure_ascii=False, indent=2))
    return int(any("error" in report for report in reports))


if __name__ == "__main__":
    raise SystemExit(main())
