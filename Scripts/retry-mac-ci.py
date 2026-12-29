#!/usr/bin/env python3
"""Retry CI only when GitHub could not allocate a hosted Mac."""
import json
import os
import subprocess
from urllib.parse import quote, urlencode


MACS = {"macOS 15 Swift tests": "macos-15", "macOS build, tests and coverage": "macos-26"}
ALLOCATION_FAILURE = "The job was not acquired by Runner of type hosted even after multiple attempts"


def api(path, method="GET"):
    data = subprocess.check_output(["gh", "api", "--method", method,
                                    f"repos/{os.environ['GITHUB_REPOSITORY']}/{path}"])
    return json.loads(data) if data else None


def current_head(run):
    branch, sha = run["head_branch"], run["head_sha"]
    if run["event"] == "pull_request":
        # GitHub may omit pull_requests for forks and merged branches.
        repo = run["head_repository"]
        if not repo:
            return False
        query = urlencode({"state": "open", "head": f"{repo['owner']['login']}:{branch}"})
        return any(pr["head"]["sha"] == sha and (pr["head"]["repo"] or {}).get("id") == repo["id"]
                   for pr in api("pulls?" + query))
    if run["event"] == "merge_group" or (run["event"] == "push" and branch == "main"):
        refs = api("git/matching-refs/heads/" + quote(branch))
        return any(r["ref"] == "refs/heads/" + branch and r["object"]["sha"] == sha for r in refs)
    return False


def unassigned_mac(job, attempt):
    if (job["name"] not in MACS or job["labels"] != [MACS[job["name"]]]
            or job["run_attempt"] != attempt or job["conclusion"] not in ("cancelled", "failure")
            or job["runner_id"] != 0 or job["runner_name"] or job["steps"] != []):
        return False
    annotations = api(f"check-runs/{job['id']}/annotations")
    return any(a["annotation_level"] == "failure" and a["message"] == ALLOCATION_FAILURE
               for a in annotations)


def retry(run):
    attempt = run["run_attempt"]
    main_push = run["event"] == "push" and run["head_branch"] == "main"
    max_attempts = 20 if main_push else 10
    if run["conclusion"] != "failure" or attempt >= max_attempts:
        return False

    path = f"actions/runs/{run['id']}"
    page = api(path + "/jobs?filter=latest&per_page=100")
    jobs = page["jobs"]
    if page["total_count"] != len(jobs) or any(j["status"] != "completed" for j in jobs):
        return False
    failed = [j for j in jobs if j["conclusion"] not in ("success", "skipped")]
    if not failed or not all(unassigned_mac(j, attempt) for j in failed):
        return False

    # Ignore delayed deliveries and manual reruns that superseded this attempt.
    latest = api(path)
    if (latest["path"] != ".github/workflows/ci.yml" or latest["run_attempt"] != attempt
            or latest["conclusion"] != "failure" or not current_head(latest)):
        return False
    if len(failed) == 1:
        api(f"actions/jobs/{failed[0]['id']}/rerun", "POST")
    else:
        api(path + "/rerun-failed-jobs", "POST")
    return True


if __name__ == "__main__":
    with open(os.environ["GITHUB_EVENT_PATH"]) as event:
        run = json.load(event)["workflow_run"]
    print("Requested a Mac retry." if retry(run) else "No Mac retry needed.")
