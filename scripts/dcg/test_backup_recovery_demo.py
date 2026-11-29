import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import backup_recovery_demo as demo


class BackupRecoveryDemoTests(unittest.TestCase):
    def test_sqlite_backup_is_valid_and_independent(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "source.db"
            copied = Path(directory) / "backup.db"
            with sqlite3.connect(source) as connection:
                connection.execute("create table sample(value text)")
                connection.execute("insert into sample values ('kept')")
            demo.backup(source, copied)
            source.unlink()
            self.assertEqual(demo.integrity(copied), "ok")
            with sqlite3.connect(copied) as connection:
                self.assertEqual(connection.execute("select value from sample").fetchone()[0], "kept")

    def test_prepare_refuses_normal_data_or_foreign_parent(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(demo, "REHEARSALS", Path(directory) / "allowed"):
            with self.assertRaisesRegex(RuntimeError, "directly under"):
                demo.prepare(Path(directory) / "normal-data" / "backup-recovery-test")


if __name__ == "__main__":
    unittest.main()
