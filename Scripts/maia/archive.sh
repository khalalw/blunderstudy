#!/bin/bash
# Developer-only. Build the two immutable assets for a model release.
set -euo pipefail
[[ $# == 2 ]] || { echo "Usage: bash Scripts/maia/archive.sh MODEL.mlmodelc OUTPUT" >&2; exit 2; }
model="$(cd "$1" && pwd)"
mkdir -p "$2"
out="$(cd "$2" && pwd)"
cd "$(dirname "$0")/../.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export TZ=UTC COPYFILE_DISABLE=1 LC_ALL=C

archive() (
    cd "$work"
    name="$1"
    shift
    chmod 644 "$@"
    touch -t 202601010000 "$@"
    tar --no-mac-metadata --format ustar --uid 0 --gid 0 --uname root --gname wheel -cf - "$@" |
        gzip -n > "$out/$name"
    cd "$out"
    shasum -a 256 "$name" | tee "$name.sha256"
)

mkdir -p "$work/Maia.mlmodelc/"{weights,analytics}
files=()
for file in analytics/coremldata.bin coremldata.bin metadata.json model.mil weights/weight.bin; do
    cp "$model/$file" "$work/Maia.mlmodelc/$file"
    files+=("Maia.mlmodelc/$file")
done
cp Licenses/AGPL-3.0.txt "$work/"
sed -n '/^## Maia in the packaged Mac app/,/^## Optional software/{ /^## Optional software/!p; }' THIRD_PARTY_NOTICES.md > "$work/NOTICE.txt"
test -s "$work/NOTICE.txt"
archive Maia3-5M-CoreML-v1.tar.gz "${files[@]}" AGPL-3.0.txt NOTICE.txt

cache="$HOME/Library/Caches/Blunderstudy-release"
mkdir -p "$cache"
cp Scripts/validation/maia_coreml/sources.txt "$work/"
files=()
while read -r hash name url; do
    if [[ -f "$cache/$name" ]]; then
        cp "$cache/$name" "$work/$name"
    else
        curl -q -fsSL --retry 3 --proto '=https' --proto-redir '=https' "$url" -o "$work/$name"
    fi
    (cd "$work" && echo "$hash  $name" | shasum -a 256 -c -)
    files+=("$name")
done < "$work/sources.txt"
archive Maia3-conversion-sources-v1.tar.gz sources.txt "${files[@]}"
