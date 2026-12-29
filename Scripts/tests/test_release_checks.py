import json
from pathlib import Path
import runpy
import subprocess
import unittest
from unittest.mock import patch


SCRIPTS = Path(__file__).resolve().parents[1]
POLICY = runpy.run_path(str(SCRIPTS / "configure-public-repo.py"))
SHA = "a" * 40


class ReleaseCheckTests(unittest.TestCase):
    def setUp(self):
        self.runs = [dict(id=i, name=name, app={"id": POLICY["ACTIONS"]}, head_sha=SHA,
                          status="completed", conclusion="success")
                     for i, name in enumerate(POLICY["MAIN_CHECKS"])]
        self.checks = [dict(total_count=len(self.runs), check_runs=self.runs)]
        self.statuses = [dict(sha=SHA, state="pending", total_count=0, statuses=[])]
        self.main = {"object": {"sha": SHA}}

    def verify(self, sha=SHA):
        script = str(SCRIPTS / "release-checks.py")
        with patch("sys.argv", [script, sha]), patch("subprocess.check_output", side_effect=self.api):
            runpy.run_path(script, run_name="__main__")

    def api(self, args, stderr):
        self.assertEqual(stderr, subprocess.DEVNULL)
        self.assertEqual(args[:4], ["gh", "api", "--hostname", "github.com"])
        root = "repos/khalalw/blunderstudy"
        if args[4:] == [root + "/git/ref/heads/main"]:
            return json.dumps(self.main)
        self.assertEqual(args[5:], ["--paginate", "--slurp"])
        prefix = root + "/commits/" + SHA
        if args[4] == prefix + "/check-runs?filter=latest&per_page=100":
            return json.dumps(self.checks)
        self.assertEqual(args[4], prefix + "/status?per_page=100")
        return json.dumps(self.statuses)

    def test_required_actions_with_no_legacy_statuses(self):
        self.verify()
        with patch.dict(self.statuses[0], state="failure"), self.assertRaisesRegex(SystemExit, "commit status"):
            self.verify()
        for run in self.runs:
            with self.subTest(name=run["name"]), patch.dict(run, name="Other"):
                with self.assertRaisesRegex(SystemExit, "Missing required"):
                    self.verify()
        for change in (dict(app=None), dict(app={"id": 1})):
            with patch.dict(self.runs[0], change), self.assertRaisesRegex(SystemExit, "Missing required"):
                self.verify()
        self.checks = [dict(total_count=0, check_runs=[])]
        with self.assertRaisesRegex(SystemExit, "Missing required"):
            self.verify()

    def test_every_check_must_pass_for_this_commit(self):
        extra = dict(self.runs[0], id=100, name="Additional check")
        self.checks = [dict(total_count=len(self.runs) + 1, check_runs=items) for items in (self.runs, [extra])]
        self.verify()
        for change in (dict(conclusion="failure"), dict(conclusion="skipped"), dict(conclusion=None),
                       dict(status="in_progress"), dict(head_sha="b" * 40), dict(id=0)):
            with self.subTest(change=change), patch.dict(extra, change), self.assertRaises(SystemExit):
                self.verify()
        self.checks.pop()
        with self.assertRaisesRegex(SystemExit, "incomplete"):
            self.verify()

    def test_commit_statuses_and_main_must_match(self):
        self.statuses = [dict(sha=SHA, state="success", total_count=2, statuses=[dict(id=i, state="success")])
                         for i in range(2)]
        self.verify()
        for change in (dict(state="failure"), dict(state="pending"), dict(sha="b" * 40),
                       dict(statuses=[dict(id=1, state="error")])):
            with patch.dict(self.statuses[1], change), self.assertRaisesRegex(SystemExit, "commit status"):
                self.verify()
        self.main["object"]["sha"] = "b" * 40
        with self.assertRaisesRegex(SystemExit, "GitHub main"):
            self.verify()

    def test_api_failure_or_invalid_response_blocks_release(self):
        for failure in (OSError(), subprocess.CalledProcessError(1, "gh", stderr="private")):
            with patch.object(self, "api", side_effect=failure), self.assertRaises(SystemExit) as error:
                self.verify()
            self.assertIn("Could not verify", str(error.exception))
            self.assertNotIn("private", str(error.exception))
        for checks in ([], [None], [{}], [dict(check_runs=None, total_count=0)]):
            self.checks = checks
            with self.assertRaises(SystemExit):
                self.verify()
        with self.assertRaisesRegex(SystemExit, "full release commit SHA"):
            self.verify("main")
