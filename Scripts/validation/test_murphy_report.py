from contextlib import closing
import json
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest

import murphy_report


class MurphyReportTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / "cache #1.sqlite"

    def save(self, *records):
        with closing(sqlite3.connect(self.path)) as db, db:
            db.execute("PRAGMA application_id = 1297437233")
            db.execute("CREATE TABLE answers (key TEXT PRIMARY KEY, record BLOB NOT NULL)")
            db.executemany("INSERT INTO answers VALUES (?, ?)",
                           [(f"private-key-{i}", json.dumps(row).encode()) for i, row in enumerate(records)])

    def test_first_answer_deciles_and_separate_grades(self):
        base = dict(first=True, nodes=200_000, forecast=0.1, original="sound", miss=True, appGrade="miss",
                    firstMoveGrade="sound", source="private-field")
        self.save(base, dict(base, forecast=0.18, miss=False, appGrade="sound", firstMoveGrade=None),
                  dict(base, original="miss", firstMoveGrade="miss", miss=False),
                  dict(base, first=False), dict(base, original=None), dict(base, disputed=True))
        before = self.path.read_bytes()
        result = murphy_report.report(self.path)
        self.assertEqual(self.path.read_bytes(), before)
        self.assertNotIn("private", result)
        good, mistakes = result.split("Past mistakes")
        self.assertIn("[10%, 20%) 2 14.00% 1 50.00% 1/2 0/1", " ".join(good.split()))
        self.assertIn("[10%, 20%) 1 10.00% 0 0.00% 1/1 1/1", " ".join(mistakes.split()))

    def test_shallow_or_unversioned_labels_stay_out_of_the_report(self):
        old = dict(first=True, forecast=0.75, original="miss", miss=True, appGrade="miss")
        self.save(old, dict(old, nodes=5000), dict(old, nodes=200_000, miss=False))
        result = murphy_report.report(self.path)
        self.assertIn("200,000 nodes", result)
        self.assertIn("[70%, 80%) 1 75.00% 0 0.00% 1/1 0/0", " ".join(result.split()))

    def test_endpoints_and_empty_groups(self):
        first = dict(first=True, nodes=200_000, original="miss", miss=True)
        self.save(dict(first, forecast=0), dict(first, forecast=1), dict(first, forecast=0.9))
        result = murphy_report.report(self.path)
        self.assertIn("Good game moves\nNo first tries.", result)
        self.assertIn("[0%, 10%)", result)
        self.assertIn("[90%, 100%] 2 95.00% 2 100.00% 0/0", " ".join(result.split()))

    def test_missing_cache_and_invalid_data_fail_without_disclosure(self):
        command = [sys.executable, "-B", murphy_report.__file__, str(self.path)]
        for missing in (True, False):
            if not missing:
                self.save(dict(first=True, nodes=200_000, original="sound", forecast=2, miss=True))
            result = subprocess.run(command, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")
            self.assertNotIn(str(self.path), result.stderr)
            self.assertEqual(self.path.exists(), not missing)
