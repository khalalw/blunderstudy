"""Print checksums for the three- through five-piece Syzygy files in one folder."""
import argparse
import hashlib
from itertools import product
from pathlib import Path


# Standard chess WDL and DTZ headers, as checked by shakmaty-syzygy.
HEADERS = {".rtbw": bytes.fromhex("71e8235d"), ".rtbz": bytes.fromhex("d7660ca5")}


def sides(count):
    # Highest piece first. Ascending tuples put weaker combinations first.
    return [hand for hand in product(range(5), repeat=count)
            if hand == tuple(sorted(hand, reverse=True))]


def names():
    for left, right in [(1, 0), (1, 1), (2, 0), (2, 1), (3, 0)]:
        for a, b in product(sides(left), sides(right)):
            if left == right and a < b:  # Skip color mirrors.
                continue
            material = "v".join("K" + "".join("PNBRQ"[i] for i in hand) for hand in (a, b))
            for suffix in HEADERS:
                yield material + suffix


def checksum(path):
    try:
        if path.is_symlink() or not path.is_file() or path.stat().st_size % 64 != 16:
            raise ValueError(f"Missing or invalid table: {path.name}")
        with path.open("rb") as table:
            header = table.read(4)
            if header != HEADERS[path.suffix]:
                raise ValueError(f"Wrong table header: {path.name}")
            digest = hashlib.sha256(header)
            for chunk in iter(lambda: table.read(1024 * 1024), b""):
                digest.update(chunk)
            return digest.hexdigest()
    except OSError:
        raise ValueError(f"Cannot read table: {path.name}") from None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    try:
        rows = [f"{checksum(args.directory / name)}  {name}" for name in names()]
    except ValueError as error:
        parser.error(str(error))
    print("\n".join(rows))


if __name__ == "__main__":
    main()
