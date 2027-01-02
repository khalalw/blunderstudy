#!/bin/bash
# Shared by source installs and release packaging. No network access.
set -euo pipefail
fail() { echo "$1" >&2; exit 1; }
model=Maia.mlmodelc
pin=5e66e4794a377b65dab6b4f6c4dbd693f856504623af48957e95cdb903eda10f
if [[ "${1:-}" == --murphy-fast ]]; then
    shift
    model=MurphyFast.mlmodelc
    pin=1cba7ef23db8284828d41367b6fd208dcc2971c827e87a27ef890ef2bd0d1e1e
fi
[[ $# == 2 ]] || fail "Usage: bash Scripts/package-maia.sh [--murphy-fast] INPUTS_OR_--check TARGET"
target="$2"
verify() (
    [[ -d "$1" && ! -L "$1" ]] || exit 1
    cd "$1" || exit 1
    [[ -z "$(find . ! -type d ! -type f -print -quit)" ]] || exit 1
    [[ "$(find . -type d | LC_ALL=C sort)" == $'.\n./analytics\n./weights' ]] || exit 1
    digest=$(find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256) || exit 1
    [[ "${digest%% *}" == "$pin" ]]
)
if [[ "$1" == --check ]]; then
    verify "$target" || fail "Model verification failed."
    exit 0
fi
[[ ! -e "$target" && ! -L "$target" ]] || fail "$model needs a new directory."
# Serialize installs so a racing mv cannot nest a model inside another.
work="$target.installing"
mkdir -m 700 "$work" || fail "Cannot stage model at $work. Check for an unfinished installation."
trap 'rm -rf "$work"' EXIT
if [[ "$model" == Maia.mlmodelc ]]; then
    read -r hash name url < "$(dirname "$0")/maia/model.txt"
    cp "$1/$name" "$work/$name"
    (cd "$work" && echo "$hash  $name" | shasum -a 256 -c -)
    tar -xzf "$work/$name" -C "$work"
else
    # Copy only regular model files, with fresh permissions and no cached metadata.
    verify "$1/$model" || fail "Invalid $model input."
    umask 022
    mkdir -p "$work/$model/"{analytics,weights}
    for file in analytics/coremldata.bin coremldata.bin metadata.json model.mil weights/weight.bin; do
        cat "$1/$model/$file" > "$work/$model/$file"
    done
fi
verify "$work/$model" || fail "Model verification failed."
[[ ! -e "$target" && ! -L "$target" ]] || fail "$model needs a new directory."
mv "$work/$model" "$target"
