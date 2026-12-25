"""Rebuild the public reply-time counts from the Lichess CC0 standard export.

https://database.lichess.org/ permits reuse of the archives. Use only the
checksummed 16 MiB prefix of January 2025. This requires Python 3 and zstd.

curl --fail --location --range 0-16777215 --max-filesize 16777216 \
    https://database.lichess.org/standard/lichess_db_standard_rated_2025-01.pgn.zst \
    -o /tmp/lichess-prefix.zst
python3 Scripts/validation/public_sparring_times.py /tmp/lichess-prefix.zst --write

Omit --write to verify the committed table. No engine or game library is used.
"""
import argparse
from collections import Counter, defaultdict
import hashlib
from itertools import product
from pathlib import Path
import re
import subprocess

CHECKSUM = "6420cf36861ef9b067e3e1af92126f3b9fef87931ef7425ec3aa91b723d6352d"
CONTROLS = [(60, 0), (180, 2), (600, 0), (600, 5), (900, 10)]
TARGET = Path(__file__).resolve().parents[2] / "Sources/TrainerCore/PublicSparringTimes.swift"
CLOCK = re.compile(rb"\[%clk (\d):([0-5]\d):([0-5]\d)\]")
TAG = re.compile(rb'\[(\w+) "(.*?)"\]')
MOVE = re.compile(rb"\b\d+\.{1,3} ")
MINIMUM = 12


def games(prefix):
    # A range may finish partway through a frame. Check its exact bytes first
    # and process only whole records, stopping before the last partial record.
    if prefix.stat().st_size != 1 << 24 or hashlib.sha256(prefix.read_bytes()).hexdigest() != CHECKSUM:
        raise ValueError("Expected the pinned January 2025 public archive prefix.")
    controls = {f"{b}+{i}".encode(): (b, i) for b, i in CONTROLS}
    with subprocess.Popen(["zstd", "-dc", "--", str(prefix)], stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as process:
        tags = {}
        for line in process.stdout:
            if line.startswith(b"["):
                match = TAG.fullmatch(line.rstrip())
                if match:
                    tags[match[1]] = match[2]
            elif line.startswith(b"1. "):
                control = controls.get(tags.get(b"TimeControl"))
                result = tags.get(b"Result")
                if (control and result in (b"1-0", b"0-1", b"1/2-1/2")
                        and tags.get(b"Termination") in (b"Normal", b"Time forfeit")
                        and tags.get(b"WhiteTitle") != b"BOT" and tags.get(b"BlackTitle") != b"BOT"
                        and line.endswith(b" " + result + b"\n")):
                    clocks = CLOCK.findall(line)
                    if clocks and len(clocks) == len(MOVE.findall(line)):
                        yield control, (int(tags[b"WhiteElo"]), int(tags[b"BlackElo"])), clocks
                tags = {}
        if process.wait() not in (0, 1) or tags.get(b"Event") is None:
            raise ValueError("Failed to decompress through the final partial record.")


def observations(control, ratings, clocks):
    base, increment = control
    for side, elo in enumerate(ratings):
        band = 0 if elo < 1400 else 1 if elo < 1800 else 2
        prior = None
        for ply in range(side, len(clocks), 2):
            move = ply // 2 + 1
            hours, minutes, seconds = clocks[ply]
            time = int(hours) * 3600 + int(minutes) * 60 + int(seconds)
            before, prior = prior, None
            if time <= 0 or time > base + move * increment:
                continue
            if before is not None and time > before + increment:
                continue
            prior = time
            # As in TimeUse, omit first charges, breaks in the clock series
            # and the final ply if the server could omit the increment.
            if before is None or time < increment or (increment and ply + 1 == len(clocks)):
                continue
            phase = 0 if move <= 10 else 1 if move <= 25 else 2
            yield (control, band, phase, before * 5 <= base), before + increment - time


def pooled(rows, control, band, phase, pressure):
    # Retain speed and pressure. Merge sparse cells across neighboring phases
    # in the same skill band before widening to other bands.
    counts = Counter()
    peers = sorted(product(range(3), repeat=2), key=lambda x: (abs(x[0] - band), abs(x[1] - phase)))
    for other_band, other_phase in peers:
        counts.update(rows[control, other_band, other_phase, pressure])
        if sum(counts.values()) >= MINIMUM:
            return counts
    raise ValueError("Too few observations in a control and pressure group.")


def generate(prefix):
    rows, usable, moves = defaultdict(Counter), Counter(), Counter()
    for control, ratings, clocks in games(prefix):
        before = moves[control]
        for key, seconds in observations(control, ratings, clocks):
            rows[key][seconds] += 1
            moves[control] += 1
        if moves[control] > before:
            usable[control] += 1
    budgets = [base + 40 * inc for base, inc in CONTROLS]
    lines = [f"    private static let budgets = {budgets}", "    private static let rows: [[Int]] = ["]
    for control in CONTROLS:
        base, inc = control
        print(f"{base}+{inc}  {usable[control]} public games  {moves[control]} clock charges")
        lines.append(f"        // {base}+{inc}")
        for band, phase, pressure in product(range(3), range(3), (False, True)):
            counts = pooled(rows, control, band, phase, pressure)
            bins = [str(counts[n]) for n in range(max(counts) + 1)]
            lines.append("        [" + ",".join(bins) + "],")
    lines.append("    ]")
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("prefix", type=Path)
    parser.add_argument("--write", action="store_true")
    args = parser.parse_args()
    old = TARGET.read_text()
    start = old.index("    // BEGIN COUNTS\n") + len("    // BEGIN COUNTS\n")
    end = old.index("    // END COUNTS", start)
    new = old[:start] + generate(args.prefix) + "\n" + old[end:]
    if args.write:
        TARGET.write_text(new)
    elif old != new:
        raise SystemExit("Public fallback counts differ.")


if __name__ == "__main__":
    main()
