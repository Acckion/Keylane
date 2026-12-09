import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
from safari_preview import AGENT, APPEX, EXTENSION, PROGRAM, service_layout


class SafariPreviewPackagingTests(unittest.TestCase):
    def test_launch_agent_is_on_demand_and_namespaces_both_roles(self):
        group, layout = service_layout("ABCDEF1234")
        self.assertEqual(group, "ABCDEF1234.org.keylane.safari")
        self.assertEqual(layout, {
            "Label": EXTENSION,
            "BundleProgram": PROGRAM,
            "MachServices": {group + ".relay": True, group + ".control": True},
        })
        self.assertTrue(APPEX.startswith("Contents/PlugIns/"))
        self.assertEqual(AGENT, layout["Label"] + ".plist")

    def test_team_must_be_a_fixed_apple_team_identifier(self):
        for invalid in ("", "-", "small", 'bad"team42', "ABCDEFGHIJK", "abcdef1234"):
            with self.subTest(invalid=invalid):
                with self.assertRaises(ValueError):
                    service_layout(invalid)
