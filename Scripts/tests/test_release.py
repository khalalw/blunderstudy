"""Run the release command against a local Git repository with simulated services."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parents[1]
IDENTITY = "Developer ID Application: Example (TEST)"
ASSETS = {"Blunderstudy-source.tar.gz", "Blunderstudy-dependencies.tar.gz", "LICENSE",
          "THIRD_PARTY_NOTICES.md", "Stockfish-sf_19.tar.gz", "nn-1a298aa575a0.nnue",
          "Maia3-source.tar.gz", "maia3-5m.pt", "MODEL.md", "SHA256SUMS"}


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        home = Path(temp.name)
        self.repo = home / "repo"
        scripts = self.repo / "Scripts"
        (scripts / "maia").mkdir(parents=True)
        (self.repo / "ChessCore").mkdir()
        self.cache = home / "Library/Caches/Blunderstudy-release"
        self.cache.mkdir(parents=True)
        self.tools = home / ".cargo/bin"
        self.tools.mkdir(parents=True)
        self.events = home / "events"
        self.events.touch()
        self.env = dict(HOME=str(home), PATH=f"{self.tools}:{os.environ['PATH']}",
                        GIT_CONFIG_NOSYSTEM="1", IDENTITY=IDENTITY)
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.name", "Test")
        self.git("config", "user.email", "test@example.invalid")
        shutil.copyfile(SCRIPTS / "release.sh", scripts / "release.sh")
        (self.repo / ".gitignore").write_text(".build/\n")
        for name in ("LICENSE", "THIRD_PARTY_NOTICES.md", "ChessCore/Cargo.lock"):
            (self.repo / name).touch()
        (scripts / "release-checks.py").write_text(
            'import os, sys\nif os.getenv("PENDING"): sys.exit("pending checks")\n')
        (scripts / "check-public-source.py").write_text(
            'import subprocess, sys\nsubprocess.check_call(["git", "archive", "--prefix=Blunderstudy/", '
            '"--format=tar.gz", "-o", sys.argv[2], "HEAD"])\n')
        (scripts / "maia/requirements.txt").write_text("setuptools==1\n")
        (scripts / "dependency-sources.txt").touch()
        for manifest, names in [
            ("release-inputs.txt", ["Stockfish-sf_19.tar.gz", "nn-1a298aa575a0.nnue", "cpython-3.12.16.tar.zst"]),
            ("maia/downloads.txt", ["source.tar.gz", "maia3-5m.pt", "MODEL.md"]),
        ]:
            with (scripts / manifest).open("w") as file:
                for name in names:
                    (self.cache / name).write_text(name)
                    file.write(f"{hashlib.sha256(name.encode()).hexdigest()}  {name}  https://example.invalid\n")
        (self.repo / "run-mac.sh").write_text("""
[[ "$BLUNDERSTUDY_PUBLIC_BUILD" = 1 && "$1" = --build-only && "$GIT_ALLOW_PROTOCOL" = file &&
   "$CARGO_NET_OFFLINE" = true && "$UV_OFFLINE" = 1 ]] || exit 1
mkdir -p .build/public.12345678/Blunderstudy.app
if [[ -n "${CHANGE:-}" ]]; then touch "$HOME/repo/changed"; fi
""")
        (scripts / "package-mac.sh").write_text("""
echo package >> "$HOME/events"
dir=.build/distribution.12345678
mkdir -p "$dir"
if [[ $# = 2 ]]; then
    touch "$dir/Blunderstudy-arm64-local.zip"
else
    [[ "$3" = --notarize && "$4" = "$IDENTITY" && "$5" = test-profile ]] || exit 1
    touch "$dir/Blunderstudy-arm64.zip"
fi
""")
        self.git("add", ".")
        self.git("commit", "-qm", "test: prepare a synthetic checkout")
        self.sha = self.git("rev-parse", "HEAD")
        self.git("update-ref", "refs/remotes/origin/main", self.sha)
        (self.cache / "swift-fsrs-HEAD.git").symlink_to(self.repo / ".git")
        self.stub("plutil", 'if [[ "$2" = CFBundleShortVersionString ]]; then echo 0.1.0; else echo HEAD; fi')
        self.stub("uname", "echo Darwin arm64")
        self.stub("security", '''echo security >> "$HOME/events"; printf '"%s"\\n' "$IDENTITY"''')
        self.stub("gh", '''if [[ "$1" = api ]]; then
    echo api >> "$HOME/events"
    echo "${TAG:-}"
else
    printf '%s\\n' "$@" >> "$HOME/events"
fi''')
        self.stub("curl", 'echo curl >> "$HOME/events"; exit 1')
        for name in ("xcodebuild", "uv", "cargo"):
            self.stub(name, ":")
        self.stub("mktemp", f'if [[ "$1" = -d && "$2" = /private/tmp/* ]]; then set -- -d "$HOME/work.XXXXXXXX"; fi\nexec "{shutil.which("mktemp")}" "$@"')
        self.stub("tar", f'''case "$1" in
    -xf) exit 0 ;;
    --no-mac-metadata) shift 9 ;;
esac
exec "{shutil.which("tar")}" "$@"''')

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo, env=self.env, text=True).strip()

    def stub(self, name, body):
        path = self.tools / name
        path.write_text("#!/bin/bash\nset -eu\n" + body + "\n")
        path.chmod(0o755)

    def release(self, *args, **env):
        self.events.write_text("")
        return subprocess.run(["bash", "Scripts/release.sh", *args], cwd=self.repo,
                              env=dict(self.env, **env), text=True, capture_output=True)

    def blocked(self, reason, **env):
        result = self.release(IDENTITY, "test-profile", **env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(reason, result.stderr)
        self.assertNotIn("package", self.events.read_text())
        self.assertNotIn("create", self.events.read_text())

    def test_wrong_branch_detached_head_dirty_tree_and_stale_main(self):
        self.git("switch", "-qc", "test")
        self.blocked("only from main")
        self.git("switch", "-q", "--detach")
        self.blocked("only from main")
        self.git("switch", "-q", "main")
        (self.repo / "untracked").touch()
        self.blocked("local changes")
        self.git("add", "untracked")
        self.blocked("local changes")
        self.git("commit", "-qm", "test: advance only local main")
        self.blocked("match origin/main")

    def test_checks_identity_tag_and_last_minute_change(self):
        self.blocked("Missing valid Developer ID", IDENTITY="")
        self.assertEqual(self.events.read_text().splitlines(), ["security"])
        self.blocked("Missing valid Developer ID", IDENTITY=IDENTITY + " other")
        self.blocked("pending checks", PENDING="1")
        self.blocked("already exists", TAG="refs/tags/v0.1.0")
        self.blocked("local changes", CHANGE="1")

    def test_dry_run_uses_only_verified_cache_and_no_services(self):
        self.git("switch", "-qc", "feature")
        result = self.release("--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.events.read_text().splitlines(), ["package"])
        output, = (self.repo / ".build").glob("distribution.*")
        self.assertEqual({f.name for f in output.iterdir()}, ASSETS | {"Blunderstudy-arm64-local.zip"})
        cached = self.cache / "maia3-5m.pt"
        cached.write_bytes(b"bad")
        self.assertIn("Invalid cached", self.release("--dry-run").stderr)
        cached.unlink()
        self.assertIn("--prepare", self.release("--dry-run").stderr)
        self.assertEqual(self.events.read_text(), "")

    def test_draft_is_pinned_to_checked_commit_with_all_assets(self):
        result = self.release("--auto-identity", "test-profile")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("test-profile", result.stdout + result.stderr)
        args = self.events.read_text().splitlines()
        self.assertEqual(args[:8], ["security", "api", "api", "package", "api", "release", "create", "v0.1.0"])
        self.assertEqual(args[args.index("--target") + 1], self.sha)
        self.assertEqual(args[args.index("--title") + 1], "v0.1.0")
        self.assertIn("--draft", args)
        self.assertEqual(set(args[args.index("--generate-notes") + 1:]), ASSETS | {"Blunderstudy-arm64.zip"})
