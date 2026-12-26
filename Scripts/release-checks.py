#!/usr/bin/env python3
"""Require successful GitHub checks for the exact commit being released."""
import json
import re
import subprocess
import sys


ROOT = "repos/khalalw/blunderstudy"
ACTIONS = 15368
REQUIRED = {"Conventional Commits", "Source and Python tests", "macOS 15 Swift tests", "macOS build, tests and coverage"}
PAGINATE = ("--paginate", "--slurp")


def api(path, *options):
    # Keep gh diagnostics (including optional HTTP traces) out of release logs.
    data = subprocess.check_output(["gh", "api", "--hostname", "github.com", ROOT + path, *options],
                                   stderr=subprocess.DEVNULL)
    return json.loads(data)


def results(pages, key):
    if not pages or not all(isinstance(page[key], list) for page in pages):
        sys.exit("GitHub did not return a list of release checks.")
    items = [item for page in pages for item in page[key]]
    if (any(page["total_count"] != len(items) for page in pages)
            or len({item["id"] for item in items}) != len(items)):
        sys.exit("GitHub returned incomplete or inconsistent results. Retry the release checks.")
    return items


def check(sha):
    if not re.fullmatch("[0-9a-f]{40}", sha):
        sys.exit("Expected the full release commit SHA.")
    commit = "/commits/" + sha
    runs = api(commit + "/check-runs?filter=latest&per_page=100", *PAGINATE)
    missing = REQUIRED.copy()
    for run in results(runs, "check_runs"):
        if run["head_sha"] != sha or run["status"] != "completed" or run["conclusion"] != "success":
            sys.exit("Every GitHub check on the release commit must finish successfully.")
        if (run["app"] or {}).get("id") == ACTIONS:
            missing.discard(run["name"])
    if missing:
        sys.exit("Missing required GitHub Actions checks: " + ", ".join(sorted(missing)))

    # GitHub reports pending when there are no legacy status contexts.
    pages = api(commit + "/status?per_page=100", *PAGINATE)
    statuses = results(pages, "statuses")
    allowed = {"success"} if statuses else {"success", "pending"}
    if (any(page["sha"] != sha or page["state"] not in allowed for page in pages)
            or any(status["state"] != "success" for status in statuses)):
        sys.exit("Every GitHub commit status must be successful.")
    if api("/git/ref/heads/main")["object"]["sha"] != sha:
        sys.exit("The release commit does not match GitHub main.")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 Scripts/release-checks.py COMMIT_SHA")
    try:
        check(sys.argv[1])
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError, TypeError, AttributeError):
        sys.exit("Could not verify GitHub checks. Check gh authentication and repository access.")
