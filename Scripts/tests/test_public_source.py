import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "check-public-source.py"


class SourceCheckTests(unittest.TestCase):
    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.root, env=self.env)

    def write(self, name, data):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        self.git("add", "-f", name)
        return path

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.env = {"PATH": os.environ["PATH"], "HOME": str(self.root), "GIT_CONFIG_NOSYSTEM": "1"}
        self.git("init", "-q")
        self.git("config", "core.fileMode", "true")
        self.write("LICENSE", b"text")
        self.write("THIRD_PARTY_NOTICES.md", b"notices")
        self.write("CONTRIBUTING.md", b"contributing")
        self.write("SECURITY.md", b"security")
        self.write(".githooks/commit-msg", b"#!/bin/sh\n").chmod(0o755)
        self.git("add", ".githooks/commit-msg")
        self.write("Scripts/public-assets.sha256", b"")
        self.git("-c", "user.name=Example", "-c", "user.email=example@example.invalid",
                 "-c", "commit.gpgSign=false", "-c", "core.hooksPath=/dev/null",
                 "commit", "-qm", "feat: start project")

    def scan(self, *arguments):
        return subprocess.run([sys.executable, SCRIPT, *arguments], cwd=self.root,
                              env=self.env, capture_output=True)

    def test_export_excludes_history_local_and_staged_data(self):
        self.write("LocalData/library.sqlite", b"private")
        (self.root / ".local-bundle-id").write_text("local")
        (self.root / "LICENSE").write_text("working copy")
        for name in ("one.tar.gz", "two.tar.gz"):
            result = self.scan("--output", name)
            self.assertEqual(result.returncode, 0, result.stderr)
        first = self.root / "one.tar.gz"
        self.assertEqual(first.read_bytes(), (self.root / "two.tar.gz").read_bytes())
        with tarfile.open(first) as archive:
            self.assertEqual(archive.pax_headers, {})
            self.assertEqual(len(archive.getmembers()), 6)
            for item in archive:
                self.assertTrue(item.isfile())
                self.assertEqual((item.uid, item.gid, item.mtime, item.uname, item.gname), (0, 0, 0, "", ""))
            self.assertEqual(archive.getmember("Blunderstudy/.githooks/commit-msg").mode, 0o755)
            self.assertEqual(archive.extractfile("Blunderstudy/LICENSE").read(), b"text")
            self.assertEqual(archive.extractfile("Blunderstudy/CONTRIBUTING.md").read(), b"contributing")
            self.assertEqual(archive.extractfile("Blunderstudy/SECURITY.md").read(), b"security")
        self.assertNotEqual(self.scan("--output", "one.tar.gz").returncode, 0)
        self.assertNotEqual(self.scan("--staged").returncode, 0)

    def test_require_and_screen_public_guides(self):
        for path in ("CONTRIBUTING.md", "SECURITY.md"):
            with self.subTest(path=path):
                self.git("rm", "-q", "--cached", "--", path)
                result = self.scan("--staged")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"Missing {path}".encode(), result.stderr)
                self.write(path, b"do-not-log-this /Users" + b"/sample/dir")
                result = self.scan("--staged", "--output", "unsafe.tar.gz")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"Review possible private content in {path}".encode(), result.stderr)
                self.assertNotIn(b"do-not-log-this", result.stderr + result.stdout)
                self.assertFalse((self.root / "unsafe.tar.gz").exists())
                self.git("reset", "-q", "HEAD", "--", path)

    def test_refuse_private_files_bad_modes_and_unsanitized_content_before_export(self):
        paths = ["Scripts/worker/worker.json", "Tests/private.pgn", "docs/.env.local",
                 "CONTRIBUTING-notes.md", "SECURITY.local.md",
                 "Tests/dump.db", "docs/.hidden/key.txt", "App/test.sqlite-wal", "Scripts/bad\nname.py"]
        for path in paths:
            with self.subTest(path=path):
                self.write(path, b"private")
                self.assertNotEqual(self.scan("--staged").returncode, 0)
                self.git("reset", "-q", "HEAD", "--", path)
        link = self.root / "docs" / "unsafe.md"
        link.symlink_to("../LICENSE")
        self.git("add", "docs/unsafe.md")
        self.assertNotEqual(self.scan("--staged").returncode, 0)
        self.git("reset", "-q", "HEAD", "--", "docs/unsafe.md")
        for content in [b"\0", b"\xff", b"/Users" + b"/personal/doc",
                        b"ROOT=/Users" + b"/sample/dir", b"file:///Users" + b"/sample/dir",
                        b"[link](/home" + b"/sample/dir)", b"ghp_" + b"x" * 35,
                        b"-----BEGIN " + b"OPENSSH PRIVATE KEY-----", b"Bearer " + b"z" * 40]:
            self.write("docs/example.md", b"do-not-log-this " + content)
            result = self.scan("--staged", "--output", "unsafe.tar.gz")
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn(b"do-not-log-this", result.stderr + result.stdout)
            self.assertFalse((self.root / "unsafe.tar.gz").exists())

    def test_only_approved_project_metadata_is_allowed(self):
        approved = ["CODE_OF_CONDUCT.md", ".github/pull_request_template.md",
                    ".github/ISSUE_TEMPLATE/bug_report.yml", ".github/ISSUE_TEMPLATE/feature_request.yml",
                    ".github/dependabot.yml"]
        for path in approved:
            self.write(path, b"public")
        self.assertEqual(self.scan("--staged").returncode, 0)
        for path in [".github/ISSUE_TEMPLATE/private.yml", ".github/private.md", "CODE_OF_CONDUCT.local.md",
                     ".github/dependabot.local.yml"]:
            with self.subTest(path=path):
                self.write(path, b"private")
                self.assertIn(b"Unapproved path", self.scan("--staged").stderr)
                self.git("reset", "-q", "HEAD", "--", path)
        for path in approved:
            with self.subTest(path=path):
                self.write(path, b"/Users" + b"/example/private")
                self.assertIn(b"possible private content", self.scan("--staged").stderr)
                self.write(path, b"public")

    def test_reviewed_assets_are_still_screened_for_private_content(self):
        for path in ("Tests/TrainerCoreTests/Fixtures/reference.pgn", "App/piece.svg", "docs/images/test.png"):
            with self.subTest(path=path):
                content = b"do-not-log-this /Users" + b"/example/private"
                self.write(path, content)
                self.write("Scripts/public-assets.sha256", f"{hashlib.sha256(content).hexdigest()}  {path}\n".encode())
                result = self.scan("--staged", "--output", "unsafe.tar.gz")
                self.assertIn(b"possible private content", result.stderr)
                self.assertNotIn(b"do-not-log-this", result.stderr + result.stdout)
                self.assertFalse((self.root / "unsafe.tar.gz").exists())
                self.git("reset", "-q", "HEAD", "--", path)

    def test_only_reviewed_move_sounds_are_allowed(self):
        manifest = []
        for name in ("capture", "castle", "move-self"):
            path = f"App/MoveSounds/{name}.wav"
            content = b"RIFF\0" + name.encode()
            self.write(path, content)
            manifest.append(f"{hashlib.sha256(content).hexdigest()}  {path}\n")
        self.assertNotEqual(self.scan("--staged").returncode, 0)
        self.write("Scripts/public-assets.sha256", "".join(manifest).encode())
        result = self.scan("--staged")
        self.assertEqual(result.returncode, 0, result.stderr)
        for path in ("App/MoveSounds/other.wav", "App/MoveSounds/capture.mp3", "App/castle.wav"):
            with self.subTest(path=path):
                self.write(path, b"other sound")
                self.assertIn(b"Unapproved path or file type", self.scan("--staged").stderr)
                self.git("reset", "-q", "HEAD", "--", path)
        self.write("App/MoveSounds/capture.wav", b"changed")
        self.assertIn(b"Review changes to media", self.scan("--staged").stderr)

    def test_only_the_pinned_murphy_model_is_allowed(self):
        path = "Sources/TrainerCore/murphy-1.json"
        self.write(path, b"{}")
        self.assertNotEqual(self.scan("--staged").returncode, 0)
        self.write("Scripts/public-assets.sha256", f"{hashlib.sha256(b'{}').hexdigest()}  {path}\n".encode())
        self.assertEqual(self.scan("--staged").returncode, 0)
        self.write("Sources/TrainerCore/other.json", b"{}")
        self.assertIn(b"Unapproved path", self.scan("--staged").stderr)

    def test_only_the_pinned_backup_fixture_is_allowed(self):
        path = "Tests/TrainerCoreTests/Fixtures/backup-v1-schema-30.blunderstudy"
        content = (SCRIPT.parents[1] / path).read_bytes()
        self.write(path, content)
        self.assertIn(b"Review changes to media", self.scan("--staged").stderr)
        self.write("Scripts/public-assets.sha256", f"{hashlib.sha256(content).hexdigest()}  {path}\n".encode())
        result = self.scan("--staged")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.write("Tests/TrainerCoreTests/Fixtures/private.blunderstudy", b"private")
        self.assertIn(b"Unapproved path", self.scan("--staged").stderr)

    def test_changed_assets_and_pgn_require_review(self):
        path = "Tests/TrainerCoreTests/Fixtures/reference.pgn"
        content = b"1.f3 e5 2.g4 Qh4# 0-1"
        self.write(path, content)
        self.assertNotEqual(self.scan("--staged").returncode, 0)
        line = f"{hashlib.sha256(content).hexdigest()}  {path}\n"
        self.write("Scripts/public-assets.sha256", line.encode())
        result = self.scan("--staged")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.write(path, content + b" changed")
        self.assertNotEqual(self.scan("--staged").returncode, 0)
