#!/usr/bin/env python3
"""Probe a disposable copy of HEAD. Requires fixtures from the Release startup test.

Run at the repository root after bash Scripts/build-core.sh, in a fresh results directory.
mkdir -p .build/investigation
STARTUP_EXPORT="$PWD/.build/investigation/fixtures" MEASURE_STARTUP=matrix swift test -c release --disable-automatic-resolution --no-parallel --filter syntheticStartupPerformance
python3 Scripts/validation/startup.py --practice > .build/investigation/app.jsonl
The JSON lines use milliseconds since before process creation, bytes and counts.
Use --practice for the first interactive drill (includes normal puzzle lead-in).
Use --early-practice separately to press Return at first board display, before Today is ready.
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
    info.update(CFBundleIdentifier="local.startup-probe." + uuid.uuid4().hex, LSUIElement=True)
    plist.write_bytes(plistlib.dumps(info))
    app = folder / "App"
    shutil.copy(Path(__file__).with_name("StartupProbe.swift"), app)

    def replace(name, old, new):
        path = app / (name + ".swift")
        src = path.read_text()
        if src.count(old) != 1:
            raise RuntimeError(f"Check startup instrumentation in {name}: {old}")
        path.write_text(src.replace(old, new))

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
    replace("TodayStart", "training = true\n                } else {\n                    launch = nil",
            'StartupProbe.mark("daily"); training = true\n                } else {\n                    launch = nil')
    replace("StartView", "let latest = manual ? nil : recent",
            'let _ = StartupProbe.count("layouts")\n            let latest = manual ? nil : recent')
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
    if name not in NAMES or source.resolve() != source or not source.is_file():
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


def launch(binary, name, practice=False, capture=None, early=False):
    clock = ctypes.CDLL(None).clock_gettime_nsec_np
    clock.restype = ctypes.c_uint64
    with tempfile.TemporaryDirectory(prefix="startup-home-") as home:
        support = Path(home) / "Library/Application Support/Blunderstudy"
        support.mkdir(parents=True)
        shutil.copyfile(fixture(name), support / "Library.sqlite")
        env = dict(HOME=home, CFFIXED_USER_HOME=home, PATH="/usr/bin:/bin")
        if practice or early:
            env["PROBE_PRACTICE"] = "1"
        if early:
            env["PROBE_EARLY"] = "1"
        if capture:
            env["PROBE_CAPTURE"] = str(RESULTS / (name + "-" + capture + ".png"))
        command = [binary, "-appearance", capture or "Light", "-ApplePersistenceIgnoreState", "YES"]
        env["PROBE_START"] = str(clock(8))  # Darwin CLOCK_UPTIME_RAW, shared across processes.
        data = subprocess.check_output(command, env=env, timeout=240)
        row = json.loads(data)
        if (practice or early) and "button" not in row:
            raise RuntimeError("Return did not activate Start practice")
        return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--practice", action="store_true")
    mode.add_argument("--early-practice", action="store_true")
    parser.add_argument("--capture", action="store_true", help="Inspect light and dark windows outside timing")
    parser.add_argument("--workloads", nargs="+", choices=NAMES, default=SIZES)
    args = parser.parse_args()
    for name in args.workloads:
        verify_export(name)
    with tempfile.TemporaryDirectory(prefix="startup-build-") as build_dir:
        folder = Path(build_dir)
        with subprocess.Popen(["git", "archive", "HEAD"], stdout=subprocess.PIPE) as archive:
            subprocess.run(["tar", "-xf", "-", "-C", folder], stdin=archive.stdout, check=True)
            if archive.wait() != 0:
                raise RuntimeError("Cannot export HEAD")
        binary = build(folder)
        for name in args.workloads:
            if args.capture:
                for appearance in ("Light", "Dark"):
                    print(name, appearance, launch(binary, name, True, appearance), file=sys.stderr)
            launch(binary, name, args.practice, early=args.early_practice)  # Discard one warm-up process.
            for index in range(21):
                row = launch(binary, name, args.practice, early=args.early_practice)
                print(json.dumps(dict(row, name=name, sample=index + 1)), flush=True)


if __name__ == "__main__":
    main()
