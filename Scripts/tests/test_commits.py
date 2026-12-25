"""Exercise the real checker and hook against disposable Git objects only."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
CHECKER = ROOT / "Scripts/check-commits.py"


class CommitChecks(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.repo = Path(temp.name)
        # In particular, never inherit GIT_DIR or the developer's hooks/signing setup.
        self.env = {"PATH": os.environ["PATH"], "HOME": str(self.repo), "GIT_CONFIG_NOSYSTEM": "1"}
        for role in ("AUTHOR", "COMMITTER"):
            self.env[f"GIT_{role}_NAME"] = "Test"
            self.env[f"GIT_{role}_EMAIL"] = "test@example.invalid"
        self.init_repo()

    def init_repo(self, algorithm="sha1"):
        self.git("init", "-q", "-b", "main", "--object-format=" + algorithm)
        self.tree = self.git("write-tree")

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo, env=self.env, text=True).strip()

    def revision(self, message, *parents):
        flags = [arg for parent in parents for arg in ("-p", parent)]
        return self.git("commit-tree", self.tree, *flags, "-m", message)

    def event(self, name, **payload):
        path = self.repo / "event.json"
        path.write_text(json.dumps(payload))
        env = dict(self.env, GITHUB_EVENT_PATH=str(path), GITHUB_EVENT_NAME=name)
        return subprocess.run([sys.executable, CHECKER], cwd=self.repo, env=env, text=True, capture_output=True)

    def test_push_checks_every_new_subject_including_merges_and_initial_history(self):
        base = self.revision("chore: start")
        bad = self.revision("invalid subject with synthetic marker")
        tip = self.revision("fix(core)!: handle cancellation\n\nBody text", bad)
        merge = self.revision("chore: merge changes", base, tip)
        for before, count in [(base, 3), ("0" * len(merge), 4)]:
            result = self.event("push", before=before, after=merge)
            self.assertEqual(result.returncode, 1)
            self.assertIn(f"Checked {count} commits", result.stdout)
            self.assertIn(bad[:12], result.stderr)
            self.assertNotIn("synthetic marker", result.stdout + result.stderr)
        result = self.event("push", before=bad, after=tip)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Checked 1 commit", result.stdout)

    def test_all_checks_sha256_history_and_rejects_a_shallow_checkout(self):
        self.repo = self.repo / "sha256"
        self.repo.mkdir()
        self.init_repo("sha256")
        base = self.revision("chore: start")
        tip = self.revision("fix: retry import", base)
        self.git("update-ref", "HEAD", tip)
        args = [sys.executable, CHECKER, "--all"]
        result = subprocess.run(args, cwd=self.repo, env=self.env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Checked 2 commits", result.stdout)
        (self.repo / ".git/shallow").write_text(tip + "\n")
        result = subprocess.run(args, cwd=self.repo, env=self.env, text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("full Git history", result.stderr)

    def test_pr_checks_the_title_and_head_range_independently(self):
        base = self.revision("chore: start")
        good = self.revision("feat(studies): preserve the first answer", base)
        bad = self.revision("missing type", good)
        for title, head, valid in [("test: local study", good, True),
                                    ("::error::synthetic marker", good, False),
                                    ("test: local study", bad, False)]:
            with self.subTest(head=head, title=title):
                result = self.event("pull_request", pull_request={
                    "title": title, "base": {"sha": base}, "head": {"sha": head}})
                self.assertEqual(result.returncode, 0 if valid else 1, result.stderr)
                self.assertNotIn("synthetic marker", result.stdout + result.stderr)

    def test_merge_queue_uses_the_supplied_group_range(self):
        base = self.revision("chore: start")
        one = self.revision("docs: review wording", base)
        two = self.revision("test(core): cover promotion", base)
        for title, valid in [("chore: merge work", True), ("Merge work", False)]:
            head = self.revision(title, one, two)
            result = self.event("merge_group", merge_group={"base_sha": base, "head_sha": head})
            self.assertEqual(result.returncode, 0 if valid else 1, result.stderr)
            self.assertIn("Checked 3 commits", result.stdout)

    def test_installed_hook_rejects_invalid_subjects(self):
        (self.repo / "Scripts").mkdir()
        shutil.copy(CHECKER, self.repo / "Scripts")
        shutil.copytree(ROOT / ".githooks", self.repo / ".githooks")
        self.git("config", "core.hooksPath", ".githooks")
        message = self.repo / "message.txt"
        for subject, valid in [("fix(sync)!: check data", True), ("Fix: title", False),
                               ("fix: ", False), ("fix(): title", False), ("update", False)]:
            with self.subTest(subject=subject):
                message.write_text(subject + "\n\nA body does not change the header.\n")
                result = subprocess.run(["git", "hook", "run", "commit-msg", "--", str(message)],
                                        cwd=self.repo, env=self.env, text=True, capture_output=True)
                self.assertEqual(result.returncode, 0 if valid else 1, result.stderr)
                if not valid:
                    self.assertIn("Conventional Commit", result.stderr)
