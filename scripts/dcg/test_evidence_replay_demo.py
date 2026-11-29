import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import evidence_replay_demo as demo


class EvidenceReplayDemoTests(unittest.TestCase):
    def test_replay_configuration_reads_secret_from_environment(self):
        with tempfile.TemporaryDirectory() as directory:
            project = Path(directory)
            build = project / "build.gradle"
            build.write_text("// original\n")
            demo.add_replay_configuration(project)
            text = build.read_text()
            self.assertIn("System.getenv('DCG_DEMO_AUTHORIZATION')", text)
            self.assertNotIn("Basic iems-demo", text)

    def test_prepare_refuses_foreign_parent(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(demo, "REHEARSALS", Path(directory) / "allowed"):
            with self.assertRaisesRegex(RuntimeError, "directly under"):
                demo.prepare(Path(directory) / "elsewhere" / "evidence-replay-test")


if __name__ == "__main__":
    unittest.main()
