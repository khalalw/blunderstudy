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
    profile="$5"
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
smallnet="$contents/Helpers/stockfish-19-smallnet"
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
install -m 644 "$source_dir/AUTHORS" "$source_dir/Copying.txt" "$source_dir/README.md" "$resources/Stockfish/"
bash Scripts/build-smallnet.sh "$inputs" "$contents"
for executable in "$contents/MacOS/Blunderstudy" "$engine" "$smallnet"; do
    lipo "$executable" -verify_arch arm64
    if LC_ALL=C grep -aFq -e "$HOME/" -e "$root/" "$executable"; then
        fail "Private build path found in an executable."
    fi
done

bash Scripts/package-maia.sh "$inputs" "$resources/Maia.mlmodelc"
bash Scripts/package-maia.sh --murphy-fast "$inputs" "$resources/MurphyFast.mlmodelc"
[[ -z "$(find "$contents" \( -iname '*python*' -o -iname '*torch*' -o -name '*.py' -o -name '*.pyc' -o -name '*.pt' \
    -o -name 'maia3-uci' -o -name 'venv' \) -print -quit)" ]] || fail "Unexpected model runtime or checkpoint in app."

sparkle="$(dirname "$base")/sparkle"
bash Scripts/package-sparkle.sh embed "$sparkle" "$work" "$identity"
for target in "$engine" "$smallnet" "$app"; do
    # Library validation requires a Team ID shared by the app and framework.
    if [[ "$target" = "$app" && "$identity" = - ]]; then
        codesign --force --sign - "$timestamp" "$target"
    else
        codesign --force --sign "$identity" --options runtime "$timestamp" "$target"
    fi
    codesign --verify --strict --deep "$target"
done
# Test the embedded net away from the source and input directories.
(cd "$work" && "$engine" go depth 1 > smoke.txt)
grep -q '^Stockfish 19 by ' "$work/smoke.txt"
grep -q '^bestmove [a-h][1-8][a-h][1-8]' "$work/smoke.txt"
(cd "$work" && "$smallnet" go depth 1 > smallnet.txt)
grep -q '^Stockfish 19 SmallNet by ' "$work/smallnet.txt"
grep -q '^bestmove [a-h][1-8][a-h][1-8]' "$work/smallnet.txt"

notarize() {
    local archive="$1" target="$2" submit_status=0 submission status
    # Keep the submission ID even if polling fails without a result.
    xcrun notarytool submit "$archive" --keychain-profile "$profile" --no-wait --output-format plist \
        > "$work/submission.plist" || submit_status=$?
    submission="$(plutil -extract id raw "$work/submission.plist" 2>/dev/null)" || submission=
    [[ -n "$submission" && "$submission" != -* ]] ||
        fail "Apple returned no submission ID. No notarization log is available."
    echo "Apple submission $submission"
    if [[ "$submit_status" != 0 ]] ||
        ! xcrun notarytool wait "$submission" --keychain-profile "$profile" --output-format plist > "$work/result.plist" ||
        ! status="$(plutil -extract status raw "$work/result.plist")" || [[ "$status" != Accepted ]]; then
        xcrun notarytool log "$submission" --keychain-profile "$profile" >&2 ||
            echo "Could not retrieve Apple's log for $submission." >&2
        fail "Notarization did not complete successfully."
    fi
    xcrun stapler staple "$target"
}

if [[ "$identity" != - ]]; then
    ditto -c -k --keepParent "$app" "$work/submit.zip"
    notarize "$work/submit.zip" "$app"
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
# Use the release build's verifier outside the bundle and a fresh home.
(
cd "$work/verify"
env -i PATH=/usr/bin:/bin HOME="$work/verify" CFFIXED_USER_HOME="$work/verify" LANG=en_US.UTF-8 \
    "$(dirname "$base")/PackageSmoke" "$verified"
)
# Both downloads carry the same app, including its offline ticket.
dmg="Blunderstudy-arm64$suffix.dmg"
bash Scripts/create-dmg.sh "$app" "$work/$dmg"
if [[ "$identity" != - ]]; then
    codesign --sign "$identity" --timestamp "$work/$dmg"
    notarize "$work/$dmg" "$work/$dmg"
    codesign --verify --strict "$work/$dmg"
    xcrun stapler validate "$work/$dmg"
    spctl --assess --type open --context context:primary-signature "$work/$dmg"
fi

bash Scripts/package-sparkle.sh feed "$sparkle" "$work" "$identity" "$zip"
output="$(mktemp -d "$root/.build/distribution.XXXXXXXX")"
mv "$work/$zip" "$work/$dmg" "$work/feed/appcast.xml" "$output/"
(cd "$output" && shasum -a 256 "$zip" "$dmg" appcast.xml > SHA256SUMS)
echo "Verified $output/$dmg"
echo "Verified $output/$zip"
