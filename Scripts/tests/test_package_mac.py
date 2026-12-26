"""Exercise release guards without building, signing or sending anything."""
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
        self.root = Path(temp.name)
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

    def test_notarization_requires_explicit_identity_and_profile(self):
        for args in [("--notarize", "-", "profile"),
                     ("--notarize", "Developer ID Application: Example", ""),
                     ("--typo", "Developer ID Application: Example", "profile")]:
            with self.subTest(args=args):
                self.assertIn("requires an explicit", self.rejected(*args))

    def simulate(self, outcome, coreml=False):
        # Preserve the packager's control flow. Replace system tools and engine builds.
        def stub(name, body=":"):
            tool = self.root / name
            tool.write_text("#!/bin/bash\nset -eu\n" + body + "\n")
            tool.chmod(0o755)

        for name in ("codesign", "spctl", "lipo", "shasum", "env", "Scripts/package-maia.sh"):
            stub(name)
        for name in ("THIRD_PARTY_NOTICES.md", "Stockfish-sf_19.tar.gz", "nn-1a298aa575a0.nnue"):
            (self.root / name).touch()
        stub("uname", '[[ "$1" = -s ]] && echo Darwin || echo arm64')
        stub("ditto", """
case "$1" in
    --noextattr) mkdir -p "$5/Contents/"{Resources,MacOS}; touch "$5/Contents/MacOS/Blunderstudy" ;;
    -c) touch "$5" ;;
    -x) mkdir "$4" ;;
esac""")
        stub("tar", r"""
cd "$4"
mkdir -p Stockfish-sf_19/src
touch Stockfish-sf_19/{AUTHORS,Copying.txt,README.md}
printf '#!/bin/sh\necho Stockfish 19 test\necho bestmove e2e4\n' > Stockfish-sf_19/src/stockfish""")
        stub("plutil", 'cat "$4"')
        stub("xcrun", """
echo "$2" >> "$HOME/events"
case "$2" in
    submit) [[ "$OUTCOME" != no-id ]] || exit 1; echo test-id; [[ "$OUTCOME" != submit-error ]] ;;
    wait) [[ "$OUTCOME" != wait-error ]] || exit 1; echo "$OUTCOME" ;;
    log) [[ "$3" = test-id && "$4" = --keychain-profile && "$5" = profile ]]
         echo 'Rejected Contents/Helpers/stockfish' ;;
esac""")
        events = self.root / "events"
        events.write_text("")
        env = dict(PATH=f"{self.root}:{os.environ['PATH']}", HOME=str(self.root), OUTCOME=outcome)
        if coreml:
            model = self.root / "Maia.mlmodelc"
            for filename in ("analytics/coremldata.bin", "coremldata.bin", "metadata.json", "model.mil", "weights/weight.bin"):
                file = model / filename
                file.parent.mkdir(parents=True, exist_ok=True)
                file.touch()
            env["BLUNDERSTUDY_MAIA_COREML"] = str(model)
        args = [] if outcome == "local" else ["--notarize", "Developer ID Application: Example", "profile"]
        result = subprocess.run(["bash", self.script, self.root, self.app, *args], env=env,
                                capture_output=True, text=True)
        self.assertNotIn("profile", result.stdout + result.stderr)
        return result, events.read_text().splitlines()

    def test_dual_runtime_requires_pinned_model_and_local_signing(self):
        for mode, diagnostic in [("local", "Unexpected compiled Maia model"), ("Accepted", "local only")]:
            with self.subTest(mode=mode):
                result, events = self.simulate(mode, coreml=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(diagnostic, result.stderr)
                self.assertEqual(events, [])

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

    def test_only_accepted_build_gets_the_public_filename(self):
        for outcome, suffix, expected in [("local", "-local", []),
                                          ("Accepted", "", ["submit", "wait", "staple", "validate"])]:
            with self.subTest(outcome=outcome):
                result, events = self.simulate(outcome)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(events, expected)
                self.assertTrue(result.stdout.strip().endswith(f"/Blunderstudy-arm64{suffix}.zip"))
