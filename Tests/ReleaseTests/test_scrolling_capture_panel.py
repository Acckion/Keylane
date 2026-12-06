"""Native panel fixture: never orders a window, captures a screen, or posts input."""
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(sys.platform == 'darwin', 'AppKit requires macOS')
class ScrollingCapturePanelTests(unittest.TestCase):
    def test_controls_survive_deactivation_and_close_callback_is_once_only(self):
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            harness = directory / 'main.swift'
            harness.write_text('''import AppKit
_ = NSApplication.shared
let panel = ScrollingCapturePanel(rect: CGRect(x: 0, y: 0, width: 520, height: 100))
precondition(!panel.isVisible)
precondition(!panel.hidesOnDeactivate)
precondition(panel.styleMask.contains(.nonactivatingPanel))
precondition(panel.level == .floating)
precondition(panel.collectionBehavior.contains(.canJoinAllSpaces))
precondition(panel.collectionBehavior.contains(.fullScreenAuxiliary))
var closed = 0
panel.onClose = { closed += 1 }
panel.close()
precondition(closed == 1)
precondition(panel.onClose == nil)
panel.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: panel))
precondition(closed == 1)
precondition(!panel.isVisible)
''')
            executable = directory / 'panel-fixture'
            subprocess.run(['swiftc', str(ROOT / 'Sources/Keylane/ScrollingCapturePanel.swift'),
                            str(harness), '-o', str(executable)], check=True, capture_output=True, timeout=60)
            result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stderr)
