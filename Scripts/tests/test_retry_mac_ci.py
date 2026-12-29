"""Exercise the retry decision with synthetic GitHub responses and no network access."""
import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("retry_mac", ROOT / "Scripts/retry-mac-ci.py")
ci = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ci)


class RetryMacTests(unittest.TestCase):
    def setUp(self):
        self.run_info = dict(id=42, run_attempt=1, path=".github/workflows/ci.yml", conclusion="failure",
                             head_branch="main", event="push", head_sha="a" * 40)
        self.mac = dict(id=101, run_attempt=1, status="completed", conclusion="cancelled",
                        name="macOS build, tests and coverage", labels=["macos-26"],
                        runner_id=0, runner_name="", steps=[])
        self.minimum = dict(self.mac, id=102, name="macOS 15 Swift tests", labels=["macos-15"])
        self.jobs = [dict(name="Source and Python tests", status="completed", conclusion="success"),
                     self.mac, self.minimum]
        self.annotations = [dict(annotation_level="failure", message=ci.ALLOCATION_FAILURE)]
        self.refs = [{"ref": "refs/heads/main", "object": {"sha": self.run_info["head_sha"]}}]
        self.responses = {
            "actions/runs/42": self.run_info,
            "actions/runs/42/jobs?filter=latest&per_page=100": dict(total_count=3, jobs=self.jobs),
            "check-runs/101/annotations": self.annotations,
            "check-runs/102/annotations": list(self.annotations),
            "git/matching-refs/heads/main": self.refs,
        }
        self.writes = []
        mock = patch.object(ci, "api", self.api)
        mock.start()
        self.addCleanup(mock.stop)

    def api(self, path, method="GET"):
        if method == "GET":
            return self.responses[path]
        self.writes.append((method, path))

    def test_both_unassigned_macs_retry_without_repeating_linux(self):
        self.assertTrue(ci.retry(self.run_info))
        self.assertEqual(self.writes, [("POST", "actions/runs/42/rerun-failed-jobs")])

    def test_only_one_job_retried_on_latest_main_or_merge_group(self):
        self.mac.update(conclusion="success")
        self.assertTrue(ci.retry(self.run_info))
        self.run_info.update(event="merge_group", head_branch="gh-readonly-queue/main/example")
        self.responses["git/matching-refs/heads/gh-readonly-queue/main/example"] = []
        self.assertFalse(ci.retry(self.run_info))
        self.refs[0]["ref"] = "refs/heads/gh-readonly-queue/main/example"
        self.responses["git/matching-refs/heads/gh-readonly-queue/main/example"] = self.refs
        self.assertTrue(ci.retry(self.run_info))
        self.assertEqual(self.writes, [("POST", "actions/jobs/102/rerun")] * 2)

    def test_retry_requires_an_open_pr_at_the_same_fork_and_commit(self):
        self.minimum.update(conclusion="skipped")
        self.run_info.update(event="pull_request", head_branch="topic/changes",
                             head_repository={"id": 21, "owner": {"login": "author"}})
        pulls = []
        self.responses["pulls?state=open&head=author%3Atopic%2Fchanges"] = pulls
        self.assertFalse(ci.retry(self.run_info))  # merged or closed
        head = dict(sha="b" * 40, repo={"id": 21})
        pulls.append(dict(head=head))
        self.assertFalse(ci.retry(self.run_info))
        head["sha"] = self.run_info["head_sha"]
        with patch.dict(head, repo={"id": 22}):
            self.assertFalse(ci.retry(self.run_info))
        self.assertTrue(ci.retry(self.run_info))
        self.assertEqual(self.writes, [("POST", "actions/jobs/101/rerun")])

    def test_never_retry_real_failures_or_unconfirmed_cancellations(self):
        with patch.dict(self.jobs[0], conclusion="failure"):
            self.assertFalse(ci.retry(self.run_info))
        for change in (dict(steps=[{"conclusion": "failure"}]), dict(runner_id=123),
                       dict(runner_name="assigned"), dict(conclusion="timed_out"),
                       dict(status="in_progress"), dict(labels=["ubuntu-24.04"]), dict(run_attempt=2)):
            with self.subTest(change=change), patch.dict(self.mac, change):
                self.assertFalse(ci.retry(self.run_info))
        for change in (dict(message="The operation was canceled."), dict(annotation_level="notice")):
            with patch.dict(self.annotations[0], change):
                self.assertFalse(ci.retry(self.run_info))
        self.annotations.clear()
        self.assertFalse(ci.retry(self.run_info))
        self.assertEqual(self.writes, [])

    def test_ignore_ineligible_or_superseded_runs(self):
        for change in (dict(path=".github/workflows/other.yml"), dict(conclusion="cancelled"),
                       dict(conclusion="success")):
            with patch.dict(self.run_info, change):
                self.assertFalse(ci.retry(self.run_info))
        with patch.dict(self.responses["actions/runs/42/jobs?filter=latest&per_page=100"], total_count=4):
            self.assertFalse(ci.retry(self.run_info))
        with patch.dict(self.refs[0], object={"sha": "b" * 40}):
            self.assertFalse(ci.retry(self.run_info))
        with patch.dict(self.responses, {"actions/runs/42": dict(self.run_info, run_attempt=2)}):
            self.assertFalse(ci.retry(self.run_info))
        self.assertEqual(self.writes, [])

    def test_attempt_limits_include_the_initial_run(self):
        self.run_info["head_repository"] = {"id": 21, "owner": {"login": "author"}}
        self.responses["pulls?state=open&head=author%3Amain"] = [
            dict(head=dict(sha=self.run_info["head_sha"], repo={"id": 21}))
        ]
        queue = "gh-readonly-queue/main/example"
        self.responses["git/matching-refs/heads/" + queue] = [
            dict(ref="refs/heads/" + queue, object={"sha": self.run_info["head_sha"]})
        ]
        for event, branch, limit in (
            ("push", "main", 20),
            ("pull_request", "main", 10),  # A fork's main branch is still a PR.
            ("merge_group", queue, 10),
        ):
            with self.subTest(event=event):
                self.writes.clear()
                self.run_info.update(event=event, head_branch=branch)
                self.minimum.update(conclusion="success" if event == "push" else "skipped")
                for attempt in range(1, limit + 2):
                    self.run_info.update(run_attempt=attempt)
                    self.mac.update(run_attempt=attempt)
                    self.assertEqual(ci.retry(self.run_info), attempt < limit)
                self.assertEqual(self.writes, [("POST", "actions/jobs/101/rerun")] * (limit - 1))

    def test_merged_pr_cancels_only_the_two_pr_groups(self):
        workflows = ROOT / ".github/workflows"
        cancel = (workflows / "cancel-merged-pr.yml").read_text()
        self.assertIn("pull_request:\n    types: [closed]", cancel)
        self.assertIn("if: github.event.pull_request.merged == true", cancel)
        self.assertIn("permissions: {}", cancel)
        self.assertIn("workflow: [CI, Commits]", cancel)
        self.assertIn("group: ${{ matrix.workflow }}-pull_request-${{ github.event.number }}", cancel)
        self.assertIn("cancel-in-progress: true", cancel)
        for filename, name in (("ci.yml", "CI"), ("commits.yml", "Commits")):
            workflow = (workflows / filename).read_text()
            self.assertEqual(workflow.splitlines()[0], "name: " + name)
            self.assertIn("group: ${{ github.workflow }}-${{ github.event_name }}-"
                          "${{ github.event.pull_request.number || github.run_id }}", workflow)
