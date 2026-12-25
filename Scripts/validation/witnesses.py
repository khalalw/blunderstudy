"""Cross-check the detector's own capture and defense on the five-piece controls."""
import argparse
from collections import Counter
import json
from pathlib import Path

import chess
import chess.syzygy

from controls import outcome, replies
from score import frozen


def check(folder, tables):
    reference = json.loads((folder / "controls.json").read_bytes())
    counts = Counter()
    for code, row in frozen(folder).items():
        if row["prediction"] != "positive":
            continue
        board = chess.Board(row["board"])
        example = row["review"]["example"]
        target = row["review"]["targets"][0]
        for kind, sequence in example.items():
            branch = board.copy()
            for token in sequence:
                if branch.is_game_over():
                    counts[kind + " extends past automatic termination"] += 1
                    break
                move = branch.parse_uci(token)
                if not move:
                    raise ValueError("invalid detector witness")
                branch.push(move)
        lost = board.copy()
        lost.push_uci(example["neglect"][0])
        capture = lost.parse_uci(example["neglect"][1])
        if capture.to_square != target or not lost.is_capture(capture):
            raise ValueError("different capture")
        before_capture = outcome(tables, lost)
        lost.push(capture)
        saved = board.copy()
        saved.push_uci(example["defense"][0])
        score = outcome(tables, board)
        if row["review"]["detector"] >= 3:
            proof = row["review"]["tableProof"]
            names = {2: "Win", 0: "Draw", -2: "Loss"}
            if (proof["before"] != names[score] or proof["afterCapture"] != names[outcome(tables, lost)]
                    or saved.move_stack[0].from_square != target or replies(saved, saved.peek().to_square)
                    or replies(lost, target)):
                raise ValueError("stored proof differs from independent replay")
        if reference[code]["label"] != "positive" or reference[code]["target"] != chess.square_name(target):
            counts["unexpected target"] += 1
        elif score not in (0, 2) or outcome(tables, saved) != -score:
            counts["defense fails to hold"] += 1
        elif (before_capture, outcome(tables, lost)) == (0, 0) and score == 2:
            counts["win to draw"] += 1
        elif before_capture != 2 or outcome(tables, lost) != -2:
            counts["outcome drop unproven"] += 1
        elif replies(lost, target):
            counts["recapture needs review"] += 1
        else:
            counts["win to loss" if score == 2 else "draw to loss"] += 1
    return counts


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("folder", type=Path)
    parser.add_argument("--tables", type=Path, required=True)
    args = parser.parse_args()
    with chess.syzygy.open_tablebase(str(args.tables)) as tables:
        print(json.dumps(check(args.folder, tables), sort_keys=True))
