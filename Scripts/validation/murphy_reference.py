"""Generate local parity and timing inputs with the Murphy v1.0 CLI implementation.

Put the pinned Lichess prefix from docs/architecture.md in
.build/murphy/lichess-prefix.zst and run from the repo root

    cd .build/murphy
    git clone --branch v1.0 --depth 1 https://github.com/khalalw/murphy-chess reference
    uv venv --python 3.12
    uv pip sync reference/requirements.txt
    PYTHONPATH=reference .venv/bin/python ../../Scripts/validation/murphy_reference.py
"""
import hashlib
import io
import json
from pathlib import Path
import random
import subprocess
import tomllib
from unittest.mock import patch

import chess.engine
import chess.pgn
import zstandard

from murphy import frozen, positions, predict, source
from public_sparring_times import CHECKSUM

ELEPHANT = "d2d4 d7d5 c2c4 e7e6 b1c3 g8f6 c1g5 b8d7 c4d5 e6d5".split()


def samples(lines, config):
    # Use Murphy's training filters, then take one position per color.
    rng = random.Random(config["seed"])
    count = 0
    for block in source.game_blocks(lines):
        if b"%eval" not in block or b"%clk" not in block:
            continue
        game = source.parse_game(block, config["source"])
        if not game:
            continue
        game_id, _, ratings, initial, increment, text = game
        pgn = chess.pgn.read_game(io.StringIO(text))
        result = pgn.headers["Result"]
        if pgn.errors or result not in ("1-0", "0-1", "1/2-1/2"):
            continue
        rows = positions.sample_positions(text, game_id, ratings, initial, increment, config["positions"], rng)
        choices = [[row["ply"] - 1 for row in rows if row["ply"] % 2 == color]
                   for color in (chess.WHITE, chess.BLACK)]
        if not all(choices):
            continue
        moves = [move.uci() for move in pgn.mainline_moves()]
        player = "white" if count % 2 == 0 else "black"
        completed = dict(moves=moves, white=ratings[chess.WHITE], black=ratings[chess.BLACK],
                         player=player, result=result, timeControl=f"{initial}+{increment}")
        yield completed, [rng.choice(options) for options in choices]
        count += 1
        if count == 100:
            return
    raise ValueError("Expected at least 100 sampled games")


def reference(moves, white, black):
    # Record the CLI's actual legal policy, raw root scores and seven inputs.
    row = dict(moves=moves, white=white, black=black, searches=[])
    analyse, maia = chess.engine.UciProtocol.analyse, predict._maia

    def distribution(*args):
        legal, probabilities = maia(*args)
        row["policy"] = dict(zip(legal, probabilities, strict=True))
        return legal, probabilities

    async def search(engine, board, *args, **kwargs):
        info = await analyse(engine, board, *args, **kwargs)
        score = info["score"].pov(board.turn)
        row["searches"].append(dict(move=info["pv"][0].uci(), cp=score.score(), mate=score.mate()))
        return info

    board = chess.Board()
    for move in moves:
        board.push_uci(move)
    ratings = {chess.WHITE: white, chess.BLACK: black}
    with (
        patch.object(chess.engine.UciProtocol, "analyse", search),
        patch.object(predict, "_maia", distribution),
        patch.object(frozen, "predict", wraps=frozen.predict) as classifier,
    ):
        row["forecast"] = predict.predict(board.fen(), ratings[board.turn], ratings[not board.turn], moves=moves)
    row["inputs"] = classifier.call_args.args[1][frozen.FEATURES].iloc[0].tolist()
    return row


def main():
    revision = subprocess.check_output(["git", "-C", predict.ROOT, "rev-parse", "HEAD"], text=True)
    if revision.strip() != "e779dc59abe0146a5b84497fca30f4ea84040fcb":
        raise ValueError("Expected Murphy v1.0")
    prefix = Path("lichess-prefix.zst")
    if hashlib.sha256(prefix.read_bytes()).hexdigest() != CHECKSUM:
        raise ValueError("Expected the January 2025 Lichess CC0 prefix")
    config = tomllib.loads((predict.ROOT / "config.toml").read_text())
    with zstandard.open(prefix, "rb") as stream:
        games = list(samples(io.BufferedReader(stream), config))
    with open("games.jsonl", "w") as output:
        for game, _ in games:
            print(json.dumps(game), file=output)
    with open("reference.jsonl", "w") as output:
        for rating in (1000, 1500, 2000):
            row = reference(ELEPHANT, rating, rating)
            print(f"Elephant Trap {rating} {row['forecast']:.2%}", flush=True)
            print(json.dumps(row), file=output)
        for game, plies in games:
            for ply in plies:
                row = reference(game["moves"][:ply], game["white"], game["black"])
                print(json.dumps(row), file=output, flush=True)


if __name__ == "__main__":
    main()
