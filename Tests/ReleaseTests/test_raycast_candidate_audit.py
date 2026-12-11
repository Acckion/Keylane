import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("candidate_audit", ROOT / "scripts/audit-raycast-candidates.py")
AUDIT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(AUDIT)


class CandidateAuditTests(unittest.TestCase):
    def fixture(self, root):
        dependencies = {"@raycast/api": "^1.104.25"}
        (root / "package.json").write_text(json.dumps({
            "name": "fixture", "dependencies": dependencies, "commands": [
                {"name": "convert", "mode": "no-view"},
                {"name": "browse", "mode": "view"},
            ],
        }))
        (root / "package-lock.json").write_text(json.dumps({"packages": {
            "": {"dependencies": dependencies},
            "node_modules/@raycast/api": {"version": "1.104.25"},
            "node_modules/dev-only": {"dev": True},
        }}))
        (root / "src").mkdir()
        (root / "src/convert.ts").write_text('import { transform } from "./shared.js"; transform();')
        (root / "src/shared.ts").write_text(
            'import { Clipboard } from "@raycast/api"; export const transform = () => Clipboard.readText();'
        )
        (root / "src/browse.tsx").write_text('import { Detail } from "@raycast/api";')

    def test_reports_transitive_source_cues_per_command(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            self.fixture(root)
            report = AUDIT.audit(root, {"1.104.25"})
            self.assertEqual(report["findings"], [])
            self.assertEqual(report["sdk_version"], "1.104.25")
            self.assertEqual([d["path"] for d in report["locked_dependencies"]], ["node_modules/@raycast/api"])
            self.assertEqual(report["commands"][0]["capability_cues"], ["clipboard.read"])
            self.assertEqual(report["commands"][1]["capability_cues"], [])
            self.assertEqual(report["admission"], "not_evaluated")

    def test_surfaces_source_and_sdk_blockers_without_granting_admission(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            self.fixture(root)
            (root / "src/convert.ts").write_text('import { transform } from "../../outside";')
            (root / "src/browse.tsx").unlink()
            report = AUDIT.audit(root, {"1.43.2"})
            self.assertIn("sdk_not_qualified_by_supplied_list", report["findings"])
            self.assertEqual(report["commands"][0]["findings"], ["local_import_outside_source"])
            self.assertEqual(report["commands"][1]["findings"], ["missing_or_ambiguous_entry"])
            self.assertEqual(report["evidence"], "static_only")
