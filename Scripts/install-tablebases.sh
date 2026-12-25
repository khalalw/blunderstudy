#!/bin/bash
# Install a verified, immutable local release. An interrupted download never
# changes the path used by a running app. Optionally copy a pre-fetched set.
set -euo pipefail
umask 077
manifest="$(cd "$(dirname "$0")/.." && pwd)/ChessCore/tables.sha256"
base="$(bash "$(dirname "$0")/support-path.sh" Syzygy)"
if [[ "$(shasum -a 256 "$manifest" | cut -d ' ' -f1)" != c2cef5fb96fa674312773a2ff575a5df20f327be33bc3969f162c423bfaa5a18 ]]; then
    echo "Unexpected table catalog." >&2
    exit 1
fi
mkdir -p "$base"
if [[ -f "$base/CURRENT" ]]; then
    current=$(cat "$base/CURRENT")
    if [[ "$current" =~ ^set-[a-zA-Z0-9]+$ ]] && (cd "$base/$current" && shasum -a 256 -c "$manifest") >/dev/null 2>&1; then
        echo "The installed 290 Syzygy files passed verification."
        exit 0
    fi
fi
stage=$(mktemp -d "$base/set-XXXXXXXX")
marker="$stage.pointer"
cleanup() {
    rm -f "$marker"
    if [[ ! -f "$base/CURRENT" || "$(cat "$base/CURRENT")" != "${stage##*/}" ]]; then
        rm -rf "$stage"
    fi
}
trap cleanup EXIT
while read -r hash name; do
    if [[ -n "${1:-}" ]]; then
        cp "$1/$name" "$stage/$name"
    else
        case "$name" in *.rtbw) group=wdl;; *.rtbz) group=dtz;; *) exit 1;; esac
        curl -fsS --retry 3 --max-time 300 -o "$stage/$name" \
            "https://tablebase.lichess.ovh/tables/standard/3-4-5-$group/$name"
    fi
    chmod 400 "$stage/$name"
done < "$manifest"
(cd "$stage" && shasum -a 256 -c "$manifest" > /dev/null)
printf '%s\n' "${stage##*/}" > "$marker"
mv -f "$marker" "$base/CURRENT"
echo "Installed and verified all 290 Syzygy files for three through five pieces."
