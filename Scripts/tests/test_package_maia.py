"""Check Maia release guards without Python downloads or Apple signing."""
import hashlib
from pathlib import Path
import subprocess
import tempfile
import unittest


class MaiaPackageTests(unittest.TestCase):
    script = Path(__file__).resolve().parents[1] / "package-maia.sh"

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.inputs = Path(temp.name)
        self.target = self.inputs / "Maia"

    def rejected(self, identity="-", timestamp="--timestamp=none"):
        result = subprocess.run(["bash", self.script, self.inputs, self.target, identity, timestamp],
                                text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(list(self.inputs.glob(".maia.*")), [])
        return result.stdout + result.stderr

    def test_refuses_existing_installation_or_link(self):
        self.target.mkdir()
        self.assertIn("new directory", self.rejected())
        self.target.rmdir()
        self.target.symlink_to(self.inputs / "missing")
        self.assertIn("new directory", self.rejected())
        self.assertTrue(self.target.is_symlink())

    def test_invalid_source_is_rejected_before_extracting(self):
        archive = self.inputs / "source.tar.gz"
        archive.write_bytes(b"not a Maia release")
        self.assertIn("source.tar.gz: FAILED", self.rejected())
        self.assertEqual(archive.read_bytes(), b"not a Maia release")
        self.assertFalse(self.target.exists())

    def test_rejects_mixed_local_and_release_signing(self):
        self.assertIn("local signing", self.rejected("-", "--timestamp"))
        self.assertIn("Developer ID", self.rejected("Developer ID Application: Example"))
        self.assertIn("Developer ID", self.rejected("other", "--timestamp"))

    def test_bundled_launcher_only_disables_bytecode_writes(self):
        original = (self.script.parent / "maia/maia3-uci").read_bytes()
        bundled = original.replace(b" -I -u ", b" -I -B -u ")
        self.assertNotEqual(original, bundled)
        digest = hashlib.sha256(bundled).hexdigest()
        self.assertIn(digest, self.script.read_text())
        discovery = self.script.parents[1] / "Sources/TrainerCore/MaiaOpponent.swift"
        self.assertIn(digest, discovery.read_text())
        self.assertIn(hashlib.sha256(original).hexdigest(), discovery.read_text())
