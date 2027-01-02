"""Exercise the real hash and installation paths using tiny local archives."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import unittest


class MaiaPackageTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        scripts = Path(__file__).resolve().parents[1]
        for script in ("install-maia.sh", "package-maia.sh", "support-path.sh"):
            shutil.copy(scripts / script, self.root)
        self.package = self.root / "package-maia.sh"
        (self.root / "maia").mkdir()
        self.support = self.root / "Library/Application Support/Blunderstudy"
        self.target = self.support / "Maia.mlmodelc"
        self.support.mkdir(parents=True)
        self.legacy = self.support / "Maia"
        self.legacy.mkdir()
        (self.legacy / "marker").write_text("keep")
        self.archive = self.root / "model.tar.gz"
        model = self.root / "Maia.mlmodelc"
        listing = ""
        for name in ("analytics/coremldata.bin", "coremldata.bin", "metadata.json", "model.mil", "weights/weight.bin"):
            file = model / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(name)
            listing += hashlib.sha256(file.read_bytes()).hexdigest() + "  ./" + name + "\n"
        with tarfile.open(self.archive, "w:gz") as tar:
            tar.add(model, model.name)
        digest = hashlib.sha256(self.archive.read_bytes()).hexdigest()
        (self.root / "maia/model.txt").write_text(f"{digest}  model.tar.gz  https://example.invalid/test\n")
        swift = (scripts.parent / "Sources/TrainerCore/MaiaModel.swift").read_text()
        real_pin = swift.split('static let sha256 = "')[1].split('"')[0]
        self.assertIn(real_pin, self.package.read_text())
        self.pin = hashlib.sha256(listing.encode()).hexdigest()
        self.package.write_text(self.package.read_text().replace(real_pin, self.pin))
        for name, output in [("uname", "echo Darwin arm64"), ("curl", "echo unexpected network >&2; exit 1")]:
            stub = self.root / name
            stub.write_text("#!/bin/sh\n" + output + "\n")
            stub.chmod(0o755)

    def install(self, *args, succeeds=False):
        result = subprocess.run(["bash", self.root / "install-maia.sh", *args], text=True, capture_output=True,
                                env=dict(os.environ, HOME=str(self.root), PATH=f"{self.root}:{os.environ['PATH']}"))
        self.assertEqual(result.returncode == 0, succeeds, result.stdout + result.stderr)
        self.assertFalse((self.support / "Maia.mlmodelc.installing").exists())
        self.assertEqual((self.legacy / "marker").read_text(), "keep")
        self.assertNotIn("unexpected network", result.stderr)
        return result.stdout + result.stderr

    def test_local_install_then_offline_verification_and_damage(self):
        self.assertIn("can delete", self.install(self.archive, succeeds=True))
        self.install(succeeds=True)
        (self.target / "weights/weight.bin").write_text("bad")
        self.assertIn("damaged", self.install())
        self.assertEqual((self.target / "weights/weight.bin").read_text(), "bad")

    def test_rejects_invalid_archive_before_extracting(self):
        self.archive.write_bytes(b"wrong archive")
        self.assertIn("FAILED", self.install(self.archive))
        self.assertFalse(self.target.exists())

    def test_rejects_link_or_unexpected_entry(self):
        self.target.symlink_to(self.root / "Maia.mlmodelc")
        self.install()
        self.target.unlink()
        self.install(self.archive, succeeds=True)
        extra = self.target / "extra"
        extra.mkdir()
        self.install()
        extra.rmdir()
        extra.symlink_to(self.legacy)
        self.install()

    def test_rejects_wrong_model_digest_even_in_pinned_archive(self):
        self.package.write_text(self.package.read_text().replace(self.pin, "0" * 64))
        self.install(self.archive)
        self.assertFalse(self.target.exists())

    def test_murphy_fast_preserves_the_pin_and_rejects_damaged_cache_entries(self):
        swift = Path(__file__).resolve().parents[2] / "Sources/TrainerCore/MurphyFast.swift"
        pin = swift.read_text().split('static let sha256 = "')[1].split('"')[0]
        self.assertIn(pin, self.package.read_text())
        model = self.root / "MurphyFast.mlmodelc"
        shutil.copytree(self.root / "Maia.mlmodelc", model)
        target = self.support / model.name

        def package():
            return subprocess.run(["bash", self.package, "--murphy-fast", self.root, target],
                                  text=True, capture_output=True)

        # Even a verified Maia model must not pass Murphy's digest check.
        self.assertNotEqual(package().returncode, 0)
        self.package.write_text(self.package.read_text().replace(pin, self.pin))
        result = package()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((target / "weights/weight.bin").read_text(), "weights/weight.bin")
        self.assertNotEqual(package().returncode, 0)
        shutil.rmtree(target)
        extra = model / "extra"
        extra.mkdir()
        self.assertNotEqual(package().returncode, 0)
        extra.rmdir()
        weights = model / "weights/weight.bin"
        weights.write_bytes(b"changed")
        self.assertNotEqual(package().returncode, 0)
        weights.unlink()
        weights.symlink_to(self.root / "Maia.mlmodelc/weights/weight.bin")
        self.assertNotEqual(package().returncode, 0)
        self.assertFalse(target.exists())
