"""Capture the pinned upstream policy before sampling in the isolated reference environment."""
import base64
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import random
import sys
from unittest.mock import patch

for key in ("OMP_NUM_THREADS", "MKL_NUM_THREADS", "OPENBLAS_NUM_THREADS", "VECLIB_MAXIMUM_THREADS"):
    os.environ[key] = "1"

import chess
import torch
from maia3 import uci


LEVELS = (600, 1000, 1500, 1900, 2400)


def positions():
    # First 20 include every history length and both sides of each special
    # move, before and after playing it. Mirror the root BEFORE legal replay.
    board = chess.Board()
    yield board.copy()
    for move in "e2e4 e7e5 g1f3 b8c6 f1b5 a7a6 b5a4".split():
        board.push_uci(move)
        yield board.copy()
    for fen, moves in [
        ("r3k2r/ppp2ppp/8/8/8/8/PPP2PPP/R3K2R b KQkq - 0 1", "a7a6 e1g1"),
        (chess.STARTING_FEN, "e2e4 a7a6 e4e5 d7d5 e5d6"),
        ("r6k/1P4p1/8/8/8/8/8/7K b - - 0 1", "h8g8 b7a8n"),
    ]:
        for flip in (False, True):
            board = chess.Board(fen)
            if flip:
                board = board.mirror()
            plies = moves.split()
            for i, move in enumerate(plies):
                board.push_uci(uci.mirror_move(move) if flip else move)
                if i >= len(plies) - 2:
                    yield board.copy()

    rng = random.Random(312)
    while True:
        board = chess.Board()
        for _ in range(96):
            board.push(rng.choice(list(board.legal_moves)))
            if board.is_game_over():
                break
            yield board.copy(stack=7)


def corpus(count):
    seen, covered, lengths = set(), set(), set()
    sides = Counter()
    for board in positions():
        assert board.is_valid() and not board.is_game_over()
        key = board.epd()  # Ignore move counters and unreachable en passant targets.
        if key in seen:
            continue
        seen.add(key)
        lengths.add(len(board.move_stack))
        sides[board.turn] += 1
        for move in board.legal_moves:
            if board.is_castling(move):
                covered.add((board.turn, "castle"))
            if board.is_en_passant(move):
                covered.add((board.turn, "ep"))
            if move.promotion:
                covered.add((board.turn, move.promotion, board.is_capture(move)))
        yield board
        if len(seen) == count:
            break
    assert lengths == set(range(8)) and len(sides) == 2
    for color in chess.COLORS:
        assert (color, "castle") in covered and (color, "ep") in covered
        for piece in (chess.QUEEN, chess.ROOK, chess.BISHOP, chess.KNIGHT):
            assert all((color, piece, capture) in covered for capture in (False, True))
    print(f"{count} distinct positions ({sides[True]} white, {sides[False]} black), {count-1} with history")


def encode(tensor):
    assert tensor.dtype == torch.float32 and torch.isfinite(tensor).all()
    return base64.b64encode(tensor.numpy().tobytes()).decode("ascii")


class BeforeDraw(Exception):
    pass


def reference(engine, board, i):
    mover = LEVELS[i % len(LEVELS)]
    opponent = 3000 - mover if i in (3, 9, 10, 16) else mover
    engine.cmd_setoption(f"setoption name Elo value {mover}")
    if opponent != mover:
        engine.cmd_setoption(f"setoption name OppoElo value {opponent}")
    fen = board.root().fen(en_passant="fen")
    moves = [m.uci() for m in board.move_stack]
    engine.cmd_position("position fen " + fen + (" moves " + " ".join(moves) if moves else ""))
    # Upstream silently retains its last board on malformed input.
    assert engine.board.fen(en_passant="fen") == board.fen(en_passant="fen")
    assert engine.board.move_stack == board.move_stack and len(engine.history) == len(moves) + 1

    row = dict(line=dict(fen=fen, moves=moves), mover=mover, opponent=opponent)

    def capture_model(module, inputs, outputs):
        tokens, own, other = inputs
        assert (own.item(), other.item()) == (mover, opponent)
        assert tokens.shape == (1, 64, 97) and outputs[0].shape == (1, 4352)
        row.update(tokens=encode(tokens), logits=encode(outputs[0]))

    def capture_policy(masked, temperature, top_p):
        assert temperature == top_p == 1.0
        probs = torch.softmax(masked / temperature, dim=-1)
        illegal = torch.isneginf(masked)
        assert torch.isfinite(probs).all() and torch.all(probs[illegal] == 0)
        indices = {engine._move_from_index(idx).uci(): idx
                   for idx in torch.where(~illegal)[0].tolist()}
        assert len(indices) == (~illegal).sum().item()
        assert indices.keys() == {move.uci() for move in board.legal_moves}
        row.update(indices=indices, probs={move: probs[idx].item() for move, idx in indices.items()})
        raise BeforeDraw  # Skip random sampling and the unrelated WDL pass.

    with engine.model.register_forward_hook(capture_model), patch.object(uci, "sample_from_logits", capture_policy):
        try:
            engine.score_moves()
        except BeforeDraw:
            return row
    raise ValueError("Missing policy")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with assertions enabled")
    work, count = Path(sys.argv[1]), int(sys.argv[2])
    assert count >= 20
    checkpoint = work / "Maia" / "maia3-5m.pt"
    with checkpoint.open("rb") as f:
        assert hashlib.file_digest(f, "sha256").hexdigest() == "ba14208b2992d85502f5fb501934abf6aaaeb355e9f3fdf90e326911f562524f"
    cfg = uci.parse_args(["--model", "maia3-5m", "--checkpoint-path", str(checkpoint),
                          "--local-files-only", "--device", "cpu", "--no-use-amp", "--use-uci-history", "--multipv", "1"])
    engine = uci.Maia3UCIEngine(cfg)
    engine.ensure_model_loaded()
    with (work / f"reference-{count}.jsonl").open("x") as out:
        for i, board in enumerate(corpus(count)):
            print(json.dumps(reference(engine, board, i), allow_nan=False), file=out)
