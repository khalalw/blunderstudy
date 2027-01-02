"""Exercise the generated Finder records on any CI host."""
from pathlib import Path
import plistlib
import runpy
import struct
import subprocess
import tempfile
from types import SimpleNamespace
import unittest


SCRIPTS = Path(__file__).resolve().parents[1]
LAYOUT = runpy.run_path(str(SCRIPTS / "dmg-layout.py"))


class DiskImageTests(unittest.TestCase):
    def test_icons_flank_arrow_and_alias_only_references_the_volume(self):
        root = SimpleNamespace(stat=lambda: SimpleNamespace(st_ino=2, st_birthtime=100))
        background = SimpleNamespace(parent=root, name=".background.tiff",
                                     stat=lambda: SimpleNamespace(st_ino=25, st_birthtime=101))
        alias = LAYOUT["background_alias"](background)
        store = LAYOUT["finder_layout"](alias)

        def blob(item, key):
            offset = store.index(item.encode("utf-16be") + key + b"blob") + 2 * len(item) + 8
            size, = struct.unpack_from(">I", store, offset)
            return store[offset + 4:offset + 4 + size]

        self.assertFalse(plistlib.loads(blob(".", b"bwsp"))["ShowToolbar"])
        view = plistlib.loads(blob(".", b"icvp"))
        self.assertEqual(view["arrangeBy"], "none")
        self.assertEqual(view["backgroundImageAlias"], alias)
        self.assertEqual(struct.unpack_from(">HH", alias, 4), (len(alias), 2))
        self.assertEqual(struct.unpack_from(">HH17s", alias, 150), (18, 17, b"/.background.tiff"))
        self.assertTrue(alias.endswith(b"/Volumes/Blunderstudy\0\xff\xff\0\0"))

        app, y = struct.unpack_from(">II", blob("Blunderstudy.app", b"Iloc"))
        folder, other_y = struct.unpack_from(">II", blob("Applications", b"Iloc"))
        self.assertEqual((y, other_y), (192, 192))
        self.assertLess(app + view["iconSize"] / 2, 264)
        self.assertGreater(folder - view["iconSize"] / 2, 336)

    def test_refuses_to_overwrite_an_existing_image(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "existing.dmg"
            output.write_bytes(b"original")
            result = subprocess.run(["bash", SCRIPTS / "create-dmg.sh", Path(directory) / "Blunderstudy.app", output],
                                    capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(b"Usage", result.stderr)
            self.assertEqual(output.read_bytes(), b"original")
