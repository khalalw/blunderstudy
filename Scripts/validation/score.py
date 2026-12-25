"""Join frozen detector output to independent evidence. Never infer a missing vote."""
import argparse
import base64
from collections import Counter, defaultdict
import csv
import hashlib
import json
from pathlib import Path
import random

import chess
from packets import load


def digest(data):
    return base64.b64encode(hashlib.sha256(data).digest()).decode()


def frozen(folder):
    out = folder / "predictions"
    data = (out / "manifest.json").read_bytes()
    manifest = json.loads(data)
    run = digest(data)
    inputs = (folder / "cases.json").read_bytes()
    if manifest["cases"] != digest(inputs) or manifest["games"] != digest((folder / "games.pgn").read_bytes()):
        raise ValueError("inputs changed after screening")
    result = {}
    for i, case in enumerate(json.loads(inputs)):
        row = json.loads((out / ("%d.json" % i)).read_bytes())
        if row["run"] != run or case["id"] != row["id"] or row["id"] in result:
            raise ValueError("mismatched run, order or identity")
        if "detector" in manifest and str(row["review"]["detector"]) != manifest["detector"]:
            raise ValueError("mixed detector versions")
        result[row["id"]] = dict(row, game=case["game"], ply=case["ply"])
    return result


def paired(baseline, candidate, *, match_preview=False):
    """Show changes in screening, without treating the old detector as truth."""
    a, b = [json.loads((d / "predictions" / "manifest.json").read_bytes()) for d in (baseline, candidate)]
    for key in ("games", "cases", "engine", "executable", "nodes", "threads", "hashMB"):
        if a[key] != b[key]:
            raise ValueError("comparison requires identical inputs and Stockfish settings")
    # Exploratory screens may deliberately compare rechecks with automatic
    # runs. A paired rubric comparison must keep both conditions fixed.
    if match_preview and any(a.get(key) != b.get(key) for key in ("tables", "retry")):
        raise ValueError("comparison requires identical table coverage and recheck settings")
    first, second = frozen(baseline), frozen(candidate)
    counts = Counter()
    for code, earlier in first.items():
        later = second[code]
        if earlier["board"] != later["board"]:
            raise ValueError("comparison requires identical positions")
        counts[earlier["prediction"] + " to " + later["prediction"]] += 1
    return dict(baseline=a["detector"], candidate=b["detector"], transitions=counts)


def valid_vote(row, case):
    # A proof is required for positive votes. Legal witnesses alone do not
    # establish plausibility, compensation or sufficiency of a defense.
    label = row["label"]
    if label not in ("positive", "negative", "abstain") or not row["reason"].strip():
        raise ValueError("each vote needs a verdict or explicit abstention with a reason")
    if "prefix" in case and (row["initial_fen"] != chess.STARTING_FEN or row["prefix_uci"] != case["prefix"]):
        raise ValueError("review must use the exact screened history")
    board = chess.Board(row["initial_fen"])
    for token in row["prefix_uci"].split():
        move = board.parse_uci(token)
        if not move or board.is_game_over():
            raise ValueError("invalid prefix")
        board.push(move)
    if (len(board.move_stack) != case["ply"] or board.fen() != row["position"]
            or board != chess.Board(case["board"])):
        raise ValueError("reviewer board differs from screened board")
    if label != "positive":
        return label, None
    target = chess.parse_square(row["target"])
    if board.piece_type_at(target) not in (2, 3, 4, 5) or board.color_at(target) != board.turn:
        raise ValueError("vote needs a non-pawn target")
    if not board.move_stack or not board.is_attacked_by(not board.turn, target):
        raise ValueError("target must be under attack after an opponent move")
    previous = board.copy(stack=1)
    previous.pop()
    if previous.piece_at(target) != board.piece_at(target) or previous.is_attacked_by(previous.turn, target):
        raise ValueError("target must be newly attacked")
    neglect = board.parse_uci(row["neglect"])
    defense = board.parse_uci(row["defense"])
    if (not neglect or not defense or neglect == defense or neglect.from_square == target
            or board.is_capture(neglect) or neglect.promotion or board.gives_check(neglect)):
        raise ValueError("vote needs a quiet neglect and a different defense")
    threat = board.copy(stack=False)
    threat.push(chess.Move.null())
    board.push(neglect)
    if board.is_game_over():
        raise ValueError("game ends before the proposed refutation")
    capture = board.parse_uci(row["capture"])
    if not capture or not board.is_capture(capture) or capture.to_square != target or not threat.is_legal(capture):
        raise ValueError("refutation must capture the nominated target")
    return label, row["target"]


def votes(path, cases):
    result = {}
    with path.open(newline="") as stream:
        for row in csv.DictReader(stream):
            code = row["id"]
            if code not in cases or code in result:
                raise ValueError("foreign or duplicate vote")
            result[code] = valid_vote(row, cases[code])
    if set(result) != set(cases):
        raise ValueError("missing votes")
    return result


def ratio(n, d):
    return n / d if d else None


def agreement(first, second):
    a, b = Counter(x[0] for x in first.values()), Counter(x[0] for x in second.values())
    n = len(first)
    actual = sum(first[k][0] == second[k][0] for k in first) / n
    expected = sum(a[k] * b[k] for k in a) / (n * n)
    return {"raw": actual, "kappa": ratio(actual - expected, 1 - expected),
            "byLabel": {s: ratio(2 * sum(first[k][0] == second[k][0] == s for k in first), a[s] + b[s])
                        for s in ("positive", "negative", "abstain")}}


def adjudicate(first, second, decisions):
    conflicts = {k for k in first if first[k] != second[k]}
    if decisions is not None and set(decisions) != conflicts:
        raise ValueError("only disputed cases may be adjudicated, with one vote per dispute")
    return {k: first[k] if k not in conflicts else (decisions or {}).get(k, ("abstain", None)) for k in first}


def metrics(c):
    positives = c["TP"] + c["FN"] + c["withheldPositive"] + c["wrongTarget"]
    negatives = c["TN"] + c["FP"] + c["withheldNegative"]
    return dict(positive=positives, negative=negatives, precision=ratio(c["TP"], c["TP"] + c["FP"] + c["wrongTarget"]),
                recall=ratio(c["TP"], positives), classifiedRecall=ratio(c["TP"], positives - c["withheldPositive"]),
                prevalence=ratio(positives, positives + negatives),
                coverage=ratio(positives + negatives - c["withheldNegative"] - c["withheldPositive"], positives + negatives))


def intervals(games):
    # Resample whole games, keeping repeated decisions clustered.
    if len(games) < 2:
        return {}
    rng = random.Random(29033)
    values = defaultdict(list)
    for _ in range(2000):
        counts = Counter()
        for sample in rng.choices(games, k=len(games)):
            counts.update(sample)
        result = metrics(counts)
        for name in ("precision", "recall", "prevalence"):
            if result[name] is not None:
                values[name].append(result[name])
    return {key: [sorted(v)[int(len(v)*0.025)], sorted(v)[int(len(v)*0.975)]] for key, v in values.items()}


def score(cases, truth, strata):
    if set(cases) != set(truth) or set(truth) != set(strata):
        raise ValueError("incomplete or mismatched reference labels")
    counts = Counter({key: 0 for key in ("TP", "FP", "TN", "FN", "wrongTarget", "withheldPositive",
                                         "withheldNegative", "abstained", "forced", "challengingNegatives")})
    by_game, groups, reasons = defaultdict(Counter), defaultdict(Counter), Counter()
    for code, entry in cases.items():
        prediction = entry["prediction"]
        label, target = truth[code]
        if prediction not in ("forced", "positive", "negative", "withheld"):
            raise ValueError("unknown detector output")
        if prediction == "forced":
            key = "forced"
        elif label == "abstain":
            key = "abstained"
        elif prediction == "withheld":
            key = "withheld" + label.title()
        elif label == "positive" and prediction == "positive":
            key = "TP" if entry["review"]["targets"] == [chess.parse_square(target)] else "wrongTarget"
        elif label == "positive":
            key = "FN"
        else:
            key = "FP" if prediction == "positive" else "TN"
        if prediction == "withheld":
            reasons[entry["review"]["reason"]] += 1
        if label == "negative" and strata[code] in ("contested", "loose") and prediction != "forced":
            counts["challengingNegatives"] += 1
        counts[key] += 1
        by_game[entry["game"]][key] += 1
        groups[strata[code]][key] += 1
    return dict(counts=counts, metrics=metrics(counts), byStratum=groups, withheldReasons=reasons,
                gameBootstrap95=intervals(list(by_game.values())))


def report(folder, reviewers, arbiter, conflict_form=None):
    cases = frozen(folder)
    summary = dict(n=len(cases), screening=Counter(row["prediction"] for row in cases.values()))
    if (folder / "controls.json").exists():
        reference = json.loads((folder / "controls.json").read_bytes())
        truth = {k: (v["label"], v.get("target")) for k, v in reference.items()}
        strata = {k: v["basis"] for k, v in reference.items()}
        summary.update(score(cases, truth, strata), status="synthetic controls only")
        return summary
    if not reviewers:
        return dict(summary, status="unadjudicated, no accuracy estimate")
    games = load(folder / "games.pgn", frozen=True)
    for case in cases.values():
        moves, _ = games[case["game"]]
        case["prefix"] = " ".join(m.uci() for m in moves[:case["ply"]])
    paths = [*reviewers] + ([arbiter] if arbiter else [])
    if any(a.samefile(b) for i, a in enumerate(paths) for b in paths[i+1:]):
        raise ValueError("separate independent review files required")
    first, second = [votes(p, cases) for p in reviewers]
    conflicts = {k: cases[k] for k in cases if first[k] != second[k]}
    if conflict_form:
        with (folder / "first.csv").open(newline="") as source, conflict_form.open("x", newline="") as target:
            reader = csv.DictReader(source)
            writer = csv.DictWriter(target, fieldnames=reader.fieldnames)
            writer.writeheader()
            for row in reader:
                if row["id"] in conflicts:
                    writer.writerow({key: row[key] for key in ("id", "initial_fen", "prefix_uci", "position")})
    verdict = votes(arbiter, conflicts) if arbiter else None
    truth = adjudicate(first, second, verdict)
    strata = json.loads((folder / "strata.json").read_bytes())
    summary.update(score(cases, truth, strata), agreement=agreement(first, second),
                   disagreements=len(conflicts), unresolved=sum(truth[k][0] == "abstain" for k in conflicts),
                   voteDigests=[digest(p.read_bytes()) for p in paths])
    summary["status"] = "review counts only, check independent holdout and consecutive games together"
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("folder", type=Path)
    parser.add_argument("--votes", nargs=2, type=Path)
    parser.add_argument("--arbiter", type=Path)
    parser.add_argument("--conflicts", type=Path)
    parser.add_argument("--compare", type=Path, help="prior screening on identical inputs")
    args = parser.parse_args()
    summary = report(args.folder, args.votes, args.arbiter, args.conflicts)
    if args.compare:
        summary["comparison"] = paired(args.compare, args.folder)
    print(json.dumps(summary, indent=2, sort_keys=True))
