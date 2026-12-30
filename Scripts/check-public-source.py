#!/usr/bin/env python3
"""Validate a Git tree and optionally export its files without Git history or local state."""
import argparse
import gzip
import hashlib
import io
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
import tarfile


MANIFEST = "Scripts/public-assets.sha256"
PINNED_ASSETS = {
    "Sources/TrainerCore/murphy-1.json",
    "Tests/TrainerCoreTests/Fixtures/backup-v1-schema-30.blunderstudy",
}
REQUIRED = (MANIFEST, "LICENSE", "THIRD_PARTY_NOTICES.md", ".githooks/commit-msg",
            "CONTRIBUTING.md", "SECURITY.md")
ROOTS = {"App", "ChessCore", "Packaging", "Scripts", "Sources", "Tests", "docs", "Licenses"}
SPECIAL = {
    *REQUIRED, ".gitattributes", ".gitignore", "AGENTS.md", "README.md",
    "Package.resolved", "Package.swift", "run-mac.sh",
    "Scripts/validation/.gitignore",
    "CODE_OF_CONDUCT.md", ".github/pull_request_template.md", ".github/dependabot.yml",
    ".github/ISSUE_TEMPLATE/bug_report.yml", ".github/ISSUE_TEMPLATE/feature_request.yml",
}
SOURCE = {".swift", ".rs", ".txt", ".md", ".toml", ".lock", ".sha256", ".h", ".modulemap",
          ".sh", ".py", ".plist", ".yml", ".yaml"}
ASSET = {".png", ".pdf", ".svg", ".webp", ".pgn", ".wav"}
MOVE_SOUNDS = {"App/MoveSounds/move-self.wav", "App/MoveSounds/capture.wav", "App/MoveSounds/castle.wav"}
PRIVATE = re.compile(
    rb"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----|"
    rb"\b(?:gh[pousr]_|github_pat_|lip_|lio_|dop_v1_|sk-proj-)[A-Za-z0-9_-]{20,}|"
    rb"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b|"
    rb"\bBearer\s+[A-Za-z0-9._~+/-]{25,}|"
    rb"https?://[^/\s:@]+:[^/\s@]+@|"
    rb"/(?:Users|home)/[^/\s]+/", re.I | re.M
)


def permitted(name):
    if name in SPECIAL or name in PINNED_ASSETS:
        return True
    path = PurePosixPath(name)
    if not re.fullmatch(r"[A-Za-z0-9_./+-]+", name) or str(path) != name:
        return False
    if name.startswith(".github/workflows/"):
        return len(path.parts) == 3 and path.suffix in (".yml", ".yaml") and not path.name.startswith(".")
    if path.parts[0] not in ROOTS or any(part.startswith(".") for part in path.parts):
        return False
    if path.suffix == ".pgn":
        return name == "Tests/TrainerCoreTests/Fixtures/reference.pgn"
    if path.suffix == ".wav":
        return name in MOVE_SOUNDS
    return path.suffix in SOURCE | ASSET and path.name != "RustBuild.generated.swift"


def read_tree(staged):
    tree = subprocess.check_output(["git", "write-tree"] if staged else
                                   ["git", "rev-parse", "HEAD^{tree}"]).strip()
    listing = subprocess.check_output(["git", "ls-tree", "-rlz", "--full-tree", tree])
    entries = []
    total = 0
    for record in listing.rstrip(b"\0").split(b"\0"):
        header, raw = record.split(b"\t", 1)
        mode, kind, oid, size = header.split()
        name = raw.decode("ascii", errors="replace")
        if mode not in (b"100644", b"100755") or kind != b"blob" or not permitted(name):
            raise ValueError("Unapproved path or file type: " + ascii(name))
        total += int(size)
        if total > 64 * 1024 * 1024:
            raise ValueError("Source tree exceeds the review limit")
        entries.append((name, mode, oid, int(size)))
    # Request immutable objects, never files in the working directory or symlink targets.
    data = subprocess.check_output(["git", "cat-file", "--batch"],
                                   input=b"".join(oid + b"\n" for _, _, oid, _ in entries))
    stream = io.BytesIO(data)
    files = {}
    for name, mode, oid, size in entries:
        if stream.readline().split() != [oid, b"blob", str(size).encode()]:
            raise ValueError("Missing Git object")
        files[name] = (int(mode, 8) & 0o777, stream.read(size))
        if stream.read(1) != b"\n":
            raise ValueError("Incomplete Git object")
    return files


def validate(files):
    for required in REQUIRED:
        if required not in files:
            raise ValueError("Missing " + required)
    if files[".githooks/commit-msg"][0] != 0o755:
        raise ValueError("Commit hook must be executable")
    assets = []
    for name, (_, data) in sorted(files.items()):
        # A manifest hash verifies the bytes, not the privacy of embedded metadata.
        if PRIVATE.search(data):
            raise ValueError("Review possible private content in " + name)
        if PurePosixPath(name).suffix in ASSET or name in PINNED_ASSETS:
            assets.append(f"{hashlib.sha256(data).hexdigest()}  {name}\n")
        else:
            try:
                data.decode("utf-8")
            except UnicodeDecodeError:
                raise ValueError("Unexpected binary in " + name) from None
            if b"\0" in data:
                raise ValueError("Review possible private content in " + name)
    if "".join(assets).encode() != files[MANIFEST][1]:
        raise ValueError("Review changes to media, the model and fixtures against " + MANIFEST +
                         ". Never replace the permanent backup fixture or its checksum.")


def export(files, destination):
    # Build a fresh archive. git archive on a commit embeds its source commit ID.
    with destination.open("xb") as output, gzip.GzipFile(filename="", mode="wb", fileobj=output, mtime=0) as gz:
        with tarfile.open(mode="w", fileobj=gz) as archive:
            for name, (mode, data) in sorted(files.items()):
                entry = tarfile.TarInfo("Blunderstudy/" + name)
                entry.mode = mode
                entry.size = len(data)
                archive.addfile(entry, io.BytesIO(data))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--staged", action="store_true", help="check the index instead of HEAD")
    parser.add_argument("--output", type=Path, help="create a new .tar.gz after validation")
    args = parser.parse_args()
    files = read_tree(args.staged)
    validate(files)
    if args.output:
        export(files, args.output)
    print(f"Checked {len(files)} source files.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
