import tempfile
import unittest
from pathlib import Path
import sys
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gradle_gate_demo as demo


class GradleGateDemoTests(unittest.TestCase):
    def test_build_uses_official_plugin_and_disables_remote_reporting(self):
        text = demo.build_file()
        self.assertIn("contract-gradle-plugin:4.0.0-rc.1", text)
        self.assertIn("remoteReportingMode = 'DISABLED'", text)
        self.assertIn("contracts/v1.json", text)
        self.assertIn("contracts/v2.json", text)

    def test_prepare_refuses_non_rehearsal_parent(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(demo, "REHEARSALS", Path(directory) / "allowed"):
            with self.assertRaisesRegex(RuntimeError, "directly under"):
                demo.prepare(Path(directory) / "elsewhere" / "gradle-gate-test")

    def test_prepare_refuses_wrong_prefix(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(demo, "REHEARSALS", Path(directory)):
            with self.assertRaisesRegex(RuntimeError, "name must start"):
                demo.prepare(Path(directory) / "wrong")


if __name__ == "__main__":
    unittest.main()
