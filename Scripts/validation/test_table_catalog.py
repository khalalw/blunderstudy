import hashlib
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

import table_catalog


class TableCatalogTests(unittest.TestCase):
    def test_material_and_order(self):
        files = list(table_catalog.names())
        self.assertEqual(len(files), 290)
        self.assertEqual(len(set(files)), 290)
        self.assertEqual(files[1::2], [name[:-1] + "z" for name in files[::2]])
        materials = [name[:-5] for name in files[::2]]
        self.assertEqual(materials[:8], ["KPvK", "KNvK", "KBvK", "KRvK", "KQvK",
                                         "KPvKP", "KNvKP", "KNvKN"])
        self.assertEqual(materials[20:24], ["KPPvK", "KNPvK", "KNNvK", "KBPvK"])
        self.assertEqual(materials[35:37], ["KPPvKP", "KPPvKN"])
        self.assertEqual(materials[110:112], ["KPPPvK", "KNPPvK"])
        self.assertEqual(materials[-1], "KQQQvK")

    def test_complete_output_or_no_output(self):
        with TemporaryDirectory() as tmp:
            folder = Path(tmp)
            command = [sys.executable, "-B", table_catalog.__file__, tmp]
            expected = []
            for name in table_catalog.names():
                path = folder / name
                data = table_catalog.HEADERS[path.suffix] + name.encode().ljust(76, b"\0")
                path.write_bytes(data)
                expected.append(f"{hashlib.sha256(data).hexdigest()}  {name}\n")
            result = subprocess.run(command, capture_output=True, text=True, check=True)
            self.assertEqual(result.stdout, "".join(expected))
            self.assertEqual(result.stderr, "")

            # Reject a bad last file before printing even the first checksum.
            for bad in [data[:-1], bytes(len(data)), None]:
                with self.subTest(missing=bad is None):
                    if bad is None:
                        path.unlink()
                    else:
                        path.write_bytes(bad)
                    result = subprocess.run(command, capture_output=True, text=True)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(result.stdout, "")
                    self.assertIn(path.name, result.stderr)
                    self.assertNotIn(tmp, result.stderr)
