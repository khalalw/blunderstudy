"""Write a single Finder icon view without running Finder or saving host paths."""
from pathlib import Path
import plistlib
from struct import pack
import sys


def background_alias(file):
    # Finder's backgroundImageAlias expects a v2 alias. Include only the HFS+
    # image and its root-level file. A system bookmark also records the build
    # Mac's volume ID and the local path of the writable disk image.
    volume = b"Blunderstudy"
    name = file.name.encode("ascii")
    path = b"/" + name
    mount = b"/Volumes/" + volume
    tags = pack(f">HH{len(path)}s", 18, len(path), path) + bytes(len(path) % 2)
    tags += pack(f">HH{len(mount)}s", 19, len(mount), mount) + bytes(len(mount) % 2)
    tags += pack(">hH", -1, 0)

    def created(stat):
        return int(stat.st_birthtime) + 2082844800  # Seconds since 1904

    root, image = file.parent.stat(), file.stat()
    return pack(">4xHHH28pI2sHI64pII8xhhI12x", 150 + len(tags), 2, 0, volume, created(root),
                b"H+", 5, root.st_ino, name, image.st_ino, created(image), -1, -1, 0xD02) + tags


def finder_layout(alias):
    def plist(options):
        return plistlib.dumps(options, fmt=plistlib.FMT_BINARY)

    def blob(name, key, data):
        return pack(">I", len(name)) + name.encode("utf-16be") + key + b"blob" + pack(">I", len(data)) + data

    window = dict(WindowBounds="{{240, 180}, {600, 368}}", ShowStatusBar=False, ShowPathbar=False,
                  ShowToolbar=False, ShowSidebar=False, ShowTabView=False, ContainerShowSidebar=False)
    view = dict(viewOptionsVersion=1, backgroundType=2, backgroundImageAlias=alias,
                backgroundColorRed=1.0, backgroundColorGreen=1.0, backgroundColorBlue=1.0,
                iconSize=128.0, textSize=13.0, arrangeBy="none", labelOnBottom=True, showIconPreview=True,
                showItemInfo=False, gridSpacing=100.0, gridOffsetX=0.0, gridOffsetY=0.0,
                scrollPositionX=0.0, scrollPositionY=0.0)
    records = [
        blob(".", b"bwsp", plist(window)),
        blob(".", b"icvp", plist(view)),
        pack(">IH", 1, ord(".")) + b"vSrnlong" + pack(">I", 1),
        pack(">IH", 1, ord(".")) + b"vstltypeicnv",
        blob("Applications", b"Iloc", pack(">IIii", 452, 192, -1, -65536)),
        blob("Blunderstudy.app", b"Iloc", pack(">IIii", 148, 192, -1, -65536)),
    ]

    # Single-leaf .DS_Store. Offsets are relative to the four-byte prefix.
    # https://metacpan.org/dist/Mac-Finder-DSStore/view/DSStoreFormat.pod
    header = pack(">I4sIII16x", 1, b"Bud1", 2048, 2048, 2048)
    tree = pack(">IIIII", 2, 0, len(records), 1, 4096)
    # The three blocks (directory, tree header, leaf) encode log2(size) in the low bits.
    directory = pack(">IIIII", 3, 0, 2048 | 11, 32 | 5, 4096 | 12).ljust(1032, b"\0")
    directory += pack(">I5pI", 1, b"DSDB", 1)
    for power in range(32):
        free = 6 <= power < 11 or 13 <= power < 31
        directory += pack(">II", 1, 1 << power) if free else pack(">I", 0)
    leaf = pack(">II", 0, len(records)) + b"".join(records)
    if len(leaf) > 4096:
        raise ValueError("Installer layout exceeds one page.")
    return ((header + tree).ljust(2052, b"\0") + directory.ljust(2048, b"\0") + leaf.ljust(4096, b"\0"))


if __name__ == "__main__":
    root = Path(sys.argv[1])
    (root / ".DS_Store").write_bytes(finder_layout(background_alias(root / ".background.tiff")))
