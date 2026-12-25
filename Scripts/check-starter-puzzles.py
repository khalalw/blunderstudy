#!/usr/bin/env python3
"""Check the bundled puzzles against the original uncompressed Lichess dump offline."""
import argparse
import csv
import hashlib
import json
from pathlib import Path
import re

PACK = Path(__file__).resolve().parents[1] / "Sources/TrainerCore/StarterPuzzles.txt"
SHA256 = "aed98374d5c2d043b5044cd4b165a13c67bd95597fafcea59449537235a9e533"
TAGS = {"Attacked pieces": "defensiveMove", "Hanging pieces": "hangingPiece",
        "Checkmate": "mate", "Endgame": "endgame", "Pin": "pin", "Fork": "fork", "Skewer": "skewer"}


def check(source):
    pending = {}
    ratings = {theme: [] for theme in TAGS}
    with PACK.open(encoding="utf-8") as pack:
        for line in pack:
            item = json.loads(line)
            origin, = item["puzzle"]["origins"]
            if origin["digest"] != SHA256 or origin["ply"] != 1 or origin["row"] in pending:
                raise SystemExit("Invalid or duplicate puzzle origin.")
            pending[origin["row"]] = item

    digest = hashlib.sha256()
    for block in iter(lambda: source.read(1024 * 1024), b""):
        digest.update(block)
    if digest.hexdigest() != SHA256:
        raise SystemExit("Expected the original uncompressed Lichess puzzle snapshot.")

    # One physical line per record. Parse just the nominated rows of the large dump.
    source.seek(0)
    header = next(csv.reader([source.readline().decode("utf-8")]))
    games, labels, setups = set(), set(), set()
    for number, raw in enumerate(source, 1):
        if number not in pending:
            continue
        row = next(csv.DictReader([raw.decode("utf-8")], fieldnames=header))
        item = pending.pop(number)
        theme, = item["skills"]
        puzzle = item["puzzle"]
        moves = row["Moves"].split()
        game = re.fullmatch(r"https://lichess\.org/(?:game/)?([A-Za-z0-9]{8})(?:/white|/black)?#\d+", row["GameUrl"])
        if not (game and item["game"] == "lichess/" + game[1]
                and puzzle["origins"][0]["label"] == "Lichess · " + row["PuzzleId"]
                and puzzle["line"]["fen"] == row["FEN"] and puzzle["line"]["moves"] == moves[:1]
                and item["solution"] == moves[1:] and item["rating"] == int(row["Rating"])
                and TAGS[theme] in row["Themes"].split()):
            raise SystemExit(f"Source mismatch at CSV record {number}.")
        # Swift's StarterPuzzleTests additionally validate the legal post-setup positions.
        setup = tuple(row["FEN"].split()[:4])
        if setup in setups or item["game"] in games or row["PuzzleId"] in labels:
            raise SystemExit(f"Duplicate setup, game or puzzle at CSV record {number}.")
        setups.add(setup)
        games.add(item["game"])
        labels.add(row["PuzzleId"])
        ratings[theme].append(item["rating"])
        if not pending:
            break

    if pending or not all(ratings.values()):
        raise SystemExit("Missing source records or themes.")
    for theme, values in ratings.items():
        default = sum(1000 <= value <= 1600 for value in values)
        print(f"{theme}  {len(values)} puzzles  {min(values)}–{max(values)}  {default} in default range")
    print(f"Verified sources for {len(games)} puzzles.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    args = parser.parse_args()
    try:
        with args.csv.open("rb") as source:
            check(source)
    except (csv.Error, KeyError, OSError, TypeError, ValueError, StopIteration):
        raise SystemExit("Could not read the puzzle pack or source CSV.") from None
