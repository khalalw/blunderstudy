#!/usr/bin/env python3
"""Check LLVM line coverage for the native targets and save relative paths only."""
import argparse
import json
from pathlib import Path
import sys


# Measure production code in a clean offline build.
FLOORS = {"App": 35, "Sources/TrainerCore": 84, "ChessCore/src": 93}
# HistoryCleanup is a standalone executable. Samples contains static data
# for which Swift may not emit a line table.
UNMEASURED = {"Sources/HistoryCleanup/main.swift", "Sources/TrainerCore/Samples.swift"}


def measure(root, swift, rust):
    files = {}
    for folder, pattern in (("App", "*.swift"), ("Sources", "*.swift"), ("ChessCore/src", "*.rs")):
        for path in (root / folder).rglob(pattern):
            if path.name != "RustBuild.generated.swift":
                files[path.relative_to(root).as_posix()] = None

    for report in (swift, rust):
        for group in report["data"]:
            for entry in group["files"]:
                path = Path(entry["filename"]).resolve()
                if not path.is_relative_to(root):
                    continue
                name = path.relative_to(root).as_posix()
                if name not in files:
                    continue
                lines = entry["summary"]["lines"]
                covered, count = lines["covered"], lines["count"]
                if files[name] is not None or not 0 <= covered <= count:
                    raise ValueError("Duplicate file or invalid LLVM line counts")
                if count:
                    files[name] = {"covered": covered, "count": count}
    return files


def summarize(files):
    print("## Line coverage\n")
    print("| Source | Covered | Executable | Coverage | Minimum | Result |")
    print("| --- | ---: | ---: | ---: | ---: | --- |")
    passed = True
    for folder, floor in FLOORS.items():
        rows = [v for path, v in files.items() if path.startswith(folder + "/") and v]
        covered = sum(row["covered"] for row in rows)
        count = sum(row["count"] for row in rows)
        ok = count > 0 and 100 * covered >= floor * count
        percent = f"{covered / count:.2%}" if count else "unmeasured"
        print(f"| {folder} | {covered} | {count} | {percent} | {floor}% | {'Pass' if ok else 'Fail'} |")
        passed &= ok
    missing = {name for name, value in files.items() if value is None}
    print("\nSwift and Rust exclude test sources and dependencies.")
    print(f"The line-coverage artifact lists {len(missing)} unmeasured files as null.")
    if missing - UNMEASURED:
        print("Missing production files in coverage report:", ", ".join(sorted(missing - UNMEASURED)))
        return False
    return passed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("swift", type=Path)
    parser.add_argument("rust", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    files = measure(Path.cwd(), json.loads(args.swift.read_bytes()), json.loads(args.rust.read_bytes()))
    args.output.write_text(json.dumps(files, indent=2, sort_keys=True) + "\n")
    return summarize(files)


if __name__ == "__main__":
    sys.exit(0 if main() else 1)
