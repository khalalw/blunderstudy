"""Score two locked rubric-1 ballots. Output aggregates only."""
import argparse
from collections import Counter
import csv
import json
from pathlib import Path

import chess

from score import frozen, paired, report


DIMENSIONS = {
    "primary": {"material", "mate", "none", "unclear"},
    "material": {"avoidable", "absent", "unclear"},
    "outcome": {"worse", "same", "unknown", "inapplicable"},
    "challenging": {"yes", "no"},
}


def read_ballot(path):
    with path.open(newline="") as stream:
        rows = list(csv.DictReader(stream))
    for row in rows:
        if any(row.get(key) not in allowed for key, allowed in DIMENSIONS.items()):
            raise ValueError("missing or invalid rubric dimension")
        if row["label"] == "positive" and (row["primary"] != "material" or row["material"] != "avoidable"
                                           or row["outcome"] == "inapplicable"):
            raise ValueError("positive vote lacks material evidence or its outcome dimension")
        if row["challenging"] == "yes" and row["label"] != "negative":
            raise ValueError("a challenging negative must have a negative vote")
    return {row["id"]: row for row in rows}


def dimensions(cases, first, second):
    if set(cases) != set(first) or set(cases) != set(second):
        raise ValueError("rubric ballots must cover the screened cases exactly")
    common = {key: Counter() for key in DIMENSIONS}
    matrix, positive_outcomes = Counter(), Counter()
    hard = 0
    for code, case in cases.items():
        a, b = first[code], second[code]
        matrix[a["label"] + "/" + b["label"]] += 1
        if case["prediction"] == "forced":
            continue
        for key in common:
            value = a[key] if a[key] == b[key] else "disagree"
            common[key][value] += 1
        if a["label"] == b["label"] == "positive" and a["target"] == b["target"]:
            positive_outcomes[a["outcome"] if a["outcome"] == b["outcome"] else "disagree"] += 1
        if a["label"] == b["label"] == "negative" and a["challenging"] == b["challenging"] == "yes":
            hard += 1
    return dict(voteMatrix=matrix, dimensionsExceptForced=common, agreedPositiveOutcomes=positive_outcomes,
                jointlyFlaggedChallengingNegatives=hard)


def changes(previous, current, first, second):
    """Count recoveries and regressions on agreed targets, without disclosing cases."""
    transitions, stops, prior_withholds = Counter(), Counter(), Counter()
    for key, new in current.items():
        old = previous[key]
        a, b = first[key], second[key]
        if a["label"] != "positive" or b["label"] != "positive" or a["target"] != b["target"]:
            continue
        if "forced" in (old["prediction"], new["prediction"]):
            continue
        target = chess.parse_square(a["target"])

        def status(case):
            if case["prediction"] != "positive":
                return case["prediction"]
            return "detected" if case["review"]["targets"] == [target] else "wrongTarget"

        before, after = status(old), status(new)
        transitions[before + " to " + after] += 1
        stop = new["review"].get("previewStop", after)
        if after != "detected":
            stops[stop] += 1
        if before == "withheld":
            prior_withholds[stop] += 1
    return dict(agreedPositiveTransitions=transitions, missedPositiveReasons=stops,
                previouslyWithheldPositives=prior_withholds)


def summarize(folder, reviewers, baseline=None):
    summary = report(folder, reviewers, None)
    cases = frozen(folder)
    ballots = [read_ballot(path) for path in reviewers]
    rubric = dimensions(cases, *ballots)
    # The historical field in score.py counts sampling strata, not reviewed difficulty.
    summary["counts"]["negativeInChallengeStrata"] = summary["counts"].pop("challengingNegatives")
    summary.update(rubric)
    if baseline:
        summary["comparison"] = paired(baseline, folder, match_preview=True)
        summary["comparison"].update(changes(frozen(baseline), cases, *ballots))
    timing = folder / "predictions" / "timing.json"
    if timing.exists():
        stats = json.loads(timing.read_bytes())
        if any(row["run"] != stats["run"] for row in cases.values()):
            raise ValueError("timing belongs to a different run")
        summary["screen"] = dict(workers=stats["workers"], elapsedSeconds=stats["elapsedSeconds"],
            quietTrials=sum(row["trials"] for row in cases.values()),
            defenseChecks=sum(row.get("defenseChecks", 0) for row in cases.values()),
            stops=Counter(row["review"]["previewStop"] for row in cases.values() if "previewStop" in row["review"]),
            exampleLessons=Counter(row["lesson"] for row in cases.values() if "lesson" in row))
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("split", type=Path)
    parser.add_argument("reviewers", type=Path, nargs=2)
    parser.add_argument("--compare", type=Path, help="previous screen on these same calibration cases")
    args = parser.parse_args()
    print(json.dumps(summarize(args.split, args.reviewers, args.compare), indent=2, sort_keys=True))
