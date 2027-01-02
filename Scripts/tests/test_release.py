"""Run the release command against a local Git repository with simulated services."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parents[1]
IDENTITY = "Developer ID Application: Example (TEST)"
MODEL = "Maia3-5M-CoreML-v1.tar.gz"
CONVERSION = "Maia3-conversion-sources-v1.tar.gz"
STOCKFISH = ("Stockfish-sf_19.tar.gz", "nn-1a298aa575a0.nnue", "lichess-smallnet.patch", "nn-61e7af4bb97d.nnue")
MURPHY = ("Murphy-2-source.tar.gz", "murphy-fast.pt")
SPARKLE = "Sparkle-2.11.2.tar.xz"
SPARKLE_SOURCE = "Sparkle-2.11.2-source.tar.gz"
ASSETS = {"Blunderstudy-source.tar.gz", "Blunderstudy-dependencies.tar.gz", "LICENSE", "appcast.xml",
          "THIRD_PARTY_NOTICES.md", *STOCKFISH, *MURPHY,
          "Maia3-source.tar.gz", "maia3-5m.pt", "MODEL.md", CONVERSION, "AGPL-3.0.txt", "SHA256SUMS"}


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        home = Path(temp.name)
        self.repo = home / "repo"
        scripts = self.repo / "Scripts"
        (scripts / "maia").mkdir(parents=True)
        (self.repo / "ChessCore").mkdir()
        (self.repo / "Licenses").mkdir()
        (self.repo / "Licenses/AGPL-3.0.txt").write_text("license fixture")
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
        for manifest, names in [
            ("release-inputs.txt", [*STOCKFISH, *MURPHY, SPARKLE, SPARKLE_SOURCE]),
            ("maia/downloads.txt", ["source.tar.gz", "maia3-5m.pt", "MODEL.md"]),
            ("maia/model.txt", [MODEL]),
            ("maia/conversion-sources.txt", [CONVERSION]),
        ]:
            with (scripts / manifest).open("w") as file:
                for name in names:
                    (self.cache / name).write_text(name)
                    file.write(f"{hashlib.sha256(name.encode()).hexdigest()}  {name}  https://example.invalid\n")
        self.fast = self.cache / "MurphyFast.mlmodelc"
        self.fast.mkdir()
        (self.fast / "model.mil").write_text("verified")
        (scripts / "validation/maia_coreml").mkdir(parents=True)
        (scripts / "validation/maia_coreml/murphy-fast.sh").write_text("""
[[ "$(cat "$1")" = murphy-fast.pt ]] || exit 1
echo convert >> "$HOME/events"
mkdir -p "$2/MurphyFast.mlmodelc"
printf verified > "$2/MurphyFast.mlmodelc/model.mil"
""")
        (scripts / "package-maia.sh").write_text("""
[[ "$1" = --murphy-fast && "$(cat "$2/MurphyFast.mlmodelc/model.mil")" = verified ]] || exit 1
cp -R "$2/MurphyFast.mlmodelc" "$3"
""")
        (self.repo / "run-mac.sh").write_text(f"""
[[ "$BLUNDERSTUDY_PUBLIC_BUILD" = 1 && "$1" = --build-only && "$GIT_ALLOW_PROTOCOL" = file &&
   "$CARGO_NET_OFFLINE" = true && "$(cat "$BLUNDERSTUDY_RELEASE_INPUTS/{SPARKLE}")" = "{SPARKLE}" ]] || exit 1
mkdir -p .build/public.12345678/{{Blunderstudy.app,sparkle/bin}}
cp "$HOME/.cargo/bin/sign_update" .build/public.12345678/sparkle/bin/
if [[ -n "${{CHANGE:-}}" ]]; then touch "$HOME/repo/changed"; fi
""")
        (scripts / "package-mac.sh").write_text(f"""
[[ "$(cat "$1/{MODEL}")" = "{MODEL}" && ! -e "$1/{CONVERSION}" ]] || exit 1
[[ "$(cat "$1/MurphyFast.mlmodelc/model.mil")" = verified ]] || exit 1
echo package >> "$HOME/events"
dir=.build/distribution.12345678
mkdir -p "$dir"
if [[ $# = 2 ]]; then
    touch "$dir/Blunderstudy-arm64-local."{{zip,dmg}}
else
    [[ "$3" = --notarize && "$4" = "$IDENTITY" && "$5" = test-profile ]] || exit 1
    touch "$dir/Blunderstudy-arm64."{{zip,dmg}}
fi
if [[ -z "${{NO_FEED:-}}" ]]; then echo signed > "$dir/appcast.xml"; fi
""")
        self.git("add", ".")
        self.git("commit", "-qm", "test: prepare a synthetic checkout")
        self.sha = self.git("rev-parse", "HEAD")
        self.git("update-ref", "refs/remotes/origin/main", self.sha)
        (self.cache / "swift-fsrs-HEAD.git").symlink_to(self.repo / ".git")
        self.stub("plutil", """case "$2" in
    CFBundleShortVersionString) echo 0.1.0 ;;
    CFBundleVersion) echo 10 ;;
    *) echo HEAD ;;
esac""")
        self.stub("sign_update", """[[ "$1" = --account && "$2" = io.github.khalalw.blunderstudy &&
    "$3" = --verify && "$(cat "$4")" = valid ]] || exit 1""")
        self.stub("xmllint", 'echo "${PRIOR_BUILD:-9}"')
        self.stub("uname", "echo Darwin arm64")
        self.stub("security", '''echo security >> "$HOME/events"; printf '"%s"\\n' "$IDENTITY"''')
        self.stub("gh", '''if [[ "$1" = api ]]; then
    echo api >> "$HOME/events"
    echo "${TAG:-}"
elif [[ "$2" = view ]]; then
    echo "${PREVIOUS:-v0.7.0}"
elif [[ "$2" = download ]]; then
    [[ "$3" = "$PREVIOUS" && "$7" = appcast.xml ]] || exit 1
    echo "${FEED:-valid}" > "$9/appcast.xml"
else
    printf '%s\\n' "$@" >> "$HOME/events"
fi''')
        self.stub("curl", 'echo curl >> "$HOME/events"; exit 1')
        self.stub("uv", "exit 1")
        for name in ("xcodebuild", "cargo"):
            self.stub(name, ":")
        self.stub("mktemp", f'if [[ "$1" = -d && "$2" = /private/tmp/* ]]; then set -- -d "$HOME/work.XXXXXXXX"; fi\nexec "{shutil.which("mktemp")}" "$@"')
        self.stub("tar", f'''case "$1" in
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
        downloads = {"Blunderstudy-arm64-local.zip", "Blunderstudy-arm64-local.dmg"}
        self.assertEqual({f.name for f in output.iterdir()}, ASSETS | downloads)
        with tarfile.open(output / "Blunderstudy-dependencies.tar.gz") as deps:
            self.assertEqual(deps.extractfile("dependencies/" + SPARKLE_SOURCE).read(), SPARKLE_SOURCE.encode())
            self.assertNotIn("dependencies/" + SPARKLE, deps.getnames())
        self.assertEqual((output / CONVERSION).read_text(), CONVERSION)
        self.assertEqual((output / "AGPL-3.0.txt").read_text(), "license fixture")
        sums = (output / "SHA256SUMS").read_text().splitlines()
        self.assertEqual({line.split()[1] for line in sums}, (ASSETS | downloads) - {"SHA256SUMS"})
        for name in (*STOCKFISH, *MURPHY):
            self.assertEqual((output / name).read_text(), name)
            self.assertIn(f"{hashlib.sha256(name.encode()).hexdigest()}  {name}", sums)
        for name in (*STOCKFISH, *MURPHY, SPARKLE, SPARKLE_SOURCE, "maia3-5m.pt", MODEL, CONVERSION):
            with self.subTest(name=name):
                cached = self.cache / name
                cached.write_bytes(b"bad")
                self.assertIn("Invalid cached " + name, self.release("--dry-run").stderr)
                cached.unlink()
                self.assertIn("Missing " + name, self.release("--dry-run").stderr)
                self.assertEqual(self.events.read_text(), "")
                cached.write_text(name)

    def test_prepare_stops_before_packaging(self):
        result = self.release("--prepare")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Prepared the offline release cache", result.stdout)
        self.assertEqual(self.events.read_text(), "")

    def test_only_prepare_converts_a_missing_model_for_rehearsal(self):
        shutil.rmtree(self.fast)
        self.assertIn("Missing MurphyFast.mlmodelc", self.release("--dry-run").stderr)
        self.assertEqual(self.events.read_text(), "")
        result = self.release("--prepare")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.events.read_text().splitlines(), ["convert"])
        self.assertEqual(self.release("--dry-run").returncode, 0)
        self.assertEqual(self.events.read_text().splitlines(), ["package"])
        (self.fast / "model.mil").write_text("corrupt")
        self.assertNotEqual(self.release("--dry-run").returncode, 0)
        self.assertEqual(self.events.read_text(), "")

    def test_rejects_changed_update_key_or_reused_build_before_notarization(self):
        self.blocked("Sparkle key", PREVIOUS="v0.8.0", FEED="bad")
        self.blocked("Increment CFBundleVersion", PREVIOUS="v0.8.0", PRIOR_BUILD="10")
        result = self.release("--auto-identity", "test-profile", PREVIOUS="v0.8.0")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_missing_update_feed_blocks_draft(self):
        result = self.release("--auto-identity", "test-profile", NO_FEED="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("appcast.xml", result.stderr)
        self.assertNotIn("create", self.events.read_text())
        self.assertFalse(list((self.repo / ".build").glob("distribution.*")))

    def test_draft_is_pinned_to_checked_commit_with_all_assets(self):
        result = self.release("--auto-identity", "test-profile")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("test-profile", result.stdout + result.stderr)
        args = self.events.read_text().splitlines()
        self.assertEqual(args[:8], ["security", "api", "api", "package", "api", "release", "create", "v0.1.0"])
        self.assertEqual(args[args.index("--target") + 1], self.sha)
        self.assertEqual(args[args.index("--title") + 1], "v0.1.0")
        self.assertIn("--draft", args)
        self.assertEqual(set(args[args.index("--generate-notes") + 1:]),
                         ASSETS | {"Blunderstudy-arm64.zip", "Blunderstudy-arm64.dmg"})
