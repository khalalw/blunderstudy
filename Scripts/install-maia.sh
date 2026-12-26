#!/bin/bash
# One-time source-build setup. Never invoked by the app.
set -euo pipefail
umask 077
scripts="$(cd "$(dirname "$0")" && pwd)"
target="$(bash "$scripts/support-path.sh" Maia)"
fail() { echo "$1" >&2; exit 1; }
[[ $# -le 1 ]] || fail "Usage: bash Scripts/install-maia.sh [LOCAL_ARCHIVE]"
[[ "$(uname -sm)" == "Darwin arm64" ]] || fail "Local Maia requires an Apple silicon Mac."
if [[ -d "$(dirname "$target")/Maia" ]]; then
    echo "The old Maia folder is untouched. Once you switch, you can delete $(dirname "$target")/Maia."
fi
if [[ -e "$target" || -L "$target" ]]; then
    bash "$scripts/package-maia.sh" --check "$target" ||
        fail "Move the damaged or outdated $target aside and run setup again."
else
    read -r hash name url < "$scripts/maia/model.txt"
    mkdir -p "$(dirname "$target")"
    stage="$(mktemp -d)"
    trap 'rm -rf "$stage"' EXIT
    if [[ $# == 1 ]]; then
        cp "$1" "$stage/$name"
    else
        curl -q -fsSL --proto '=https' --proto-redir '=https' --retry 3 --max-time 300 -o "$stage/$name" "$url"
    fi
    bash "$scripts/package-maia.sh" "$stage" "$target"
fi
echo "Verified Maia-3 5M. Choose Test Maia in Settings → Resources to try a move."
