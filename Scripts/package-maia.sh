#!/bin/bash
# Build the offline Maia opponent. Only the packager needs uv and its warm
# cache. See [input archives and cache preparation](../docs/release.md#package-the-mac-app).
set -euo pipefail
fail() { echo "$1" >&2; exit 1; }
[[ $# = 4 ]] || fail "Usage: bash Scripts/package-maia.sh INPUTS NEW_DIRECTORY IDENTITY TIMESTAMP"
inputs="$(cd "$1" && pwd -P)"
destination="$2"
identity="$3"
timestamp="$4"
if [[ "$identity" = - ]]; then
    [[ "$timestamp" = --timestamp=none ]] || fail "Unexpected local signing options."
else
    [[ "$identity" = 'Developer ID Application: '?* && "$timestamp" = --timestamp ]] ||
        fail "Expected a Developer ID Application identity and timestamp."
fi
[[ ! -e "$destination" && ! -L "$destination" ]] || fail "Maia requires a new directory."
assets="$(cd "$(dirname "$0")/maia" && pwd -P)"
work="$(mktemp -d "$(dirname "$destination")/.maia.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
maia="$work/Maia"
mkdir "$maia"
cp "$assets"/{downloads.txt,requirements.txt} "$maia/"
while read -r hash name url; do
    cat "$inputs/$name" > "$maia/$name"
    (cd "$maia" && echo "$hash  $name" | shasum -a 256 -c -)
done < "$assets/downloads.txt"
# python-build-standalone 3.12.16+20261124 aarch64-apple-darwin-pgo+lto-full
# includes all linked library notices, unlike the install-only archive.
cat "$inputs/cpython-3.12.16.tar.zst" > "$work/cpython-3.12.16.tar.zst"
(cd "$work" && echo '81b62b65b488903f24d434af2f36160f3c91e87a315dca89b2445ab0130d3705  cpython-3.12.16.tar.zst' | shasum -a 256 -c -)
[[ "$(uname -sm)" = "Darwin arm64" ]] || fail "Packaging requires an Apple silicon Mac."
tar -xf "$work/cpython-3.12.16.tar.zst" -C "$work" python/install python/licenses
python="$work/python/install/bin/python3.12"
build="$work/build"

# Build only in disposable directories. Never copy an installed user's venv.
# Copy mode prevents signing or permission changes from touching uv's cache.
uv --no-config --offline venv --python "$python" "$build"
install_deps() {
    uv --no-config --offline pip install --python "$build" --link-mode copy --require-hashes "$@"
}
grep '^setuptools==' "$maia/requirements.txt" | install_deps --only-binary :all: -r -
install_deps --no-build-isolation -r "$maia/requirements.txt"
uv --no-config --offline pip check --python "$build"

# Keep only the self-contained interpreter, stdlib and pinned packages. The
# standalone interpreter embeds its own libpython. It needs no venv symlinks,
# site-specific launchers, Tcl/Tk, pip, static build libraries or test fixtures.
lib="$maia/venv/lib/python3.12"
site="$lib/site-packages"
mkdir -p "$maia/venv/bin" "$maia/venv/lib" "$work/source"
install -m 755 "$python" "$maia/venv/bin/python"
mv "$work/python/licenses" "$maia/"
mv "$work/python/install/lib/python3.12" "$lib"
rm -rf "$site" "$lib"/{config-3.12-darwin,ensurepip,idlelib,lib-dynload,test,tkinter}
mkdir "$lib/lib-dynload"
mv "$build/lib/python3.12/site-packages" "$site"
find "$lib" -name __pycache__ -type d -prune -exec rm -rf {} +
tar -xzf "$maia/source.tar.gz" -C "$work/source" --strip-components 1
mv "$work/source/LICENSE" "$maia/"
mv "$work/source/maia3" "$site/"
# Isolated mode ignores PYTHONDONTWRITEBYTECODE. Pass -B explicitly so Python
# never writes bytecode into the signed app, even if its owner can write there.
sed 's/ -I -u / -I -B -u /' "$assets/maia3-uci" > "$maia/maia3-uci"
chmod 755 "$maia/maia3-uci"
(cd "$maia" && echo 'd849368d710bdda3976909aeac5d06df93307bc874beaafd1007e57ab8510cfd  maia3-uci' | shasum -a 256 -c -)
[[ -z "$(find "$maia" -type l -print -quit)" ]] || fail "Unexpected link in the packaged Maia player."
chmod -R a+rX "$maia"
if LC_ALL=C grep -aRFq -e "$HOME/" -e "$work/" -e "$assets/" "$maia"; then
    fail "Private build path found in the packaged Maia player."
else
    [[ $? = 1 ]] || fail "Could not check packaged Maia for private paths."
fi

# Sign nested Mach-O files before the app. Only the local ad hoc Python
# process lacks a team ID for loading PyTorch, so it runs without the hardened
# runtime. Developer ID builds require hardened runtime for every binary.
find "$maia" -type f \( -name '*.so' -o -name '*.dylib' -o -path '*/torch/bin/*' -o -name python \) -print0 |
while IFS= read -r -d '' target; do
    lipo "$target" -verify_arch arm64
    options=(--force --sign "$identity" "$timestamp")
    if [[ "$identity" != - || "$target" != "$maia/venv/bin/python" ]]; then
        options+=(--options runtime)
    fi
    codesign "${options[@]}" "$target"
    codesign --verify --strict "$target"
done

# Exercise the signed player after relocation, using only bundled files.
mv "$maia" "$destination"
"$destination/venv/bin/python" -I -B - "$destination/maia3-uci" <<'PY'
import chess, subprocess, sys
result = subprocess.run([sys.argv[1]], timeout=90, capture_output=True, text=True,
    input="uci\nisready\nposition startpos moves e2e4\ngo nodes 1\nquit\n")
lines = result.stdout.splitlines()
board = chess.Board()
board.push_uci("e2e4")
moves = [line[9:] for line in lines if line.startswith("bestmove ")]
if (result.returncode or "id name Maia3" not in lines or "uciok" not in lines or "readyok" not in lines
        or len(moves) != 1 or moves[0] not in {move.uci() for move in board.legal_moves}):
    sys.exit("Bundled Maia failed its offline UCI check.")
PY
[[ -z "$(find "$destination" -name '*.pyc' -print -quit)" ]] || fail "Unexpected bytecode in packaged Maia."
echo "Verified bundled Maia-3 5M."
