"""Exercise release guards without building, signing or sending anything."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class MacPackageTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.script = self.root / "Scripts/package-mac.sh"
        self.script.parent.mkdir()
        shutil.copyfile(Path(__file__).resolve().parents[1] / self.script.name, self.script)
        self.app = self.root / ".build/public.12345678/Blunderstudy.app"
        self.plist = self.app / "Contents/Info.plist"
        self.plist.parent.mkdir(parents=True)
        self.plist.write_text("canonical")
        public = self.root / "Packaging/Info.plist"
        public.parent.mkdir()
        shutil.copyfile(self.plist, public)

    def rejected(self, *arguments):
        result = subprocess.run(["bash", self.script, self.root, self.app, *arguments],
                                capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(list((self.root / ".build").glob("distribution.*")), [])
        return result.stderr + result.stdout

    def test_rejects_an_ordinary_build_even_with_matching_plist(self):
        self.app = self.app.rename(self.root / ".build/Blunderstudy.app")
        self.assertIn("BLUNDERSTUDY_PUBLIC_BUILD", self.rejected())

    def test_rejects_private_aliases_and_links(self):
        self.plist.write_text("PreviousWorker")
        self.assertIn("unmodified public Info.plist", self.rejected())
        self.plist.write_text("canonical")
        (self.app / "external").symlink_to(self.root / "elsewhere")
        self.assertIn("symlink", self.rejected())

    def test_rejects_invalid_inputs_before_extraction(self):
        archive = self.root / "Stockfish-sf_19.tar.gz"
        network = self.root / "nn-1a298aa575a0.nnue"
        archive.write_bytes(b"invalid archive")
        network.write_bytes(b"invalid network")
        output = self.rejected()
        for path in (archive, network):
            self.assertIn(path.name + ": FAILED", output)
        self.assertEqual(network.read_bytes(), b"invalid network")

    def smallnet_fixture(self):
        names = ("Stockfish-sf_19.tar.gz", "lichess-smallnet.patch", "nn-61e7af4bb97d.nnue")
        builder = self.script.with_name("build-smallnet.sh")
        shutil.copyfile(Path(__file__).resolve().parents[1] / builder.name, builder)
        builder.with_name("release-inputs.txt").write_text("".join(
            f"{hashlib.sha256(name.encode()).hexdigest()}  {name}  https://example.invalid\n" for name in names))
        return builder, names

    def test_smallnet_rejects_corrupt_inputs_before_extraction(self):
        builder, names = self.smallnet_fixture()
        for name in names:
            with self.subTest(name=name):
                (self.root / name).write_bytes(b"corrupt")
                result = subprocess.run(["bash", builder, self.root, self.app / "Contents"],
                                        capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(name + ": FAILED", result.stdout + result.stderr)
                (self.root / name).write_text(name)
        self.assertFalse((self.app / "Contents/Helpers").exists())

    def test_smallnet_rechecks_cached_inputs_offline(self):
        builder, names = self.smallnet_fixture()
        cache = self.root / "Library/Caches/Blunderstudy-release"
        env = dict(HOME=str(self.root), PATH=f"{self.root}:{os.environ['PATH']}")
        curl = self.root / "curl"
        curl.write_text('#!/bin/bash\nfile="${!#}"\nprintf %s "${file##*/}" > "$file"\n')
        curl.chmod(0o755)
        # Stop once all three checks pass, before any extraction or compilation.
        tar = self.root / "tar"
        tar.write_text("#!/bin/sh\nexit 97\n")
        tar.chmod(0o755)

        def build():
            return subprocess.run(["bash", builder, "--local", self.app / "Contents"],
                                  env=env, capture_output=True, text=True)

        self.assertEqual(build().returncode, 97)
        self.assertCountEqual([file.name for file in cache.iterdir()], names)
        curl.write_text('#!/bin/sh\ntouch "$HOME/attempted-download"\nexit 6\n')
        self.assertEqual(build().returncode, 97)
        network = cache / names[-1]
        network.write_bytes(b"corrupt")
        self.assertIn(network.name + ": FAILED", build().stdout)
        network.unlink()
        network.symlink_to(cache / names[0])
        self.assertIn("Expected a regular file", build().stderr)
        self.assertFalse((self.root / "attempted-download").exists())

        network.unlink()
        env["BLUNDERSTUDY_SMALLNET_INPUTS"] = str(cache)
        self.assertNotEqual(build().returncode, 0)
        self.assertFalse((self.root / "attempted-download").exists())
        del env["BLUNDERSTUDY_SMALLNET_INPUTS"]
        fallback = build()
        self.assertEqual(fallback.returncode, 0)
        self.assertIn("Building without SmallNet", fallback.stderr)

    def test_notarization_requires_explicit_identity_and_profile(self):
        for args in [("--notarize", "-", "profile"),
                     ("--notarize", "Developer ID Application: Example", ""),
                     ("--typo", "Developer ID Application: Example", "profile")]:
            with self.subTest(args=args):
                self.assertIn("requires an explicit", self.rejected(*args))

    def simulate(self, outcome, failure=""):
        # Preserve the packager's control flow. Replace system tools and engine builds.
        def stub(name, body=":"):
            tool = self.root / name
            tool.write_text("#!/bin/bash\nset -eu\n" + body + "\n")
            tool.chmod(0o755)

        for name in ("lipo", "shasum"):
            stub(name)
        stub("spctl", """
if [[ "$*" = *".dmg" ]]; then
    [[ "$*" = *"--type open --context context:primary-signature "* ]] || exit 1
    echo assess-dmg >> "$HOME/events"
    [[ "$FAILURE" != gatekeeper ]]
fi""")
        stub("codesign", """
case "$*" in
    --force*"/Helpers/stockfish-19-smallnet") touch "$HOME/signed-smallnet" ;;
    --force*"Blunderstudy.app")
        [[ -f "$HOME/signed-smallnet" && -d "${!#}/Contents/Frameworks/Sparkle.framework" ]] || exit 1 ;;
    --sign*".dmg") echo sign-dmg >> "$HOME/events" ;;
    --verify*".dmg") echo verify-dmg >> "$HOME/events" ;;
esac""")
        stub("env", """
if [[ " $* " != *" make "* ]]; then exec /usr/bin/env "$@"; fi""")
        stub("Scripts/build-smallnet.sh", r"""
[[ $# = 2 && "$1" = "$HOME" && "$2" = */Contents ]] || exit 1
[[ -f "$1/lichess-smallnet.patch" && -f "$1/nn-61e7af4bb97d.nnue" ]] || exit 1
engine="$2/Helpers/stockfish-19-smallnet"
printf '#!/bin/sh\necho Stockfish 19 SmallNet by the Stockfish developers\necho bestmove e2e4\n' > "$engine"
chmod +x "$engine"
""")
        stub("Scripts/package-maia.sh", """
model=Maia
if [[ "$1" = --murphy-fast ]]; then
    shift
    model=MurphyFast
fi
[[ $# = 2 && "$1" = "$HOME" && "$2" = */Contents/Resources/$model.mlmodelc ]]
mkdir "$2"
if [[ "$FAILURE" = checkpoint ]]; then touch "$2/../murphy-fast.pt"; fi
if [[ "$FAILURE" = legacy ]]; then touch "$2/../libpython.dylib"; fi""")
        stub("Scripts/package-sparkle.sh", """
[[ "$2" = "$HOME/.build/public.12345678/sparkle" ]] || exit 1
if [[ "$OUTCOME" = local ]]; then
    [[ "$4" = - ]] || exit 1
    zip=Blunderstudy-arm64-local.zip
else
    [[ "$4" = "Developer ID Application: Example" ]] || exit 1
    zip=Blunderstudy-arm64.zip
fi
case "$1" in
    embed)
        [[ "$FAILURE" != key ]] || exit 1
        mkdir -p "$3/Blunderstudy.app/Contents/Frameworks/Sparkle.framework" ;;
    feed)
        [[ "$5" = "$zip" && -e "$3/$zip" ]] || exit 1
        mkdir "$3/feed"
        touch "$3/feed/appcast.xml"
        echo feed >> "$HOME/events"
        [[ "$FAILURE" != feed ]] || exit 1 ;;
    *) exit 1 ;;
esac""")
        stub("Scripts/create-dmg.sh", """
[[ "$1" = */Blunderstudy.app && "$2" = *.dmg && -x "$1/Contents/Helpers/stockfish" ]] || exit 1
[[ "$OUTCOME" = local || -e "$1/stapled" ]] || exit 1
touch "$2"
""")
        stub(self.app.parent / "PackageSmoke", """
[[ $# = 1 && "$1" = "$HOME/Blunderstudy.app" && "$CFFIXED_USER_HOME" = "$HOME" ]] || exit 1
[[ -f "$1/extracted" && -x "$1/Contents/Helpers/stockfish" && -d "$1/Contents/Resources/Maia.mlmodelc" ]] || exit 1
[[ -d "$1/Contents/Resources/MurphyFast.mlmodelc" ]] || exit 1
[[ -x "$1/Contents/Helpers/stockfish-19-smallnet" ]] || exit 1
echo "Checked extracted players"
[[ ! -f "$1/bad-reply" ]]""")
        for name in ("THIRD_PARTY_NOTICES.md", "Stockfish-sf_19.tar.gz", "nn-1a298aa575a0.nnue",
                     "lichess-smallnet.patch", "nn-61e7af4bb97d.nnue"):
            (self.root / name).touch()
        stub("uname", '[[ "$1" = -s ]] && echo Darwin || echo arm64')
        stub("ditto", """
case "$1" in
    --noextattr) mkdir -p "$5/Contents/"{Resources,MacOS}; touch "$5/Contents/MacOS/Blunderstudy" ;;
    -c) touch "$5" ;;
    -x) mkdir "$4"
        cp -R "$(dirname "$3")/Blunderstudy.app" "$4/"
        touch "$4/Blunderstudy.app/extracted"
        if [[ "$FAILURE" = smallnet ]]; then rm "$4/Blunderstudy.app/Contents/Helpers/stockfish-19-smallnet"; fi
        if [[ "$FAILURE" = reply ]]; then touch "$4/Blunderstudy.app/bad-reply"; fi ;;
esac""")
        stub("tar", r"""
cd "$4"
mkdir -p Stockfish-sf_19/src
touch Stockfish-sf_19/{AUTHORS,Copying.txt,README.md}
printf '#!/bin/sh\necho Stockfish 19 by the Stockfish developers\necho bestmove e2e4\n' > Stockfish-sf_19/src/stockfish""")
        stub("plutil", 'cat "$4"')
        stub("xcrun", """
echo "$2" >> "$HOME/events"
case "$2" in
    submit) [[ "$OUTCOME" != no-id ]] || exit 1
            if [[ "$3" = *.dmg ]]; then echo dmg-id; else echo test-id; fi
            [[ "$OUTCOME" != submit-error ]] ;;
    wait) [[ "$OUTCOME" != wait-error ]] || exit 1
          if [[ "$3" = dmg-id && "$FAILURE" = dmg ]]; then echo Invalid; else echo "$OUTCOME"; fi ;;
    staple) if [[ "$3" = *.app ]]; then touch "$3/stapled"; else [[ "$3" = *.dmg ]]; fi ;;
    validate) [[ "$3" = *.dmg || -e "$3/stapled" ]] ;;
    log) [[ "$4" = --keychain-profile && "$5" = profile ]] || exit 1
         if [[ "$FAILURE" = dmg ]]; then [[ "$3" = dmg-id ]]; else [[ "$3" = test-id ]]; fi || exit 1
         echo 'Rejected Contents/Helpers/stockfish' ;;
esac""")
        events = self.root / "events"
        events.write_text("")
        env = dict(PATH=f"{self.root}:{os.environ['PATH']}", HOME=str(self.root), OUTCOME=outcome, FAILURE=failure)
        args = [] if outcome == "local" else ["--notarize", "Developer ID Application: Example", "profile"]
        result = subprocess.run(["bash", self.script, self.root, self.app, *args], env=env,
                                capture_output=True, text=True)
        self.assertNotIn("profile", result.stdout + result.stderr)
        return result, events.read_text().splitlines()

    def test_rejects_runtime_and_checkpoint_before_submission(self):
        for failure in ("legacy", "checkpoint"):
            with self.subTest(failure=failure):
                result, events = self.simulate("Accepted", failure=failure)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Unexpected model runtime or checkpoint", result.stderr)
                self.assertEqual(events, [])

    def test_failed_extracted_player_check_blocks_distribution(self):
        result, _ = self.simulate("local", failure="reply")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Checked extracted players", result.stdout)
        self.assertFalse(list((self.root / ".build").glob("distribution.*")))

    def test_missing_extracted_smallnet_blocks_distribution(self):
        result, _ = self.simulate("local", failure="smallnet")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("Checked extracted players", result.stdout)
        self.assertFalse(list((self.root / ".build").glob("distribution.*")))

    def test_notary_failure_shows_apple_log_if_available_and_never_staples(self):
        for outcome in ("Invalid", "submit-error", "wait-error", "no-id"):
            with self.subTest(outcome=outcome):
                result, events = self.simulate(outcome)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("staple", events)
                self.assertFalse(list((self.root / ".build").glob("distribution.*")))
                if outcome == "no-id":
                    self.assertEqual(events, ["submit"])
                    self.assertIn("no submission ID", result.stderr)
                else:
                    self.assertIn("Rejected Contents/Helpers/stockfish", result.stderr)

    def test_image_rejection_blocks_both_downloads(self):
        for failure in ("dmg", "gatekeeper"):
            with self.subTest(failure=failure):
                result, events = self.simulate("Accepted", failure=failure)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("sign-dmg", events)
                self.assertEqual(events[-1], "log" if failure == "dmg" else "assess-dmg")
                self.assertFalse(list((self.root / ".build").glob("distribution.*")))

    def test_sparkle_key_or_feed_failure_blocks_distribution(self):
        for failure in ("key", "feed"):
            with self.subTest(failure=failure):
                result, events = self.simulate("Accepted", failure=failure)
                self.assertNotEqual(result.returncode, 0)
                if failure == "key":
                    self.assertEqual(events, [])
                else:
                    self.assertEqual(events[-2:], ["assess-dmg", "feed"])
                self.assertFalse(list((self.root / ".build").glob("distribution.*")))

    def test_only_accepted_build_gets_the_public_filename(self):
        for outcome, suffix, expected in [("local", "-local", ["feed"]),
                                          ("Accepted", "", ["submit", "wait", "staple", "validate", "sign-dmg",
                                                            "submit", "wait", "staple", "verify-dmg", "validate",
                                                            "assess-dmg", "feed"])]:
            with self.subTest(outcome=outcome):
                result, events = self.simulate(outcome)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("Checked extracted players", result.stdout)
                self.assertEqual(events, expected)
                name = f"Blunderstudy-arm64{suffix}"
                download, = (self.root / ".build").glob(f"distribution.*/{name}.dmg")
                self.assertEqual({file.name for file in download.parent.iterdir()},
                                 {name + ".dmg", name + ".zip", "appcast.xml", "SHA256SUMS"})
