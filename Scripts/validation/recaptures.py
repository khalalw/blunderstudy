"""Explain explicit calibration misses without editing ballots or rescoring them."""
import argparse
from collections import Counter
import json
from pathlib import Path

import chess

from rubric_score import read_ballot, summarize
from score import frozen


def lost_recapture(vote):
    """Did a defender move away, leaving no legal recapture on the target?"""
    board = chess.Board(vote["position"])
    if board.is_check():
        return False  # Passing is not a meaningful comparison in check.
    passed = board.copy(stack=False)
    passed.push(chess.Move.null())
    quiet = board.push_uci(vote["neglect"])
    capture = board.push_uci(vote["capture"])
    passed.push_uci(vote["capture"])
    target = chess.BB_SQUARES[capture.to_square]
    origin = chess.BB_SQUARES[quiet.from_square]
    return (any(passed.generate_legal_captures(from_mask=origin, to_mask=target))
            and not any(board.generate_legal_captures(to_mask=target)))


def diagnose(folder, reviewers):
    # Reuse the locked scorer's complete identity, legal prefix and ballot checks.
    summary = summarize(folder, reviewers)
    first, second = map(read_ballot, reviewers)
    counts = Counter()
    for code, case in frozen(folder).items():
        a, b = first[code], second[code]
        if (case["prediction"] != "negative" or a["label"] != "positive"
                or b["label"] != "positive" or a["target"] != b["target"]):
            continue
        counts["explicitMisses"] += 1
        counts["distinctQuietMoves"] += len({a["neglect"], b["neglect"]})
        removed = sum(map(lost_recapture, (a, b)))
        counts["witnessesLeavingNoRecapture"] += removed
        counts["bothWitnessesLeavingNoRecapture"] += int(removed == 2)
    if counts["explicitMisses"] != summary["counts"]["FN"]:
        raise ValueError("diagnostic population differs from the locked score")
    return counts


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("calibration", type=Path)
    parser.add_argument("reviewers", type=Path, nargs=2)
    args = parser.parse_args()
    print(json.dumps(diagnose(args.calibration, args.reviewers), sort_keys=True))
