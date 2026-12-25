import json
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "ci-coverage.py"
FLOORS = runpy.run_path(str(SCRIPT))["FLOORS"]


class CoverageTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.output = self.root / "coverage.json"

    def run_report(self, app=(FLOORS["App"], 100), core=(FLOORS["Sources/TrainerCore"], 100),
                   rust=(FLOORS["ChessCore/src"], 100)):
        def write(report, counts):
            files = []
            for name, (covered, count) in counts.items():
                path = self.root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.touch()
                files.append({"filename": str(path), "summary": {"lines": {"covered": covered, "count": count}}})
            (self.root / report).write_text(json.dumps({"data": [{"files": files}]}))

        write("swift.json", {"App/View.swift": app, "Sources/TrainerCore/Game.swift": core,
                             "Tests/Checks.swift": (999, 999), ".build/Vendor.swift": (0, 999)})
        write("rust.json", {"ChessCore/src/lib.rs": rust})
        return subprocess.run([sys.executable, SCRIPT, "swift.json", "rust.json", self.output],
                              cwd=self.root, capture_output=True, text=True)

    def test_floors_exclude_dependencies_and_list_unmeasured_source(self):
        (self.root / "Sources/HistoryCleanup").mkdir(parents=True)
        (self.root / "Sources/HistoryCleanup/main.swift").touch()
        result = self.run_report()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn(str(self.root), result.stdout)
        report = json.loads(self.output.read_bytes())
        self.assertEqual(set(report), {"App/View.swift", "Sources/HistoryCleanup/main.swift",
                                       "Sources/TrainerCore/Game.swift", "ChessCore/src/lib.rs"})
        self.assertIsNone(report["Sources/HistoryCleanup/main.swift"])

    def test_partial_coverage_report_cannot_raise_the_rate_by_omitting_a_file(self):
        (self.root / "App").mkdir()
        (self.root / "App/Unused.swift").touch()
        result = self.run_report(app=(100, 100))
        self.assertEqual(result.returncode, 1)
        self.assertIn("App/Unused.swift", result.stdout)

    def test_failure_before_rounding_or_when_a_target_has_no_data(self):
        for options in [{"app": (1000 * FLOORS["App"] - 1, 100000)}, {"core": (0, 100)}, {"rust": (0, 0)}]:
            with self.subTest(options=options):
                result = self.run_report(**options)
                self.assertEqual(result.returncode, 1)
                self.assertIn("| Fail |", result.stdout)
                self.assertTrue(self.output.exists())
