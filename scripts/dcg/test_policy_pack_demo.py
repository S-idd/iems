#!/usr/bin/env python3
import tempfile
from pathlib import Path
import unittest

import policy_pack_demo as demo


class PolicyPackDemoTests(unittest.TestCase):
    def test_classifies_verified_outcomes(self):
        rows = {
            "baseline": (0, "Schema compatibility: PASS\nWarnings: [Enum value added: status.APPROVED]\nPersistence: RECORDED\n"),
            "strict": (1, "Schema compatibility: FAIL\nBreaking changes: [Enum value added: status.APPROVED]\nPersistence: RECORDED\n"),
            "relaxed": (0, "Schema compatibility: PASS\nPersistence: RECORDED\n"),
        }
        self.assertEqual(
            [demo.classify(name, code, output)["status"] for name, (code, output) in rows.items()],
            ["PASS", "FAIL", "PASS"],
        )

    def test_prepare_refuses_foreign_directory(self):
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaisesRegex(RuntimeError, "directly under"):
                demo.prepare(Path(directory) / "policy-pack-test")

    def test_prepare_refuses_wrong_name(self):
        with self.assertRaisesRegex(RuntimeError, "must start"):
            demo.prepare(demo.REHEARSALS / "wrong-name")


if __name__ == "__main__":
    unittest.main()
