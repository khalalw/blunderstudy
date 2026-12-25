"""Exercise release guards without building, signing or sending anything."""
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
