#!/usr/bin/env python3
"""Probe a disposable copy of HEAD. Requires fixtures from the Release startup test.

Run at the repository root after bash Scripts/build-core.sh, in a fresh results directory.
mkdir -p .build/investigation
STARTUP_EXPORT="$PWD/.build/investigation/fixtures" MEASURE_STARTUP=matrix swift test -c release --disable-automatic-resolution --no-parallel --filter syntheticStartupPerformance
python3 Scripts/validation/startup.py --practice > .build/investigation/app.jsonl
The JSON lines use milliseconds since before process creation, bytes and counts.
Use --practice for the first interactive drill (includes normal puzzle lead-in).
Use --early-practice to press Return at first board display, before Today is ready.
Use --after-starter to include the reference database from one bundled puzzle visit.
Set STARTUP_BASELINE to a trusted local commit for paired, alternating launches with HEAD.
The original CPU/RSS/maxGap fields stop before Return. practice.* and throughGap extend
through the first interactive drill. Planning timers sum all calls and nest, including
reportMS inside recommendationsMS inside queueMS. Missing counters are zero.
"""
import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import uuid

RESULTS = Path(".build/investigation").resolve()
SIZES = ("empty", "small", "medium", "large", "many", "stress")
NAMES = SIZES + ("legacy", "repeat", "varied", "base", "games", "length", "sparse", "half", "dense", "timed", "untimed",
                 "attempts", "observations", "views", "reveals", "notebook", "lab", "thinking", "repertoire", "journal", "cards",
                 "superseded", "fragmented", "compacted")


def build(folder):
    # No developer-specific bundle ID, service aliases, local models or engines.
    plist = folder / "Packaging/Info.plist"
    info = plistlib.loads(plist.read_bytes())
    del info["CFBundleDocumentTypes"]
    info.pop("NSServices", None)
    info.update(CFBundleIdentifier="local.startup-probe." + uuid.uuid4().hex, LSUIElement=True)
    plist.write_bytes(plistlib.dumps(info))
    app = folder / "App"
    shutil.copy(Path(__file__).with_name("StartupProbe.swift"), app)

    def replace(name, old, new, directory=app):
        path = directory / (name + ".swift")
        src = path.read_text()
        if src.count(old) != 1:
            raise RuntimeError(f"Check startup instrumentation in {name}: {old}")
        path.write_text(src.replace(old, new))

    core = folder / "Sources/TrainerCore"
    shutil.copy(Path(__file__).with_name("PlanningProbe.swift"), core)

    def before(name, line, marker):
        replace(name, line, marker + "\n        " + line, core)

    before("DailyPlanner", "let seed = session.seed", """PlanningProbe.add("requests")
        let started = PlanningProbe.ms
        defer {
            PlanningProbe.add("plannerMS", PlanningProbe.ms - started)
            if Task.isCancelled { PlanningProbe.add("cancelledRequests") }
        }""")
    before("DailyPlanner", "let weaknesses = ExampleFocus", "let focusing = PlanningProbe.ms")
    before("DailyPlanner", "func add(_ item: Exercise", 'PlanningProbe.add("focusMS", PlanningProbe.ms - focusing)')
    before("DailyPlanner", "var pool = practice.queue", "let queueStart = PlanningProbe.ms")
    before("DailyPlanner", "let queued = Set(pool)", 'PlanningProbe.add("queueMS", PlanningProbe.ms - queueStart)')
    before("DailyPlanner", "let puzzles = PersonalPuzzles", "let decks = PlanningProbe.ms")
    before("DailyPlanner", "var offered = Set<Exercise>()", 'PlanningProbe.add("decksMS", PlanningProbe.ms - decks)')
    before("DailyPlanner", "var pool = choices.shuffled", """let selection = PlanningProbe.ms
        defer { PlanningProbe.add("selectMS", PlanningProbe.ms - selection) }""")
    before("PracticeSelection", "var recommendations = [", """let recommending = PlanningProbe.ms
        defer { PlanningProbe.add("recommendationsMS", PlanningProbe.ms - recommending) }""")
    before("DailyReports", "return Task.isCancelled ? nil : report", 'PlanningProbe.add("hits")')
    before("DailyReports", "let report = SkillReport(", """PlanningProbe.add("misses")
        if cache.entries.withLock({ $0[pool] != nil }) { PlanningProbe.add("invalidations") }
        let building = PlanningProbe.ms""")
    before("DailyReports", "guard !Task.isCancelled else { return nil }",
           'PlanningProbe.built(since: building, games: items.count)')

    replace("BlunderstudyApp", "@main", "")
    replace("BlunderstudyApp", "setActivationPolicy(.regular)", "setActivationPolicy(.accessory)")
    replace("BlunderstudyApp", "NSApplication.shared.activate()", 'StartupProbe.mark("shell")')
    replace("BlunderstudyApp", "await library.open(", 'StartupProbe.mark("open")\n        await library.open(')
    replace("BlunderstudyApp", "if library.ready, !library.temporary {",
            'StartupProbe.opened(library)\n        if library.ready, !library.temporary {')
    replace("BlunderstudyApp", "attemptedOpen = true", 'StartupProbe.mark("feedback"); attemptedOpen = true')
    replace("BlunderstudyApp", "await connection.restore()", 'await connection.restore(); StartupProbe.mark("engine")')
    replace("BackgroundAnalysis", "summary = result", 'summary = result; if library.ready { StartupProbe.mark("queue") }')
    replace("TodayStart", "if request == .start(.daily) {",
            'if request == .start(.daily) { StartupProbe.mark("startPlan")')
    replace("TodayStart", "await library.beginToday(selection), !Task.isCancelled {",
            'await library.beginToday(selection), !Task.isCancelled { StartupProbe.mark("daily")')
    replace("StartView", "let width = min(460,",
            'let _ = StartupProbe.count("layouts")\n            let width = min(460,')
    replace("StartView", "{ latestPly = $0 }", '{ latestPly = $0 }.onAppear { StartupProbe.mark("appeared") }')
    replace("ReviewBadges", "studies: due.studies.count).replacing(badge)",
            'studies: due.studies.count).replacing(badge)\n                if let badge { StartupProbe.badge(badge.count) }')
    replace("TodayHabit", "habit = result", 'habit = result; StartupProbe.mark("habit")')
    replace("TodayStart", "let selection = await library.todayPlan",
            'if case .preview = request { StartupProbe.count("plans") }\n            let selection = await library.todayPlan')
    replace("TodayStart", "plan = selection", """plan = selection
            if case .preview = request, selection != nil {
                StartupProbe.preview()
            }""")
    replace("TodayStart", "launch = .daily\n                } label:",
            'StartupProbe.mark("button"); launch = .daily\n                } label:')
    replace("ChessBoard", ".focusable(interactive)", """.focusable(interactive)
        .onChange(of: interactive && play != nil, initial: true) {
            if interactive && play != nil { StartupProbe.practice() }
        }""")
    subprocess.run(["bash", "run-mac.sh", "--build-only"], cwd=folder, check=True, stdout=sys.stderr,
                   env=dict(os.environ, BLUNDERSTUDY_SIGNING_IDENTITY="-", BLUNDERSTUDY_PUBLIC_BUILD="0"))
    return folder / ".build/Blunderstudy.app/Contents/MacOS/Blunderstudy"


def fixture(name):
    source = RESULTS / "fixtures" / (name + ".sqlite")
    if name not in (*NAMES, "starter") or source.resolve() != source or not source.is_file():
        raise RuntimeError("Missing or linked synthetic fixture")
    return source


def verify_export(name):
    source = fixture(name)
    digest = hashlib.sha256()
    with source.open("rb") as db:
        for chunk in iter(lambda: db.read(1024 * 1024), b""):
            digest.update(chunk)
    if digest.hexdigest() != source.with_suffix(".sqlite.sha256").read_text().strip():
        raise RuntimeError(f"Regenerate the synthetic export for {name}")


def launch(binary, name, practice=False, capture=None, early=False, idle=False, after_starter=False):
    clock = ctypes.CDLL(None).clock_gettime_nsec_np
    clock.restype = ctypes.c_uint64
    with tempfile.TemporaryDirectory(prefix="startup-home-") as home:
        support = Path(home) / "Library/Application Support/Blunderstudy"
        support.mkdir(parents=True)
        shutil.copyfile(fixture(name), support / "Library.sqlite")
        if after_starter:
            references = support / "References"
            references.mkdir()
            shutil.copyfile(fixture("starter"), references / "puzzles-v1.sqlite")
        env = dict(HOME=home, CFFIXED_USER_HOME=home, PATH="/usr/bin:/bin")
        if practice or early:
            env["PROBE_PRACTICE"] = "1"
        if early:
            env["PROBE_EARLY"] = "1"
        if idle:
            env["PROBE_IDLE"] = "1"
        if capture:
            env["PROBE_CAPTURE"] = str(RESULTS / (name + "-" + capture + ".png"))
        command = [binary, "-appearance", capture or "Light", "-ApplePersistenceIgnoreState", "YES"]
        env["PROBE_START"] = str(clock(8))  # Darwin CLOCK_UPTIME_RAW, shared across processes.
        data = subprocess.check_output(command, env=env, timeout=240)
        row = json.loads(data)
        if after_starter:
            row["afterStarter"] = True
        if (practice or early) and "button" not in row:
            raise RuntimeError("Return did not activate Start practice")
        return row


def export(folder, revision):
    folder.mkdir()
    with subprocess.Popen(["git", "archive", revision], stdout=subprocess.PIPE) as archive:
        subprocess.run(["tar", "-xf", "-", "-C", folder], stdin=archive.stdout, check=True)
        if archive.wait() != 0:
            raise RuntimeError(f"Cannot export {revision}")
    return build(folder)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--practice", action="store_true")
    mode.add_argument("--early-practice", action="store_true")
    mode.add_argument("--idle", action="store_true", help="One 125 s trace per build after settling for 2 s")
    parser.add_argument("--capture", action="store_true", help="Inspect light and dark windows outside timing")
    parser.add_argument("--after-starter", action="store_true", help="Include a saved bundled puzzle visit")
    parser.add_argument("--workloads", nargs="+", choices=NAMES, default=SIZES)
    args = parser.parse_args()
    if args.after_starter:
        verify_export("starter")
    for name in args.workloads:
        verify_export(name)
    with tempfile.TemporaryDirectory(prefix="startup-build-") as build_dir:
        binaries = {}
        baseline = os.getenv("STARTUP_BASELINE")
        if baseline:
            revision = subprocess.check_output(
                ["git", "rev-parse", "--verify", "--end-of-options", baseline + "^{commit}"], text=True).strip()
            binaries["baseline"] = export(Path(build_dir) / "baseline", revision)
        binaries["candidate"] = export(Path(build_dir) / "candidate", "HEAD")
        for name in args.workloads:
            if args.capture:
                for appearance in ("Light", "Dark"):
                    print(name, appearance, launch(binaries["candidate"], name, True, appearance,
                                                   after_starter=args.after_starter), file=sys.stderr)
            if args.idle:
                for label, binary in binaries.items():
                    row = launch(binary, name, idle=True, after_starter=args.after_starter)
                    print(json.dumps(dict(row, build=label, name=name)), flush=True)
                continue
            for index in range(22):
                order = list(binaries) if index % 2 else list(reversed(binaries))
                for label in order:
                    row = launch(binaries[label], name, args.practice, early=args.early_practice,
                                 after_starter=args.after_starter)
                    if index:  # Discard one warm-up process per build and workload.
                        print(json.dumps(dict(row, build=label, name=name, sample=index)), flush=True)


if __name__ == "__main__":
    main()
