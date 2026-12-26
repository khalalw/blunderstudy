#!/bin/bash
# Package a fresh public build. Only --notarize contacts Apple's service.
set -euo pipefail

fail() { echo "$1" >&2; exit 1; }
if [[ $# != 2 && $# != 5 ]]; then
    fail "Usage: bash Scripts/package-mac.sh ENGINE_INPUTS PUBLIC_APP [--notarize 'Developer ID Application: ...' KEYCHAIN_PROFILE]"
fi
identity=-
timestamp=--timestamp=none
suffix=-local
if [[ $# = 5 ]]; then
    [[ "$3" = --notarize && "$4" = 'Developer ID Application: '?* && -n "$5" && "$5" != -* ]] ||
        fail "Notarization requires an explicit Developer ID Application identity and Keychain profile."
    identity="$4"
    timestamp=--timestamp
    suffix=
fi

inputs="$(cd "$1" && pwd -P)"
base="$(cd "$2" && pwd -P)"
cd "$(dirname "$0")/.."
root="$(pwd -P)"
[[ "$base" = "$root"/.build/public.????????/Blunderstudy.app ]] ||
    fail "Use the output from BLUNDERSTUDY_PUBLIC_BUILD=1 bash run-mac.sh --build-only."
cmp -s Packaging/Info.plist "$base/Contents/Info.plist" ||
    fail "The app must have the unmodified public Info.plist."
[[ -z "$(find "$base" -type l -print -quit)" ]] || fail "Unexpected symlink in the app."

archive=Stockfish-sf_19.tar.gz
network=nn-1a298aa575a0.nnue
work="$(mktemp -d "${TMPDIR:-/tmp}/blunderstudy-package.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
cp "$inputs/$archive" "$inputs/$network" "$work/"
(cd "$work" && shasum -a 256 -c - <<'HASHES'
519b653d0d1ffb96531d982ccbe5c6a19425e8388e0e3c2f70f34b424ab32d76  Stockfish-sf_19.tar.gz
1a298aa575a085434d29027978dc36867fe9c5bcea9376654b7a8eba1e52dfc2  nn-1a298aa575a0.nnue
HASHES
)
[[ "$(uname -s)" = Darwin && "$(uname -m)" = arm64 ]] || fail "Packaging requires an Apple silicon Mac."
codesign --verify --strict --deep "$base"
app="$work/Blunderstudy.app"
ditto --noextattr --norsrc --noqtn "$base" "$app"
contents="$app/Contents"
resources="$contents/Resources"
engine="$contents/Helpers/stockfish"
mkdir "$contents/Helpers" "$resources/Stockfish"
install -m 644 THIRD_PARTY_NOTICES.md "$resources/"

# Build the pinned engine outside the checkout. 'all' uses the verified
# network directly and bypasses the upstream make target that can download it.
tar -xzf "$work/$archive" -C "$work"
source_dir="$work/Stockfish-sf_19"
mv "$work/$network" "$source_dir/src/"
env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$work" MACOSX_DEPLOYMENT_TARGET=15.0 \
    make -C "$source_dir/src" -j4 all ARCH=apple-silicon COMP=clang \
        mac_target_flags="-mmacosx-version-min=15.0 -arch arm64"
install -m 755 "$source_dir/src/stockfish" "$engine"
install -m 644 "$source_dir/AUTHORS" "$source_dir/Copying.txt" "$source_dir/README.md" "$work/$archive" "$resources/Stockfish/"
for executable in "$contents/MacOS/Blunderstudy" "$engine"; do
    lipo "$executable" -verify_arch arm64
    if LC_ALL=C grep -aFq -e "$HOME/" -e "$root/" "$executable"; then
        fail "Private build path found in an executable."
    fi
done

bash Scripts/package-maia.sh "$inputs" "$resources/Maia" "$identity" "$timestamp"

# The migration gate uses a local dual-runtime bundle. Select the player
# before signing, independently of any files that might later go missing.
if [[ -n "${BLUNDERSTUDY_MAIA_COREML:-}" ]]; then
    [[ "$identity" = - ]] || fail "Core ML validation builds are local only."
    model="$resources/Maia.mlmodelc"
    mkdir -p "$model/analytics" "$model/weights"
    for file in analytics/coremldata.bin coremldata.bin metadata.json model.mil weights/weight.bin; do
        install -m 644 "$BLUNDERSTUDY_MAIA_COREML/$file" "$model/$file"
    done
    hash="$(cd "$model" && find . -type f | LC_ALL=C sort | xargs shasum -a 256 | shasum -a 256)"
    [[ "${hash%% *}" = 17c4b6db6c3a706954e8107efdae0bd93ad4180892b9adee5e353c216fda0d82 ]] ||
        fail "Unexpected compiled Maia model."
    plutil -insert MaiaCoreML -bool true "$contents/Info.plist"
fi

for target in "$engine" "$app"; do
    codesign --force --sign "$identity" --options runtime "$timestamp" "$target"
    codesign --verify --strict --deep "$target"
done
# Test the embedded net away from the source and input directories.
(cd "$work" && "$engine" go depth 1 > smoke.txt)
grep -q '^Stockfish 19 ' "$work/smoke.txt"
grep -q '^bestmove [a-h][1-8][a-h][1-8]' "$work/smoke.txt"

if [[ "$identity" != - ]]; then
    ditto -c -k --keepParent "$app" "$work/submit.zip"
    # Keep the submission ID even if polling fails without a result.
    submit_status=0
    xcrun notarytool submit "$work/submit.zip" --keychain-profile "$5" --no-wait --output-format plist \
        > "$work/submission.plist" || submit_status=$?
    submission="$(plutil -extract id raw "$work/submission.plist" 2>/dev/null)" || submission=
    [[ -n "$submission" && "$submission" != -* ]] ||
        fail "Apple returned no submission ID. No notarization log is available."
    echo "Apple submission $submission"
    if [[ "$submit_status" != 0 ]] ||
        ! xcrun notarytool wait "$submission" --keychain-profile "$5" --output-format plist > "$work/result.plist" ||
        ! status="$(plutil -extract status raw "$work/result.plist")" || [[ "$status" != Accepted ]]; then
        xcrun notarytool log "$submission" --keychain-profile "$5" >&2 ||
            echo "Could not retrieve Apple's log for $submission." >&2
        fail "Notarization did not complete successfully."
    fi
    xcrun stapler staple "$app"
fi

zip="Blunderstudy-arm64$suffix.zip"
ditto -c -k --keepParent "$app" "$work/$zip"
ditto -x -k "$work/$zip" "$work/verify"
verified="$work/verify/Blunderstudy.app"
codesign --verify --strict --deep "$verified"
if [[ "$identity" != - ]]; then
    xcrun stapler validate "$verified"
    spctl --assess --type execute "$verified"
fi
# Test the shipped ZIP with its own Python and a fresh home, away from build inputs.
(
cd "$work/verify"
env -i PATH=/usr/bin:/bin HOME="$work/verify" LANG=en_US.UTF-8 \
    "$verified/Contents/Resources/Maia/venv/bin/python" -I -B - <<'PY'
import chess.engine

board = chess.Board()
board.push_uci("e2e4")
for name, path, limit in [
    ("Stockfish 19", "Helpers/stockfish", chess.engine.Limit(depth=1)),
    ("Maia3", "Resources/Maia/maia3-uci", chess.engine.Limit(nodes=1)),
]:
    with chess.engine.SimpleEngine.popen_uci("Blunderstudy.app/Contents/" + path, timeout=90) as engine:
        if engine.id.get("name") != name or engine.play(board, limit).move not in board.legal_moves:
            raise SystemExit(f"Invalid reply from packaged {name}.")
        print(f"Verified legal reply from packaged {name}.")
PY
)
output="$(mktemp -d "$root/.build/distribution.XXXXXXXX")"
mv "$work/$zip" "$output/"
(cd "$output" && shasum -a 256 "$zip" > SHA256SUMS)
echo "Verified $output/$zip"
