"""Audit-only filter on frozen v12 witnesses. No historical answer or ballot enters the rule."""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path

import chess

from rubric_score import summarize
from score import adjudicate, frozen, score, votes


VERSION = "countercapture-1"
VALUES = (0, 1, 3, 3, 5, 9, 0)


def balance(board, side):
    return sum(value * (len(board.pieces(piece, side)) - len(board.pieces(piece, not side)))
               for piece, value in enumerate(VALUES) if value)


def recovery(board, target, floor):
    """Can an immediate capture elsewhere leave less than a two-point loss?

    Match the local exchange convention in ChessCore. Either side can stop the
    exchange. An exhausted branch is unknown, never a disproved recovery.
    """
    side = board.turn

    def exchange(square, depth, budget):
        if depth > 10 or not budget[0]:
            raise OverflowError
        budget[0] -= 1
        best = balance(board, side)
        choose = max if board.turn == side else min
        for reply in list(board.generate_legal_captures(to_mask=1 << square)):
            board.push(reply)
            try:
                best = choose(best, exchange(square, depth + 1, budget))
            finally:
                board.pop()
        return best

    for move in list(board.generate_legal_captures()):
        if move.to_square == target:
            continue
        board.push(move)
        try:
            if exchange(move.to_square, 1, [256]) >= floor:
                return True
        finally:
            board.pop()
    return False


def guard_witness(board, review):
    if review.get("tableProof") or board.is_check():
        return None
    quiet, capture = review["example"]["neglect"][:2]
    passed, played = board.copy(stack=False), board.copy(stack=False)
    passed.push(chess.Move.null())
    neglect = played.parse_uci(quiet)
    if not neglect or played.is_capture(neglect) or neglect.promotion:
        raise ValueError("expected a legal quiet witness")
    played.push(neglect)
    take = played.push_uci(capture)
    if not take or review["targets"] != [take.to_square] or not passed.is_capture(take):
        raise ValueError("witness does not capture the same target")
    passed.push_uci(capture)
    floor = balance(board, board.turn) - 1
    try:
        if recovery(passed, take.to_square, floor) and not recovery(played, take.to_square, floor):
            return "quiet move removed off-target recovery"
    except OverflowError:
        return "incomplete exchange"
    return None


def evaluate(folder, reviewers):
    cases = frozen(folder)
    stops = Counter()
    for case in cases.values():
        if case["review"]["detector"] != 12:
            raise ValueError("expected frozen v12 input")
        if case["prediction"] == "positive":
            reason = guard_witness(chess.Board(case["board"]), case["review"])
            if reason:
                stops[reason] += 1
                case["prediction"] = "withheld"
                case["review"]["reason"] = reason

    # Validate both complete ballots against the original run before scoring
    # the paired predictions. The archive and its evidence stay immutable.
    original = summarize(folder, reviewers)
    truth = adjudicate(*(votes(path, cases) for path in reviewers), None)
    candidate = score(cases, truth, json.loads((folder / "strata.json").read_bytes()))
    # Membership in an enriched stratum is not a verified rebuttal.
    counts = candidate["counts"]
    counts["negativeInChallengeStrata"] = counts.pop("challengingNegatives")
    manifest = folder / "predictions" / "manifest.json"
    return dict(candidate=VERSION, ruleSHA256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
                inputSHA256=hashlib.sha256(manifest.read_bytes()).hexdigest(),
                voteDigests=original["voteDigests"], stops=stops, baseline=original["metrics"],
                **candidate)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("split", type=Path)
    parser.add_argument("reviewers", type=Path, nargs=2)
    args = parser.parse_args()
    print(json.dumps(evaluate(args.split, args.reviewers), indent=2, sort_keys=True))
