import copy
import importlib.util
from pathlib import Path
import re
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("setup_repo", ROOT / "Scripts/configure-public-repo.py")
setup = importlib.util.module_from_spec(spec)
spec.loader.exec_module(setup)
REPO = "example/project"


@patch("builtins.print", lambda *args: None)
class PublicRepoTests(unittest.TestCase):
    def setUp(self):
        self.info = dict(full_name=REPO, visibility="public", default_branch="main",
                         permissions={"admin": True}, allow_squash_merge=True, allow_rebase_merge=False,
                         allow_merge_commit=False, has_issues=True, has_discussions=False)
        self.issues = []
        self.runs = [dict(name=name, app={"id": 15368}, conclusion="success") for name in setup.MAIN_CHECKS]
        self.rules = [{"name": "Unrelated", "id": 1}]
        self.saved = None
        self.reporting = False
        self.writes = []
        mock = patch.object(setup, "api", self.api)
        mock.start()
        self.addCleanup(mock.stop)
        edit = patch.object(setup.subprocess, "run", side_effect=self.enable_discussions)
        self.edit = edit.start()
        self.addCleanup(edit.stop)

    def enable_discussions(self, command, check):
        self.assertTrue(check)
        self.assertEqual(command, ["gh", "repo", "edit", "https://github.com/" + REPO, "--enable-discussions"])
        self.writes.append(("edit", REPO))
        self.info["has_discussions"] = True

    def api(self, path, method="GET", body=None):
        root = "repos/" + REPO
        if method == "GET":
            return {
                root: self.info,
                root + "/issues?state=all&per_page=100": list(self.issues),
                root + "/commits/main/check-runs?per_page=100": {
                    "check_runs": self.runs, "total_count": len(self.runs)
                },
                root + "/rulesets?includes_parents=false&per_page=100": self.rules,
                root + "/rulesets/2": self.saved,
                root + "/private-vulnerability-reporting": {"enabled": self.reporting},
            }[path]
        self.writes.append((method, path))
        if method == "POST" and path == root + "/issues":
            self.issues.append(body)
            return body
        if method == "POST" and path == root + "/rulesets":
            self.saved = copy.deepcopy(body)
            self.saved["rules"].reverse()
            self.saved.update(id=2)
            self.rules.append({"name": body["name"], "id": 2})
            return self.saved
        if method == "PUT" and path == root + "/private-vulnerability-reporting":
            self.reporting = True
            return None
        self.fail(f"Unexpected {method} {path}")

    def test_main_protection_matches_ci(self):
        jobs = []
        for filename in ("ci.yml", "commits.yml"):
            workflow = (ROOT / ".github/workflows" / filename).read_text()
            if filename == "ci.yml":
                main_only = ("    name: macOS 15 Swift tests\n"
                             "    if: github.event_name == 'push' && github.ref == 'refs/heads/main'\n")
                self.assertIn(main_only, workflow)
                workflow = workflow.replace(main_only, "", 1)
            self.assertNotRegex(workflow, r"(?m)^    if:")
            jobs.extend(re.findall(r"^    name: (.+)$", workflow, re.MULTILINE))
        self.assertCountEqual(setup.MAIN_CHECKS, [*jobs, "macOS 15 Swift tests"])
        spec = setup.RULESET
        self.assertEqual(spec["conditions"], {"ref_name": {"include": ["refs/heads/main"], "exclude": []}})
        self.assertEqual(spec["enforcement"], "active")
        self.assertEqual(spec["bypass_actors"], [])
        rules = {rule["type"]: rule.get("parameters") for rule in spec["rules"]}
        self.assertEqual(set(rules), {"deletion", "non_fast_forward", "pull_request", "required_status_checks"})
        self.assertEqual(rules["pull_request"]["required_approving_review_count"], 0)
        self.assertEqual(rules["pull_request"]["allowed_merge_methods"], ["squash"])
        checks = rules["required_status_checks"]
        self.assertTrue(checks["strict_required_status_checks_policy"])
        self.assertCountEqual(checks["required_status_checks"],
                              [{"context": name, "integration_id": 15368} for name in jobs])

    def test_inspect_then_apply_twice(self):
        self.assertFalse(setup.configure(REPO, False))
        self.assertEqual(self.writes, [])
        self.assertTrue(setup.configure(REPO, True))
        self.assertTrue(setup.configure(REPO, True))
        self.assertEqual(self.writes, [("POST", f"repos/{REPO}/rulesets"),
                                      ("PUT", f"repos/{REPO}/private-vulnerability-reporting")])

    def test_wrong_target_or_untrusted_checks_prevent_writes(self):
        for change in [dict(visibility="private"), dict(full_name="example/renamed"),
                       dict(default_branch="other"), dict(permissions={"admin": False}),
                       dict(allow_squash_merge=False), dict(allow_rebase_merge=True), dict(allow_merge_commit=True)]:
            with self.subTest(change=change), patch.dict(self.info, change), self.assertRaises(ValueError):
                setup.configure(REPO, True)
        for change in [dict(app=None), dict(app={"id": 1}), dict(conclusion="failure"), dict(conclusion=None)]:
            with self.subTest(change=change), patch.dict(self.runs[0], change), self.assertRaises(ValueError):
                setup.configure(REPO, True)
        for run in self.runs:
            with self.subTest(name=run["name"]), patch.dict(run, name="Other"), self.assertRaises(ValueError):
                setup.configure(REPO, True)
        self.assertEqual(self.writes, [])

    def test_community_needs_opt_in_and_does_not_duplicate_closed_issues(self):
        self.assertFalse(setup.configure(REPO, False, community=True))
        self.assertEqual(self.writes, [])
        self.assertTrue(setup.configure(REPO, True))
        self.assertEqual(self.issues, [])
        self.assertFalse(self.info["has_discussions"])
        self.writes.clear()
        title = next(iter(setup.STARTER_ISSUES))
        self.issues.append({"title": title, "state": "closed"})
        self.assertTrue(setup.configure(REPO, True, community=True))
        self.assertEqual(self.writes, [("edit", REPO)] + [("POST", f"repos/{REPO}/issues")] * 2)
        self.assertCountEqual([issue["title"] for issue in self.issues], setup.STARTER_ISSUES.keys())
        for issue in self.issues[1:]:
            self.assertEqual(issue["labels"], ["good first issue"])
        self.issues[-1]["title"] = "Renamed"
        self.writes.clear()
        self.assertTrue(setup.configure(REPO, True, community=True))
        self.assertEqual(self.writes, [])

    def test_no_community_changes_on_private_or_unverified_repos(self):
        for change in [dict(visibility="private"), dict(permissions={"admin": False})]:
            with patch.dict(self.info, change), self.assertRaises(ValueError):
                setup.configure(REPO, True, community=True)
        with patch.dict(self.runs[0], conclusion="failure"), self.assertRaises(ValueError):
            setup.configure(REPO, True, community=True)
        self.assertEqual(self.writes, [])

    def test_community_waits_for_verified_private_reporting(self):
        def delayed(path, method="GET", body=None):
            if method == "GET" and path.endswith("/private-vulnerability-reporting"):
                return {"enabled": False}
            return self.api(path, method, body)

        with patch.object(setup, "api", delayed):
            self.assertFalse(setup.configure(REPO, True, community=True))
        self.assertFalse(self.info["has_discussions"])
        self.assertEqual(self.issues, [])

    def test_no_starter_tasks_until_discussions_are_enabled(self):
        self.edit.side_effect = None
        with self.assertRaisesRegex(ValueError, "Verify Discussions"):
            setup.configure(REPO, True, community=True)
        self.assertEqual(self.issues, [])

    def test_existing_conflict_is_never_overwritten(self):
        self.assertTrue(setup.configure(REPO, True))
        self.writes.clear()
        self.saved["bypass_actors"].append({"actor_type": "RepositoryRole", "actor_id": 5})
        with self.assertRaises(ValueError):
            setup.configure(REPO, True)
        self.assertEqual(self.writes, [])
