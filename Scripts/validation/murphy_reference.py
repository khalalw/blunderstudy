"""Generate local parity and timing inputs with the Murphy v1.0 or v2.0 CLI.

Put the pinned Lichess prefix from docs/architecture.md in
.build/murphy2/lichess-prefix.zst and run from the repo root.
For the previous trial use .build/murphy and --branch v1.0 instead.

    cd .build/murphy2
    git clone --branch v2.0 --depth 1 https://github.com/khalalw/murphy-chess reference
    uv venv --python 3.12.16
    uv pip sync reference/requirements.txt
    PYTHONPATH=reference .venv/bin/python ../../Scripts/validation/murphy_reference.py
"""
from concurrent.futures import ProcessPoolExecutor
from contextlib import contextmanager, nullcontext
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

from murphy import frozen, policy, positions, predict, source
from public_sparring_times import CHECKSUM

ELEPHANT = "d2d4 d7d5 c2c4 e7e6 b1c3 g8f6 c1g5 b8d7 c4d5 e6d5".split()


def samples(lines, config, target):
    # Use Murphy's training filters, then take one position per color.
    rng = random.Random(config["seed"])
    seen = set()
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
        choices = [[row for row in rows if row["ply"] % 2 == color and key(row) not in seen]
                   for color in (chess.WHITE, chess.BLACK)]
        if not all(choices):
            continue
        moves = [move.uci() for move in pgn.mainline_moves()]
        player = "white" if count % 2 == 0 else "black"
        completed = dict(moves=moves, white=ratings[chess.WHITE], black=ratings[chess.BLACK],
                         player=player, result=result, timeControl=f"{initial}+{increment}")
        selected = [rng.choice(options) for options in choices]
        seen.update(key(row) for row in selected)
        yield completed, [row["ply"] - 1 for row in selected]
        count += 1
        if count == target:
            return
    raise ValueError(f"Expected at least {target} sampled games")


def key(row):
    # Ignore halfmove and fullmove counters, as in Maia's parity corpus.
    return row["fen"].rsplit(" ", 2)[0]


@contextmanager
def observe_networks(row):
    from murphy import fast

    encode, forecast = policy._tokens, fast.predict

    def tokens(histories):
        # Check all input bits without saving the full tensors.
        batch = encode(histories)
        row["tokensSHA256"] = hashlib.sha256(batch.astype("<f4", copy=False).tobytes()).hexdigest()
        return batch

    def capture(module, inputs, output):
        row["logit"] = output.item()

    def observed(loaded, boards, ratings):
        with loaded[0].register_forward_hook(capture):
            return forecast(loaded, boards, ratings)

    with patch.object(policy, "_tokens", tokens), patch.object(fast, "predict", observed):
        yield


def reference(request):
    # Observe the CLI's actual legal policy, raw root scores and tree inputs.
    moves, white, black, v2 = request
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
        observe_networks(row) if v2 else nullcontext(),
    ):
        row["forecast"] = predict.predict(board.fen(), ratings[board.turn], ratings[not board.turn], moves=moves)
    features = frozen.FEATURES_V2 if v2 else frozen.FEATURES
    row["inputs"] = classifier.call_args.args[1][features].iloc[0].tolist()
    return row


def main():
    revision = subprocess.check_output(["git", "-C", predict.ROOT, "rev-parse", "HEAD"], text=True)
    v2 = revision.strip() == "1548dd179e87cb66590ab055e04431dba9975d9e"
    if not v2 and revision.strip() != "e779dc59abe0146a5b84497fca30f4ea84040fcb":
        raise ValueError("Expected Murphy v1.0 or v2.0")
    subprocess.run(["git", "-C", predict.ROOT, "diff", "--exit-code", "--quiet", "HEAD"], check=True)
    prefix = Path("lichess-prefix.zst")
    if hashlib.sha256(prefix.read_bytes()).hexdigest() != CHECKSUM:
        raise ValueError("Expected the January 2025 Lichess CC0 prefix")
    config = tomllib.loads((predict.ROOT / "config.toml").read_text())
    with zstandard.open(prefix, "rb") as stream:
        games = list(samples(io.BufferedReader(stream), config, 500 if v2 else 100))
    with open("games.jsonl", "w") as output:
        for game, _ in games:
            print(json.dumps(game), file=output)
    with open("reference.jsonl", "w") as output:
        requests = [(ELEPHANT, r, r, v2) for r in (1000, 1500, 2000)]
        requests.extend((g["moves"][:ply], g["white"], g["black"], v2)
                        for g, plies in games for ply in plies)
        with ProcessPoolExecutor(max_workers=3) as pool:
            for index, row in enumerate(pool.map(reference, requests)):
                if index < 3:
                    print(f"Elephant Trap {row['white']} {row['forecast']:.2%}", flush=True)
                print(json.dumps(row, allow_nan=False), file=output, flush=True)


if __name__ == "__main__":
    main()
