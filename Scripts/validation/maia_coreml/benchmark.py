"""Run with WORK/Maia/venv/bin/python -I -B benchmark.py WORK [--python-only].

Measure whole subprocess replies, including pipes, legal replay and sampling.
UCI also checks the checkpoint on startup and scores one candidate's WDL
per request. Swift uses a precompiled policy. OS caches are not flushed.
"""
import argparse
import json
import os
from pathlib import Path
import random
import signal
from statistics import median
import subprocess
import tempfile
from time import perf_counter_ns
import zipfile

import chess


def requests():
    rng = random.Random(32915)
    board = chess.Board()
    for i in range(101):
        while board.ply() < 7:
            board.push(rng.choice(list(board.legal_moves)))
        recent = board.copy(stack=7)
        fen = recent.root().fen(en_passant="fen")
        moves = [m.uci() for m in recent.move_stack]
        elo = [600, 1000, 1500, 2000, 2400][i % 5]
        swift = json.dumps({"line": {"fen": fen, "moves": moves}, "mover": elo, "opponent": elo})
        uci = f"position fen {fen} moves {' '.join(moves)}\ngo nodes 1"
        yield elo, swift, uci, {m.uci() for m in board.legal_moves}
        board.push(rng.choice(list(board.legal_moves)))
        if board.is_game_over() or board.ply() >= 48:
            board.reset()


def timeout(*_):
    raise TimeoutError("No reply within 90 s")


def measure(command, cases, python):
    env = {"PATH": "/usr/bin:/bin", "HOME": str(Path.home()), "LANG": "en_US.UTF-8",
           "PYTHONNOUSERSITE": "1", "HF_HUB_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1"}
    elapsed = []
    start = perf_counter_ns()
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          text=True, env=env) as engine:
        def send(line):
            print(line, file=engine.stdin, flush=True)

        def read():
            line = engine.stdout.readline()
            if not line:
                raise EOFError("Unexpected engine exit")
            return line.strip()

        try:
            signal.alarm(90)
            if python:
                send("uci")
                while read() != "uciok":
                    pass
                send("ucinewgame\nsetoption name Temperature value 1.0\nsetoption name MultiPV value 1")
            for elo, swift, uci, legal in cases:
                signal.alarm(90)
                if elapsed:
                    start = perf_counter_ns()
                if python:
                    send(f"setoption name Elo value {elo}\nisready")
                    if read() != "readyok":
                        raise ValueError("Bad readiness response")
                    send(uci)
                    if not read().startswith("info depth 1 multipv 1 "):
                        raise ValueError("Missing policy line")
                    reply = read().removeprefix("bestmove ")
                else:
                    send(swift)
                    reply = read()
                elapsed.append((perf_counter_ns() - start) / 1e6)
                if reply not in legal:
                    raise ValueError("Illegal reply")
            engine.stdin.close()
            _, status, usage = os.wait4(engine.pid, 0)
            engine.returncode = os.waitstatus_to_exitcode(status)
            if engine.returncode:
                raise ChildProcessError(engine.returncode)
            return elapsed[0], elapsed[1:], usage.ru_maxrss
        except BaseException:
            engine.kill()
            raise
        finally:
            signal.alarm(0)


def sizes(work, entries):
    total = 0
    with tempfile.TemporaryFile() as output:
        with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
            for entry in entries:
                for path in sorted(entry.rglob("*")) if entry.is_dir() else [entry]:
                    if path.is_file():
                        archive.write(path, path.relative_to(work))
                        total += path.stat().st_size
        return total, output.tell()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("work", type=Path)
    parser.add_argument("--python-only", action="store_true")
    args = parser.parse_args()
    if os.uname().sysname != "Darwin":
        parser.error("Requires macOS (ru_maxrss in bytes)")
    signal.signal(signal.SIGALRM, timeout)
    work = args.work.resolve()
    maia = work / "Maia"
    commands = {"python": [maia / "maia3-uci"]}
    packages = {"python": [maia]}
    if not args.python_only:
        commands["swift"] = [work / "policy", work / "Maia.mlmodelc", "--sample"]
        packages["swift"] = [work / "policy", work / "Maia.mlmodelc", maia / "LICENSE",
                             maia / "MODEL.md", maia / "source.tar.gz"]
    cases = list(requests())
    runs = {name: [] for name in commands}
    for i in range(5):
        for name in reversed(commands) if i % 2 else commands:
            runs[name].append(measure(commands[name], cases, name == "python"))
    for name, trials in runs.items():
        cold, warm, rss = zip(*trials)
        times = sorted(t for trial in warm for t in trial)
        raw, zipped = sizes(work, packages[name])
        print(name, json.dumps(dict(package_bytes=raw, zip_bytes=zipped,
                                    cold_ms=cold, cold_median_ms=median(cold),
                                    warm_count=len(times), warm_median_ms=median(times),
                                    warm_p95_ms=times[len(times) * 95 // 100 - 1],
                                    peak_rss_bytes=rss, max_rss_bytes=max(rss))))


if __name__ == "__main__":
    main()
