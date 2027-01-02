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

    def save(self, *records, table="answers2"):
        with closing(sqlite3.connect(self.path)) as db, db:
            db.execute("PRAGMA application_id = 1297437233")
            db.execute(f"CREATE TABLE {table} (key TEXT PRIMARY KEY, record BLOB NOT NULL)")
            db.executemany(f"INSERT INTO {table} VALUES (?, ?)",
                           [(f"private-key-{i}", json.dumps(row).encode()) for i, row in enumerate(records)])

    def test_only_assigned_sound_first_answers_count_and_old_trial_stays_separate(self):
        first = dict(first=True, nodes=200_000, forecast=0.6, original="sound", miss=True,
                     appGrade="sound", firstMoveGrade="miss", arm="murphy")
        self.save(first, dict(first, miss=False, firstMoveGrade=None),
                  dict(first, arm="random", miss=False, forecast=0.2, firstMoveGrade="sound"),
                  dict(first, arm=None), dict(first, arm="private-arm"), dict(first, original="miss"),
                  dict(first, original=None), dict(first, first=False), dict(first, disputed=True),
                  dict(first, nodes=5000))
        self.save(dict(first, forecast=0.8), table="answers")
        before = self.path.read_bytes()
        result = murphy_report.report(self.path)
        self.assertEqual(self.path.read_bytes(), before)
        self.assertNotIn("private", result)
        current, trial = result.split("Murphy 1 trial")
        comparison, bands = current.split("Murphy 2 forecast bands")
        self.assertIn("Murphy picks 1/2 50.00% 60.00% 1/1", " ".join(comparison.split()))
        self.assertIn("Random picks 0/1 0.00% 20.00% 0/1", " ".join(comparison.split()))
        self.assertIn("+50.00 percentage points", comparison)
        self.assertIn("[60%, 70%) 4 60.00% 3 75.00%", " ".join(bands.split()))
        self.assertNotIn("[80%, 90%)", bands)
        self.assertIn("[80%, 90%) 1 80.00% 1 100.00%", " ".join(trial.split()))
        self.assertNotIn("picks", trial)

    def test_no_random_arm_yet(self):
        first = dict(first=True, nodes=200_000, forecast=0.3, original="sound", miss=True)
        self.save(first, dict(first, arm="murphy"))
        result = murphy_report.report(self.path)
        self.assertIn("Murphy picks 1/1 100.00%", " ".join(result.split()))
        self.assertIn("Random picks No first tries.", " ".join(result.split()))
        self.assertNotIn("percentage points", result)
        self.assertNotIn("Murphy 1", result)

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
        self.save(old, dict(old, nodes=5000), dict(old, nodes=200_000, miss=False), table="answers")
        result = murphy_report.report(self.path)
        self.assertIn("Murphy 1 trial", result)
        self.assertNotIn("Murphy 2", result)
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
