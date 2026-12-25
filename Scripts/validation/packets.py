"""Make separate blind forms from a local completed-game PGN. No prediction inputs."""
import argparse
import csv
import hashlib
import json
import random
from pathlib import Path

import chess
import chess.pgn

SEED = 29032
CHALLENGE = {"loose": 240, "contested": 180, "routine": 30}
CALIBRATION = {"loose": 24, "contested": 18, "routine": 8}
FORM = ["id", "initial_fen", "prefix_uci", "position", "label", "target", "neglect", "capture", "defense", "reason"]


def key(board):
    # Cluster exact boards, color reflections and file mirrors before sampling.
    return min(b.board_fen() for p in (board, board.mirror()) for b in (p, p.transform(chess.flip_horizontal)))


def new_targets(before, board):
    side = board.turn
    return [square for square in chess.scan_forward(board.occupied_co[side] & ~(board.pawns | board.kings))
            if board.is_attacked_by(not side, square) and not before.is_attacked_by(not side, square)]


def stratum(before, board):
    # Independent, deliberately permissive sampling. These are NOT reference labels.
    side = board.turn
    targets = new_targets(before, board)
    if not targets:
        return "routine"
    if board.is_check() or len(targets) > 1:
        return "contested"
    target = targets[0]
    values = [0, 1, 3, 3, 5, 9, 100]
    for attacker in board.attackers(not side, target):
        if (not board.is_attacked_by(side, target) or
                values[board.piece_type_at(target)] - values[board.piece_type_at(attacker)] >= 3):
            return "loose"
    return "contested"


def load(path, *, frozen=False):
    games = []
    retired = 0
    with path.open() as stream:
        while True:
            game = chess.pgn.read_game(stream)
            if game is None:
                if not frozen:
                    print(retired, "later records excluded for play beyond automatic termination")
                return games
            board = game.board()
            if (game.errors or game.headers.get("Result") not in ("1-0", "0-1", "1/2-1/2")
                    or type(board) is not chess.Board or board.chess960
                    or board.fen() != chess.STARTING_FEN or not game.variations):
                raise ValueError("need legal completed standard games starting on move one")
            moves = list(game.mainline_moves())
            for move in moves:
                if not board.is_legal(move):
                    raise ValueError("illegal continuation")
                if board.is_game_over():
                    if frozen or len(games) < 6:
                        raise ValueError("consecutive sample includes play after termination")
                    retired += 1
                    break
                board.push(move)
            else:
                if board.is_game_over() and board.result() != game.headers["Result"]:
                    raise ValueError("inconsistent result")
                games.append((moves, game.headers["Result"]))
                continue


def packet(folder, rows, games, rng):
    folder.mkdir(mode=0o700)
    inputs, forms, strata = [], [], {}
    source = {}
    rng.shuffle(rows)
    with (folder / "games.pgn").open("x") as pgn:
        for index, ply, group in rows:
            code = "%032x" % rng.getrandbits(128)
            moves, result = games[index]
            if index not in source:
                source[index] = len(source)
                whole = chess.Board()
                for move in moves:
                    whole.push(move)
                game = chess.pgn.Game.from_board(whole)
                game.headers["Result"] = result
                print(game, end="\n\n", file=pgn)
            board = chess.Board()
            for move in moves[:ply]:
                board.push(move)
            inputs.append(dict(id=code, game=source[index], ply=ply))
            strata[code] = group
            forms.append([code, chess.STARTING_FEN, " ".join(m.uci() for m in moves[:ply]), board.fen()])
    (folder / "cases.json").write_text(json.dumps(inputs))
    (folder / "strata.json").write_text(json.dumps(strata))
    for name in ("first", "second"):
        rng.shuffle(forms)
        with (folder / (name + ".csv")).open("x", newline="") as f:
            writer = csv.writer(f)
            writer.writerow(FORM)
            writer.writerows(row + [""] * (len(FORM) - len(row)) for row in forms)
    print(folder.name, len(source), "games,", len(rows), "decisions")


def prepare(path, out):
    games = load(path)
    if len(games) < 157:
        raise ValueError("too few source games")
    rng = random.Random(SEED)
    occupied, seen = set(), set()
    out.mkdir(mode=0o700, parents=True, exist_ok=False)
    (out / "source.sha256").write_text(hashlib.sha256(path.read_bytes()).hexdigest() + "\n")
    consecutive = []
    for i, (line, _) in enumerate(games[:6]):
        board = chess.Board()
        seen.add(tuple(line))
        for ply, move in enumerate(line):
            occupied.add(key(board))
            consecutive.append((i, ply, "consecutive"))
            board.push(move)
    packet(out / "consecutive", consecutive, games, rng)
    for split, indices, quota in (("calibration", range(6, 156), CALIBRATION),
                                  ("holdout", range(156, len(games)), CHALLENGE)):
        choices = {kind: [] for kind in quota}
        for index in indices:
            line = games[index][0]
            if tuple(line) in seen:
                continue
            seen.add(tuple(line))
            board = chess.Board()
            for ply, move in enumerate(line):
                before = board.copy(stack=False)
                board.push(move)
                if ply + 1 < 12 or ply + 1 == len(line) or len(board.piece_map()) <= 5 or board.legal_moves.count() <= 1:
                    continue
                group = stratum(before, board)
                if group != "routine" or rng.random() < 0.02:
                    choices[group].append((index, ply + 1, group, key(before), key(board)))
        rows, used = [], set()
        for kind, limit in quota.items():
            rng.shuffle(choices[kind])
            count = 0
            for index, ply, group, previous, root in choices[kind]:
                if count == limit:
                    break
                if index in used or previous in occupied or root in occupied:
                    continue
                rows.append((index, ply, group))
                used.add(index)
                occupied.update([previous, root])
                count += 1
            if count != limit:
                raise ValueError("insufficient independent positions for " + split + " " + kind)
        packet(out / split, rows, games, rng)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("pgn", type=Path)
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    prepare(args.pgn, args.out)
