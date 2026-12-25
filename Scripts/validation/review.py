"""Local, prefix-only review. Never read the coordinator's answer key or predictions."""
import argparse
import csv
import os
from pathlib import Path

import chess

from packets import FORM


def schedule(rows):
    # Keep the independent random order within a ply. No future prefix can
    # reveal a game's current answer until that vote has been saved.
    return sorted(rows, key=lambda row: len(row["prefix_uci"].split()))


def collect(form, output, ask=input):
    with form.open(newline="") as source:
        reader = csv.DictReader(source)
        if reader.fieldnames != FORM:
            raise ValueError("invalid form")
        rows = schedule(list(reader))
    if len({r["id"] for r in rows}) != len(rows):
        raise ValueError("duplicate case")
    saved = []
    if output.exists():
        with output.open(newline="") as stream:
            saved = list(csv.DictReader(stream))
        if [r["id"] for r in saved] != [r["id"] for r in rows[:len(saved)]]:
            raise ValueError("wrong form or out-of-order responses")
    with output.open("a", newline="") as votes:
        writer = csv.DictWriter(votes, fieldnames=FORM)
        if not votes.tell():
            writer.writeheader()
        for i, row in enumerate(rows[len(saved):], len(saved) + 1):
            board = chess.Board(row["position"])
            print("\nDecision", i, "of", len(rows), "·", "White" if board.turn else "Black", "to move")
            print(board.unicode(borders=True, orientation=board.turn))
            print("Position", row["position"])
            print("Legal history", row["prefix_uci"] or "Initial position")
            while True:
                label = ask("New saveable attack? [y/n/?/pause] ").strip().lower()
                if label == "pause":
                    return
                if label not in ("y", "n", "?"):
                    continue
                for field in FORM[4:]:
                    row[field] = ""
                row["label"] = {"y": "positive", "n": "negative", "?": "abstain"}[label]
                if label == "y":
                    for field in ("target", "neglect", "capture", "defense"):
                        row[field] = ask(field + (" square " if field == "target" else " (UCI) ")).strip().lower()
                row["reason"] = ask("Objective, alternatives and reason for the judgment ").strip()
                try:
                    # Validate only the supplied diagram and the reviewer's moves.
                    from score import valid_vote
                    valid_vote(row, {"board": row["position"], "ply": len(row["prefix_uci"].split())})
                except ValueError:
                    print("Check the moves, target and reason.")
                    continue
                writer.writerow(row)
                votes.flush()
                os.fsync(votes.fileno())
                break


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("form", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    os.umask(0o077)
    collect(args.form, args.output)
