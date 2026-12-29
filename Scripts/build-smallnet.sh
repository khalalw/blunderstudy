#!/bin/bash
# Only a local source build may fetch missing inputs. Public packaging uses
# the verified release inputs and always rebuilds from a fresh source tree.
set -euo pipefail
[[ $# = 2 ]] || { echo "Usage: bash Scripts/build-smallnet.sh INPUTS_OR_--local APP_CONTENTS" >&2; exit 1; }
inputs="$1"
contents="$2"
engine="$contents/Helpers/stockfish-19-smallnet"
fetch=0
if [[ "$inputs" = --local ]]; then
    if [[ -n "${BLUNDERSTUDY_SMALLNET_INPUTS:-}" ]]; then
        inputs="$BLUNDERSTUDY_SMALLNET_INPUTS"
    else
        inputs="$HOME/Library/Caches/Blunderstudy-release"
        mkdir -p "$inputs"
        fetch=1
    fi
fi

archive=Stockfish-sf_19.tar.gz
patch=lichess-smallnet.patch
network=nn-61e7af4bb97d.nnue
work="$(mktemp -d "${TMPDIR:-/tmp}/blunderstudy-smallnet.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
for file in "$archive" "$patch" "$network"; do
    read -r hash url < <(awk -v file="$file" '$2 == file {print $1, $3}' "$(dirname "$0")/release-inputs.txt")
    if [[ -L "$inputs/$file" || ( -e "$inputs/$file" && ! -f "$inputs/$file" ) ]]; then
        echo "Expected a regular file for $file." >&2
        exit 1
    fi
    if [[ "$fetch" = 1 && ! -f "$inputs/$file" ]]; then
        if ! curl -q -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 5 --max-time 30 \
                "$url" -o "$work/$file"; then
            echo "Could not download $file. Building without SmallNet." >&2
            exit 0
        fi
    else
        cp "$inputs/$file" "$work/"
    fi
    # Check the actual bytes to be used, including files restored by CI.
    (cd "$work" && echo "$hash  $file" | shasum -a 256 -c -)
    if [[ "$fetch" = 1 && ! -f "$inputs/$file" ]]; then
        cached="$(mktemp "$inputs/.$file.XXXXXXXX")"
        cp "$work/$file" "$cached"
        mv -f "$cached" "$inputs/$file"
    fi
done

tar -xzf "$work/$archive" -C "$work"
source_dir="$work/Stockfish-sf_19"
# Apply only the C++ feature changes. Keep native UCI and distinguish this
# variant from the full engine in diagnostics and persisted engine identities.
env -i PATH=/usr/bin:/bin HOME="$work" git -C "$source_dir" apply "$work/$patch"
sed -i '' 's/constexpr std::string_view version = "19";/constexpr std::string_view version = "19 SmallNet";/' \
    "$source_dir/src/misc.cpp"
mv "$work/$network" "$source_dir/src/"
env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$work" MACOSX_DEPLOYMENT_TARGET=15.0 \
    make -C "$source_dir/src" -j4 all ARCH=apple-silicon COMP=clang \
        mac_target_flags="-mmacosx-version-min=15.0 -arch arm64"
binary="$source_dir/src/stockfish"
lipo "$binary" -verify_arch arm64
(cd "$work" && "$binary" go depth 1 > smoke.txt)
grep -q '^Stockfish 19 SmallNet by ' "$work/smoke.txt"
grep -q '^bestmove [a-h][1-8][a-h][1-8]' "$work/smoke.txt"

mkdir -p "$contents/Helpers" "$contents/Resources/Stockfish-SmallNet"
install -m 644 "$source_dir"/{AUTHORS,Copying.txt,README.md} "$contents/Resources/Stockfish-SmallNet/"
install -m 755 "$binary" "$engine.next"
mv -f "$engine.next" "$engine"
