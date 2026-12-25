"""Generate closed, synthetic Syzygy controls before running any detector code."""
import argparse
import json
import random
from pathlib import Path

import chess
import chess.pgn
import chess.syzygy

SEED = 29031
# Victim, helper, attacker. Each block is sampled separately, not by detector output.
GROUPS = {
    "avoidable": ["RPR", "QPR", "QPQ", "RBR", "RNR", "QNR", "BPR", "NPR"],
    "equal-recapture": ["RPR", "QPQ", "BPB", "NPN"],
    "drawn-capture": ["NBN", "BNB", "NNB", "BBN"],
}


def child(board, move):
    result = board.copy(stack=False)
    result.push(move)
    return result


def replies(board, square):
    return list(board.generate_legal_captures(to_mask=chess.BB_SQUARES[square]))


def outcome(tables, board):
    # Reject cursed wins, ambiguous near-limit wins and blessed losses.
    wdl = tables.probe_wdl(board)
    if wdl == 0:
        return 0
    if abs(wdl) == 2 and (board.halfmove_clock == 0 or
                          abs(tables.probe_dtz(board)) + board.halfmove_clock < 99):
        return wdl
    return None


def example(tables, start, attack, target, helper, group):
    root = child(start, attack)
    side = root.turn
    attacker = attack.to_square
    if (root.is_check() or root.is_game_over() or root.is_attacked_by(not side, helper)
            or target not in root.attacks(attacker)):
        return
    # A legal hypothetical capture is a prerequisite. Never feed the pass to Stockfish.
    passed = child(root, chess.Move.null())
    captures = replies(passed, target)
    if len(captures) != 1 or captures[0].from_square != attacker:
        return
    take = captures[0]
    taken = child(passed, take)
    if group == "equal-recapture":
        # Same material value on each side and a legal king recapture.
        recapture = next((m for m in replies(taken, target) if m.from_square == root.king(side)), None)
        if recapture and outcome(tables, root) in (0, 2):
            return dict(label="negative", basis=group, exchange=[take.uci(), recapture.uci()])
        return
    if replies(taken, target):
        return
    quiet = []
    for move in root.legal_moves:
        if move.from_square in (target, root.king(side)) or move.promotion or root.is_capture(move):
            continue
        left = child(root, move)
        if left.is_check() or left.is_attacked_by(not side, move.to_square) or not left.is_legal(take):
            continue
        quiet.append((move, left, child(left, take)))
    if not quiet:
        return
    score = outcome(tables, root)
    if group == "drawn-capture":
        # Every allowed quiet neglect holds a draw, even under best play.
        if score == 0 and all(outcome(tables, b) == outcome(tables, c) == 0 for _, b, c in quiet):
            return dict(label="negative", basis=group, quiet=[m.uci() for m, _, _ in quiet], take=take.uci())
        return
    if score not in (0, 2):
        return
    for neglect, left, lost in quiet:
        if replies(lost, target) or outcome(tables, left) != 2 or outcome(tables, lost) != -2:
            continue
        for save in root.legal_moves:
            if save.from_square != target or save.promotion:
                continue
            safe = child(root, save)
            if not replies(safe, save.to_square) and outcome(tables, safe) == -score:
                return dict(label="positive", basis=group, target=chess.square_name(target),
                            neglect=[neglect.uci(), take.uci()], defense=save.uci(), rootWDL=score)


def canonical(board):
    # Exclude mirror / color twins, including roots reached by different prefixes.
    forms = [board, board.mirror()]
    return min(p.board_fen() for b in forms for p in (b, b.transform(chess.flip_horizontal)))


def generate(tables, rng, group, men, white, seen):
    for _ in range(50000):
        start = chess.Board.empty()
        squares = rng.sample(range(64), 5)
        target, helper, attacker = squares[2:]
        for square, name in zip(squares, "Kk" + men[:2] + men[-1].lower()):
            start.set_piece_at(square, chess.Piece.from_symbol(name))
        start.turn = chess.BLACK
        if not start.is_valid() or start.is_check() or start.is_attacked_by(chess.BLACK, target):
            continue
        for move in start.generate_legal_moves(from_mask=chess.BB_SQUARES[attacker]):
            if start.is_capture(move):
                continue
            board = start if white else start.mirror()
            m = move if white else chess.Move(chess.square_mirror(attacker), chess.square_mirror(move.to_square))
            t, h = (target, helper) if white else (chess.square_mirror(target), chess.square_mirror(helper))
            proof = example(tables, board, m, t, h, group)
            if not proof:
                continue
            key = canonical(child(board, m))
            if key not in seen:
                seen.add(key)
                return board, m, proof
    raise ValueError("could not meet the predeclared stratum " + group + " " + men)


def finish(start, move, rng):
    # Complete the synthetic game independently of the control's solution.
    b = start.copy()
    b.push(move)
    while not b.is_game_over():
        moves = list(b.legal_moves)
        captures = [m for m in moves if b.is_capture(m)]
        b.push(rng.choice(captures or moves))
    return chess.pgn.Game.from_board(b)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("out", type=Path)
    parser.add_argument("--tables", type=Path, required=True)
    parser.add_argument("--seed", type=int, default=SEED)
    parser.add_argument("--exclude", type=Path, help="exclude control roots and reflections from a previous run")
    args = parser.parse_args()
    args.out.mkdir(mode=0o700, parents=True, exist_ok=False)
    rng = random.Random(args.seed)
    seen, rows = set(), []
    if args.exclude:
        with (args.exclude / "games.pgn").open() as source:
            while (game := chess.pgn.read_game(source)) is not None:
                if game.errors or not game.variations:
                    raise ValueError("invalid prior controls")
                seen.add(canonical(game.variations[0].board()))
    with chess.syzygy.open_tablebase(str(args.tables)) as tables:
        for group, sets in GROUPS.items():
            for men in sets:
                for i in range(16):
                    board, move, proof = generate(tables, rng, group, men, i % 2 == 0, seen)
                    rows.append((finish(board, move, rng), proof))
    rng.shuffle(rows)
    inputs, labels = [], {}
    with (args.out / "games.pgn").open("x") as games:
        for i, (game, proof) in enumerate(rows):
            code = "%032x" % rng.getrandbits(128)
            inputs.append(dict(id=code, game=i, ply=1))
            labels[code] = proof
            print(game, end="\n\n", file=games)
    (args.out / "cases.json").write_text(json.dumps(inputs))
    (args.out / "controls.json").write_text(json.dumps(labels))
    print(len(rows), "synthetic controls")


if __name__ == "__main__":
    main()
