"""Compare Murphy 2 and random picks using first answers in a local Library.murphy.sqlite cache."""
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

    def add(self, answer):
        self.count += 1
        self.forecast_sum += answer["forecast"]
        self.misses += answer["miss"]
        # The exercise grade can include mistakes on later moves.
        grade = answer.get("appGrade")
        self.app_misses += grade == "miss"
        self.app_graded += grade in ("sound", "miss")
        move = answer.get("firstMoveGrade")
        self.move_misses += move == "miss"
        self.move_graded += move in ("sound", "miss")


def groups(records, picks=None):
    bins = {"sound": {}, "miss": {}}
    for (record,) in records:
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
        bins[original].setdefault(decile, Group()).add(answer)
        # A forecast alone does not mean the planner had a choice.
        arm = answer.get("arm")
        if picks is not None and original == "sound" and arm in picks:
            picks[arm].add(answer)
    return bins


def comparison(picks):
    lines = ["Good game moves · Misses on first tries",
             "Selection      Misses/tries   Miss rate   Mean forecast   App first-move misses/graded"]
    for arm, label in (("murphy", "Murphy picks"), ("random", "Random picks")):
        group = picks[arm]
        if not group.count:
            lines.append(f"{label:<14} No first tries.")
            continue
        tries = f"{group.misses}/{group.count}"
        lines.append(f"{label:<14} {tries:>12} {group.misses / group.count:>11.2%} "
                     f"{group.forecast_sum / group.count:>15.2%}   {group.move_misses}/{group.move_graded}")
    murphy, random = picks["murphy"], picks["random"]
    if murphy.count and random.count:
        gap = murphy.misses / murphy.count - random.misses / random.count
        lines.append(f"Murphy minus random {100 * gap:+.2f} percentage points.")
    return lines


def bands(bins):
    lines = []
    for original, title in (("sound", "Good game moves"), ("miss", "Past mistakes")):
        lines.extend(["", title])
        if not bins[original]:
            lines.append("No first tries.")
            continue
        lines.append("Forecast band   Count   Mean forecast   Misses   Miss rate   "
                     "App misses/graded   App first-move misses/graded")
        for decile, group in sorted(bins[original].items()):
            band = f"[{decile * 10}%, {decile * 10 + 10}%" + ("]" if decile == 9 else ")")
            lines.append(f"{band:<14} {group.count:>6} {group.forecast_sum / group.count:>15.2%} "
                         f"{group.misses:>8} {group.misses / group.count:>11.2%}   "
                         f"{group.app_misses}/{group.app_graded:<16} {group.move_misses}/{group.move_graded}")
    return lines


def report(path):
    lines = ["First tries only · 200,000 nodes per position · A miss loses at least 10 points of win chance."]
    with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        if db.execute("PRAGMA application_id").fetchone()[0] != 0x4D555231:
            raise ValueError("Expected a Murphy cache")
        tables = {name for (name,) in db.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
        if not tables.intersection({"answers2", "answers"}):
            raise ValueError("Missing answers")
        if "answers2" in tables:
            picks = {"murphy": Group(), "random": Group()}
            bins = groups(db.execute("SELECT record FROM answers2"), picks)
            lines.extend(["", "Murphy 2", *comparison(picks), ""])
            lines.append("Murphy 2 forecast bands · Includes first tries outside the comparison")
            lines.extend(bands(bins))
        if "answers" in tables:
            bins = groups(db.execute("SELECT record FROM answers"))
            lines.extend(["", "Murphy 1 trial", *bands(bins)])
    return "\n".join(lines)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cache", type=Path)
    try:
        print(report(parser.parse_args().cache))
    except (sqlite3.Error, OSError, ValueError, TypeError):
        parser.exit(1, "Could not read a valid Murphy cache.\n")
