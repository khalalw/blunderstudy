"""Draw independent games, excluding all earlier blocks and their sampled board families."""
import argparse
import hashlib
import json
import logging
import os
from pathlib import Path
import random

import chess
import chess.pgn

from packets import key, load, new_targets, packet, stratum

SEED = 29041
V12_SEED = 61421
RECOVERY_SEED = 72413
V13_SEED = 81307
V14_SEED = 91409
V15_SEED = 101503
V15_CONSECUTIVE = 30
ORIGINAL_SPLITS = (("calibration", 50), ("holdout", 450), ("consecutive", 461))
V11_SPLITS = (("holdout", 450), ("consecutive", 497))
V12_SPLITS = (("holdout", 450), ("consecutive", 372))
RECOVERY_SPLITS = (("holdout", 450), ("consecutive", 674))
V13_SPLITS = (("holdout", 450), ("consecutive", 306))
V14_SPLITS = (("holdout", 450), ("consecutive", 498))
QUOTA = {"loose": 150, "equal": 240, "check_or_multiple": 30, "routine": 30}


def exclusions(original, archive, splits=ORIGINAL_SPLITS):
    if hashlib.sha256(original.read_bytes()).hexdigest() != (archive / "source.sha256").read_text().strip():
        raise ValueError("original input does not match the archived draw")
    # Block even the one record excluded from the original draw after termination.
    seen, occupied = set(), set()
    with original.open() as stream:
        count = 0
        for game in iter(lambda: chess.pgn.read_game(stream), None):
            if game.errors:
                raise ValueError("invalid archived game")
            seen.add(tuple(game.mainline_moves()))
            count += 1
        if count != 1400:
            raise ValueError("incomplete archive source")
    for split, count in splits:
        folder = archive / split
        games = load(folder / "games.pgn", frozen=True)
        cases = json.loads((folder / "cases.json").read_bytes())
        if len(cases) != count or len({(c["game"], c["ply"]) for c in cases}) != count:
            raise ValueError("incomplete archive")
        for case in cases:
            if not 0 <= case["game"] < len(games):
                raise ValueError("invalid archive game index")
            moves, _ = games[case["game"]]
            ply = case["ply"]
            if tuple(moves) not in seen or not 0 <= ply < len(moves):
                raise ValueError("archived case outside original input")
            board = chess.Board()
            for move in moves[:ply]:
                board.push(move)
            occupied.add(key(board))
            if ply:
                board.pop()
                occupied.add(key(board))
    return seen, occupied


def group(before, board):
    kind = stratum(before, board)
    if kind != "contested":
        return kind
    targets = new_targets(before, board)
    if board.is_check() or len(targets) > 1:
        return "check_or_multiple"
    # Geometric pressure only. A pin or tactical resource may change the verdict.
    values = [0, 1, 3, 3, 5, 9, 100]
    target = targets[0]
    cheapest = min(values[board.piece_type_at(s)] for s in board.attackers(not board.turn, target))
    if board.is_attacked_by(board.turn, target) and cheapest == values[board.piece_type_at(target)]:
        return "equal"
    return None


def draw(games, seen, occupied, rng, *, report_overlap=False, consecutive_games=6):
    if len(games) < consecutive_games:
        raise ValueError("incomplete consecutive block")
    consecutive, holdout = [], []
    prior = occupied.copy() if report_overlap else set()
    roots, parents = [0, 0], [0, 0]
    # Include every decision in source order, even a forced move, a repeat
    # or an opening seen in an earlier block. Only the holdout is filtered.
    for i, (moves, _) in enumerate(games[:consecutive_games]):
        if not moves or tuple(moves) in seen:
            raise ValueError("empty or duplicate game in consecutive sample")
        seen.add(tuple(moves))
        board = chess.Board()
        parent = None
        for ply, move in enumerate(moves):
            root = key(board)
            roots[ply >= 12] += root in prior
            parents[ply >= 12] += parent in prior
            occupied.add(root)
            consecutive.append((i, ply, "consecutive"))
            parent = root
            board.push(move)
    if report_overlap:
        print("Consecutive roots in prior families: before ply 12", roots[0], "at or after", roots[1])
        print("Consecutive parents in prior families by decision ply: before ply 12", parents[0], "at or after", parents[1])

    choices = {kind: [] for kind in QUOTA}
    for i in range(consecutive_games, len(games)):
        moves, _ = games[i]
        if tuple(moves) in seen:
            continue
        seen.add(tuple(moves))
        board = chess.Board()
        for ply, move in enumerate(moves):
            if ply >= 12 and chess.popcount(board.occupied) > 5:
                before = board.copy(stack=1)
                before.pop()
                kind = group(before, board)
                if kind and (kind != "routine" or rng.random() < 0.02) and board.legal_moves.count() >= 2:
                    choices[kind].append((i, ply))
            board.push(move)

    used = set()
    overlaps = 0
    counts = {}
    for kind, limit in QUOTA.items():
        start = len(holdout)
        rng.shuffle(choices[kind])
        for i, ply in choices[kind]:
            if i in used:
                continue
            board = chess.Board()
            for move in games[i][0][:ply]:
                board.push(move)
            root = key(board)
            board.pop()
            parent = key(board)
            if root in occupied or parent in occupied:
                overlaps += 1
                continue
            occupied.update((root, parent))
            used.add(i)
            holdout.append((i, ply, kind if kind in ("loose", "routine") else "contested"))
            limit -= 1
            if not limit:
                break
        if limit:
            raise ValueError("insufficient independent positions for " + kind)
        counts[kind] = len(holdout) - start
    if report_overlap:
        print("Holdout candidates skipped for root or parent overlap", overlaps)
        print("Holdout selected by stratum", counts)
    return consecutive, holdout


def prepare(source, original, archive, out, v12=None, recovery=None, v13=None, v14=None, v15=None):
    if v15 and not v14:
        raise ValueError("supply --v14 before --v15 to retire all six earlier draws")
    if v14 and not v13:
        raise ValueError("supply --v13 before --v14 to retire the paired comparison")
    if v13 and not recovery:
        raise ValueError("supply --recovery before --v13 to retire the countercapture draw")
    if recovery and not v12:
        raise ValueError("supply --v12 and --recovery to retire all earlier draws")
    seen, occupied = exclusions(original, archive)
    for block, splits in ((v12, V11_SPLITS), (recovery, V12_SPLITS), (v13, RECOVERY_SPLITS),
                          (v14, V13_SPLITS), (v15, V14_SPLITS)):
        if not block:
            continue
        retired, families = exclusions(*block, splits=splits)
        seen.update(retired)
        occupied.update(families)
    games = load(source, frozen=True)
    if len(games) != 1400:
        raise ValueError("expected the complete 1400-game block")
    if v12:
        lines = {tuple(moves) for moves, _ in games}
        if len(lines) != len(games) or not lines.isdisjoint(seen):
            raise ValueError("expected 1400 distinct unseen main lines")
    if v15:
        print("Earlier draws 6, distinct main lines", len(seen), "sampled board families", len(occupied))
        print("New main lines", len(lines), "overlap with earlier draws", len(lines & seen))
    seeds = [(v15, V15_SEED), (v14, V14_SEED), (v13, V13_SEED), (recovery, RECOVERY_SEED), (v12, V12_SEED)]
    rng = random.Random(next((seed for block, seed in seeds if block), SEED))
    consecutive, holdout = draw(games, seen, occupied, rng, report_overlap=bool(v12),
                                consecutive_games=V15_CONSECUTIVE if v15 else 6)
    out.mkdir(mode=0o700)
    (out / "source.sha256").write_text(hashlib.sha256(source.read_bytes()).hexdigest() + "\n")
    packet(out / "consecutive", consecutive, games, rng)
    packet(out / "holdout", holdout, games, rng)


if __name__ == "__main__":
    os.umask(0o077)
    logging.disable(logging.CRITICAL)
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("source", "original", "archive", "out"):
        parser.add_argument(arg, type=Path)
    parser.add_argument("--v12", nargs=2, type=Path, metavar=("V11_SOURCE", "V11_ARCHIVE"),
                        help="also exclude the v11 source and sampled families, using seed 61421")
    parser.add_argument("--recovery", nargs=2, type=Path, metavar=("V12_SOURCE", "V12_ARCHIVE"),
                        help="also exclude the v12 block for the countercapture audit, seed 72413")
    parser.add_argument("--v13", nargs=2, type=Path, metavar=("RECOVERY_SOURCE", "RECOVERY_ARCHIVE"),
                        help="also exclude the countercapture block for v13, seed 81307")
    parser.add_argument("--v14", nargs=2, type=Path, metavar=("V13_SOURCE", "V13_ARCHIVE"),
                        help="also exclude the paired v13 comparison for confirmation, seed 91409")
    parser.add_argument("--v15", nargs=2, type=Path, metavar=("V14_SOURCE", "V14_ARCHIVE"),
                        help="also exclude the v14 comparison, retaining 30 complete games, seed 101503")
    prepare(**vars(parser.parse_args()))
