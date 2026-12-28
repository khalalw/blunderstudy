"""Compare Murphy 1 forecasts with first answers in a local Library.murphy.sqlite cache."""
import argparse
from contextlib import closing
from dataclasses import dataclass
import json
from pathlib import Path
import sqlite3


@dataclass
class Group:
    count: int = 0
    forecast_sum: float = 0
    misses: int = 0
    app_misses: int = 0
    app_graded: int = 0
    move_misses: int = 0
    move_graded: int = 0


def groups(path):
    bins = {"sound": {}, "miss": {}}
    with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        if db.execute("PRAGMA application_id").fetchone()[0] != 0x4D555231:  # MUR1
            raise ValueError("Expected a Murphy 1 cache")
        for (record,) in db.execute("SELECT record FROM answers"):
            answer = json.loads(record)
            if not isinstance(answer, dict):
                raise ValueError("Invalid answer")
            original = answer.get("original")
            if (answer.get("nodes") != 200_000 or answer.get("first") is not True
                    or original not in bins or answer.get("disputed")):
                continue
            forecast, miss = answer.get("forecast"), answer.get("miss")
            if type(forecast) not in (int, float) or not 0 <= forecast <= 1 or not isinstance(miss, bool):
                raise ValueError("Invalid first answer")
            decile = min(9, int(10 * forecast))
            group = bins[original].setdefault(decile, Group())
            group.count += 1
            group.forecast_sum += forecast
            group.misses += miss
            # The exercise grade can include mistakes on later moves.
            grade = answer.get("appGrade")
            group.app_misses += grade == "miss"
            group.app_graded += grade in ("sound", "miss")
            move = answer.get("firstMoveGrade")
            group.move_misses += move == "miss"
            group.move_graded += move in ("sound", "miss")
    return bins


def report(path):
    bins = groups(path)
    lines = ["Murphy 1 · First tries only · 200,000 nodes per position · A miss loses at least 10 points of win chance."]
    for original, title in (("sound", "Good game moves"), ("miss", "Past mistakes")):
        lines.extend(["", title])
        if not bins[original]:
            lines.append("No first tries.")
            continue
        lines.append("Forecast band   Count   Mean forecast   Murphy misses   Miss rate   "
                     "App misses/graded   App first-move misses/graded")
        for decile, group in sorted(bins[original].items()):
            band = f"[{decile * 10}%, {decile * 10 + 10}%" + ("]" if decile == 9 else ")")
            lines.append(f"{band:<14} {group.count:>6} {group.forecast_sum / group.count:>15.2%} "
                         f"{group.misses:>15} {group.misses / group.count:>11.2%}   "
                         f"{group.app_misses}/{group.app_graded:<16} {group.move_misses}/{group.move_graded}")
    return "\n".join(lines)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cache", type=Path)
    try:
        print(report(parser.parse_args().cache))
    except (sqlite3.Error, OSError, ValueError, TypeError):
        parser.exit(1, "Could not read a valid Murphy 1 cache.\n")
