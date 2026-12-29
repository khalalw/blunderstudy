#!/usr/bin/env python3
"""Check a public Blunderstudy repository or install its missing GitHub safeguards."""
import argparse
import json
import re
import subprocess
import sys


ACTIONS = 15368  # GitHub Actions app on github.com
PR_CHECKS = ("Conventional Commits", "Source and Python tests", "macOS build, tests and coverage")
MAIN_CHECKS = (*PR_CHECKS, "macOS 15 Swift tests")
STARTER_ISSUES = {
    "Find Import games by typing PGN in the command palette": (
        "Open ⌘K and type `pgn`. The import command currently matches only its menu title. "
        "Add a fixed search alias in `App/CommandPalette.swift` so both `pgn` and `import pgn` find "
        "Import games. Keep the visible title and existing access checks. Never search game data.\n\n"
        "Cover both queries in `CommandPaletteTests` and run `swift test --filter CommandPaletteTests`."
    ),
    "Cover en passant in a completed PGN import test": (
        "Add an offline test in `Tests/TrainerCoreTests/PGNTests.swift`. Try the invented game "
        "`1. e4 a6 2. e5 d5 3. exd6 1-0`. Check that the last move is e5d6, the white pawn lands on d6, "
        "the black pawn leaves d5 and the original PGN bytes survive.\n\n"
        "Run `swift test --filter PGNTests`. No engine or account is needed."
    ),
    "Give new players a tiny offline import example": (
        "Add a copyable, invented, completed game to the import section of `docs/guide.md`. "
        "Use fictitious player names, a result and a short legal main line. Explain how to paste the "
        "PGN, choose a side and find the game without an account or engine.\n\n"
        "Try it in a disposable library and check that the final board and player side match. "
        "Keep the guide under 4,000 words."
    ),
}
RULESET = {
    "name": "Blunderstudy main",
    "target": "branch",
    "enforcement": "active",
    "bypass_actors": [],
    "conditions": {"ref_name": {"include": ["refs/heads/main"], "exclude": []}},
    "rules": [
        {"type": "deletion"},
        {"type": "non_fast_forward"},
        {"type": "pull_request", "parameters": {
            "allowed_merge_methods": ["squash"],
            "required_approving_review_count": 0,
            "dismiss_stale_reviews_on_push": False,
            "require_code_owner_review": False,
            "require_last_push_approval": False,
            "required_review_thread_resolution": False,
        }},
        {"type": "required_status_checks", "parameters": {
            "strict_required_status_checks_policy": True,
            "required_status_checks": [{"context": name, "integration_id": ACTIONS} for name in PR_CHECKS],
        }},
    ],
}


def api(path, method="GET", body=None):
    args = ["gh", "api", "--hostname", "github.com", "--method", method, path]
    if body is not None:
        args += ["--input", "-"]
    data = subprocess.check_output(args, input=json.dumps(body).encode() if body is not None else None)
    return json.loads(data) if data else None


def matches(actual, expected):
    # GitHub may add default fields and reorder arrays. Never ignore extra bypasses or exclusions.
    if isinstance(expected, dict):
        return isinstance(actual, dict) and all(matches(actual.get(k), v) for k, v in expected.items())
    if isinstance(expected, list):
        return (isinstance(actual, list) and len(actual) == len(expected)
                and all(any(matches(item, wanted) for item in actual) for wanted in expected))
    return actual == expected


def welcome(root, info, apply):
    # Only seed a small, newly opened project. Include closed issues to avoid reopening work.
    if not info["has_issues"]:
        raise ValueError("Enable Issues first.")
    issues = api(root + "/issues?state=all&per_page=100")
    if len(issues) >= 100:
        raise ValueError("Review existing issues manually before posting starter tasks.")
    if not info["has_discussions"]:
        print("Enable Discussions")
        if apply:
            subprocess.run(["gh", "repo", "edit", "https://github.com/" + info["full_name"],
                            "--enable-discussions"], check=True)
            if not api(root)["has_discussions"]:
                raise ValueError("Verify Discussions in GitHub Settings before posting starter tasks.")
    for title, body in STARTER_ISSUES.items():
        if any("pull_request" not in issue and (issue["title"] == title or issue.get("body") == body)
               for issue in issues):
            continue
        print(f"{title}\n{body}\n")
        if apply:
            api(root + "/issues", "POST", {"title": title, "body": body, "labels": ["good first issue"]})


def configure(repo, apply, community=False):
    if not re.fullmatch(r"[A-Za-z0-9-]+/[A-Za-z0-9_-][A-Za-z0-9._-]*", repo):
        raise ValueError("Specify a GitHub owner/repository.")
    root = "repos/" + repo
    info = api(root)
    if (info["full_name"].lower() != repo.lower() or info["visibility"] != "public"
            or info["default_branch"] != "main" or not info["permissions"].get("admin")):
        raise ValueError("Expected an exact public repository with main as default and admin access.")
    if not info["allow_squash_merge"] or info["allow_rebase_merge"] or info["allow_merge_commit"]:
        raise ValueError("Allow only squash merging in GitHub Settings → General → Pull Requests.")

    page = api(root + "/commits/main/check-runs?per_page=100")
    runs = page["check_runs"]
    if page["total_count"] != len(runs):
        raise ValueError("The main check list is incomplete. Review the checks manually.")
    for name in MAIN_CHECKS:
        results = [r["conclusion"] for r in runs
                   if r["name"] == name and (r.get("app") or {}).get("id") == ACTIONS]
        if results != ["success"]:
            raise ValueError(f"Expected one successful GitHub Actions check on main for {name}.")

    rules = root + "/rulesets"
    reporting = root + "/private-vulnerability-reporting"
    existing = api(rules + "?includes_parents=false&per_page=100")
    ids = [r["id"] for r in existing if r["name"] == RULESET["name"]]
    if len(existing) >= 100 or len(ids) > 1:
        raise ValueError("Review the repository rulesets manually before proceeding.")
    enabled = api(reporting)["enabled"]
    if not ids and apply:
        ids = [api(rules, "POST", RULESET)["id"]]
    if ids and not matches(api(f"{rules}/{ids[0]}"), RULESET):
        raise ValueError("The existing Blunderstudy main ruleset differs. Review it in GitHub Settings.")
    if not enabled and apply:
        api(reporting, "PUT")
        enabled = api(reporting)["enabled"]
    print("Main ruleset", "verified" if ids else "missing")
    print("Private vulnerability reporting", "enabled" if enabled else "disabled")
    ready = bool(ids and enabled)
    if community and (ready or not apply):
        welcome(root, info, apply)
    return ready


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("repository", metavar="OWNER/REPO")
    parser.add_argument("--apply", action="store_true", help="add missing safeguards after a green main run")
    parser.add_argument("--community", action="store_true",
                        help="preview Discussions and starter issues, or publish them with --apply")
    args = parser.parse_args()
    try:
        sys.exit(0 if configure(args.repository, args.apply, args.community) else 1)
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
