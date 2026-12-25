#!/bin/bash
# One-time online setup. Never invoked by the app.
set -euo pipefail
umask 077
assets="$(cd "$(dirname "$0")/maia" && pwd)"
target="$(bash "$(dirname "$0")/support-path.sh" Maia)"

fail() { echo "$1" >&2; exit 1; }
[[ "$(uname -sm)" == "Darwin arm64" ]] || fail "Local Maia requires an Apple Silicon Mac."

check_opponent() {
    "$1/venv/bin/python" -I - "$1/maia3-uci" <<'PY'
import chess, subprocess, sys
test = subprocess.run([sys.argv[1]], timeout=90, capture_output=True, text=True,
    input="uci\nisready\nposition startpos moves e2e4\ngo nodes 1\nquit\n")
lines = test.stdout.splitlines()
board = chess.Board()
board.push_uci("e2e4")
replies = [line[9:] for line in lines if line.startswith("bestmove ")]
if (test.returncode or "warning:" in test.stderr or "id name Maia3" not in lines
        or "uciok" not in lines or "readyok" not in lines or len(replies) != 1
        or replies[0] not in {move.uci() for move in board.legal_moves}):
    sys.exit("Maia failed its local UCI test.")
PY
}

# Re-running setup checks an existing installation without using the network.
if [[ -e "$target" || -L "$target" ]]; then
    [[ -d "$target" && ! -L "$target" ]] || fail "Unexpected Maia installation path."
    for file in maia3-uci downloads.txt requirements.txt; do
        cmp -s "$assets/$file" "$target/$file" ||
            fail "Move the existing Maia folder aside before installing this version."
    done
    if ! check_opponent "$target"; then
        fail "Move the damaged Maia folder aside and run setup again."
    fi
    echo "The installed Maia-3 5M passed its local UCI test."
    exit 0
fi

command -v uv >/dev/null || fail "Install uv first (brew install uv)."
mkdir -p "$(dirname "$target")"
stage=$(mktemp -d "$target.install-XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
cd "$stage"
cp "$assets"/{downloads.txt,requirements.txt,maia3-uci} .
chmod 700 maia3-uci
while read -r hash name url; do
    curl -q -fsSL --proto '=https' --proto-redir '=https' --retry 3 --max-time 300 -o "$name" "$url"
    echo "$hash  $name" | shasum -a 256 -c -
done < downloads.txt

# Keep the complete upstream source and AGPL license alongside its model card.
mkdir source
tar -xzf source.tar.gz -C source --strip-components 1
uv --no-config venv --managed-python --python 3.12.16 --relocatable venv
# chess is source-only. Bootstrap its pinned build backend before disabling
# build isolation so no unpinned build dependencies get downloaded.
grep '^setuptools==' requirements.txt |
    uv --no-config pip install --python venv --require-hashes --only-binary :all: -r -
uv --no-config pip install --python venv --require-hashes --no-build-isolation -r requirements.txt
uv --no-config pip check --python venv
# The explicit local checkpoint path needs no Hugging Face client or credentials.
cp -R source/maia3 venv/lib/python3.12/site-packages/
check_opponent "$stage"
cd ..
# A concurrent install must never nest the staging folder inside a live one.
"$stage/venv/bin/python" -I -c 'import os, sys; os.rename(sys.argv[1], sys.argv[2])' "$stage" "$target"
echo "Installed and verified the local Maia-3 5M opponent."
