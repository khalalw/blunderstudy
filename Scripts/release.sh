#!/bin/bash
# Build from a checked source export. Only the two-argument form can submit a draft.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$(pwd -P)"
export PATH="$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:/usr/local/opt/rustup/bin:$PATH"
export GH_PROMPT_DISABLED=1 GIT_TERMINAL_PROMPT=0
unset GH_DEBUG
fail() { echo "$1" >&2; exit 1; }

if [[ $# = 1 && ( "$1" = --prepare || "$1" = --dry-run ) ]]; then
    mode="$1"
elif [[ $# = 2 && ( "$1" = 'Developer ID Application: '?* || "$1" = --auto-identity ) && -n "$2" && "$2" != -* ]]; then
    mode=release
    identity="$1"
    profile="$2"
else
    fail "Usage: bash Scripts/release.sh --prepare | --dry-run | ('Developer ID Application: ...' | --auto-identity) KEYCHAIN_PROFILE"
fi

sha="$(git rev-parse --verify HEAD)"
check_checkout() {
    local changes
    changes="$(git status --porcelain --untracked-files=all)" || fail "Could not verify checkout status."
    [[ -z "$changes" ]] || fail "Commit or remove all local changes before building."
    [[ "$(git rev-parse HEAD)" = "$sha" ]] || fail "HEAD changed during the build."
    if [[ "$mode" = release ]]; then
        [[ "$(git symbolic-ref -q HEAD)" = refs/heads/main ]] || fail "Release only from main."
        [[ "$(git rev-parse --verify refs/remotes/origin/main)" = "$sha" ]] || fail "HEAD must match origin/main."
    fi
}

version="$(plutil -extract CFBundleShortVersionString raw Packaging/Info.plist)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Invalid app version."
tag="v$version"
repo=github.com/khalalw/blunderstudy
check_remote() {
    python3 Scripts/release-checks.py "$sha"
    local tags
    tags="$(gh api --hostname github.com "repos/khalalw/blunderstudy/git/matching-refs/tags/$tag" \
        --jq '.[].ref' 2>/dev/null)" || fail "Could not verify release tags."
    if grep -Fxq "refs/tags/$tag" <<< "$tags"; then fail "$tag already exists."; fi
}

check_checkout
if [[ "$mode" = release ]]; then
    # Ask only for valid signing identities (certificate paired with a private key).
    names="$(security find-identity -v -p codesigning | awk -F'"' '$2 ~ /^Developer ID Application: / {print $2}')" ||
        fail "Could not check Developer ID Application certificates in Keychain."
    if [[ "$identity" = --auto-identity ]]; then
        [[ "$names" != *$'\n'* ]] || fail "Multiple Developer ID Application identities. Specify the exact certificate name."
        identity="$names"
    fi
    [[ -n "$identity" && "$identity" != *$'\n'* ]] && grep -Fxq "$identity" <<< "$names" ||
        fail "Missing valid Developer ID Application certificate and private key in Keychain. Check the certificate name."
    check_remote
fi

[[ "$(uname -sm)" = "Darwin arm64" ]] || fail "Use an Apple silicon Mac."
xcodebuild -version
xcodebuild -checkFirstLaunchStatus
work="$(mktemp -d /private/tmp/blunderstudy-release.XXXXXXXX)"
trap 'rm -rf "$work"' EXIT
cache="$HOME/Library/Caches/Blunderstudy-release"
mkdir -p "$cache" "$work/inputs" "$work/dependencies" "$work/assets"
python3 Scripts/check-public-source.py --output "$work/assets/Blunderstudy-source.tar.gz"
tar -xzf "$work/assets/Blunderstudy-source.tar.gz" -C "$work"
cd "$work/Blunderstudy"

# Copy only the named, verified files. Never ship arbitrary cache contents.
get_files() {
    local manifest="$1" directory="$2" hash name url
    while read -r hash name url; do
        if [[ ! -f "$cache/$name" ]]; then
            [[ "$mode" != --dry-run ]] || fail "Missing $name. Run bash Scripts/release.sh --prepare first."
            curl -q -fsSL --retry 3 --proto '=https' --proto-redir '=https' "$url" -o "$work/download"
            echo "$hash  $work/download" | shasum -a 256 -c -
            mv "$work/download" "$cache/$name"
        fi
        cat "$cache/$name" > "$directory/$name"
        (cd "$directory" && echo "$hash  $name" | shasum -a 256 -c -) ||
            fail "Invalid cached $name. Remove that file from the release cache and prepare again."
    done < "$manifest"
}
get_files Scripts/release-inputs.txt "$work/inputs"
get_files Scripts/maia/downloads.txt "$work/inputs"
get_files Scripts/maia/model.txt "$work/inputs"
get_files Scripts/maia/conversion-sources.txt "$work/assets"

# Conversion needs the pinned Python tooling only once, on the release Mac.
# Never rebuild a missing model during an offline rehearsal.
fast=MurphyFast.mlmodelc
if [[ ! -e "$cache/$fast" && ! -L "$cache/$fast" ]]; then
    [[ "$mode" != --dry-run ]] || fail "Missing $fast. Run bash Scripts/release.sh --prepare first."
    bash Scripts/validation/maia_coreml/murphy-fast.sh "$work/inputs/murphy-fast.pt" "$work/fast"
    bash Scripts/package-maia.sh --murphy-fast "$work/fast" "$cache/$fast"
fi
bash Scripts/package-maia.sh --murphy-fast "$cache" "$work/inputs/$fast"

url="$(plutil -extract pins.0.location raw Package.resolved)"
revision="$(plutil -extract pins.0.state.revision raw Package.resolved)"
mirror="$cache/swift-fsrs-$revision.git"
if [[ "$mode" != --dry-run ]]; then
    if [[ ! -d "$mirror" ]]; then git clone --bare "$url" "$mirror"; fi
    (cd ChessCore && cargo fetch --locked)
fi
git -C "$mirror" archive --prefix=swift-fsrs/ --format=tar.gz "$revision" > "$work/dependencies/swift-fsrs.tar.gz" ||
    fail "Missing pinned Swift source. Run bash Scripts/release.sh --prepare first."
if [[ "$mode" = --prepare ]]; then echo "Prepared the offline release cache."; exit 0; fi

# Constrain SwiftPM's git transport even when its own repository cache is cold.
export GIT_ALLOW_PROTOCOL=file GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.file://$mirror.insteadOf" GIT_CONFIG_VALUE_0="$url"
export CARGO_NET_OFFLINE=true
(cd ChessCore && cargo vendor --quiet --locked --offline --versioned-dirs "$work/dependencies/crates" >/dev/null)
cp "$work/inputs"/Sparkle-*-source.tar.gz "$work/dependencies/"
COPYFILE_DISABLE=1 tar --no-mac-metadata --uid 0 --gid 0 --uname root --gname wheel \
    -czf "$work/assets/Blunderstudy-dependencies.tar.gz" -C "$work" dependencies
# Ship both helpers' inputs separately. The app source export contains the build scripts.
stockfish=(Stockfish-sf_19.tar.gz nn-1a298aa575a0.nnue lichess-smallnet.patch nn-61e7af4bb97d.nnue)
for name in "${stockfish[@]}"; do cp "$work/inputs/$name" "$work/assets/"; done
cp "$work/inputs/"{maia3-5m.pt,MODEL.md,Murphy-2-source.tar.gz,murphy-fast.pt} \
    LICENSE Licenses/AGPL-3.0.txt THIRD_PARTY_NOTICES.md "$work/assets/"
cp "$work/inputs/source.tar.gz" "$work/assets/Maia3-source.tar.gz"

BLUNDERSTUDY_RELEASE_INPUTS="$work/inputs" BLUNDERSTUDY_PUBLIC_BUILD=1 bash run-mac.sh --build-only
# This source tree was freshly extracted and has exactly one public app.
app=(.build/public.????????/Blunderstudy.app)
[[ ${#app[@]} = 1 && -d "${app[0]}" ]] || fail "Expected one fresh public build."
if [[ "$mode" = release ]]; then
    (cd "$root"; check_checkout; check_remote)
    # v0.7.0 was the last ZIP-only release. Later builds must be able to
    # verify the previous feed with the same key used for the new one.
    previous="$(gh release view --repo "$repo" --json tagName --jq .tagName)"
    [[ "$previous" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Could not identify the previous stable release."
    if [[ "$previous" != v0.7.0 ]]; then
        gh release download "$previous" --repo "$repo" --pattern appcast.xml --dir "$work"
        "$(dirname "${app[0]}")/sparkle/bin/sign_update" --account io.github.khalalw.blunderstudy \
            --verify "$work/appcast.xml" || fail "The Sparkle key does not match the previous release."
        old_build="$(xmllint --xpath 'string(/rss/channel/item/*[local-name()="version"])' "$work/appcast.xml")"
        build="$(plutil -extract CFBundleVersion raw Packaging/Info.plist)"
        [[ "$old_build" =~ ^[0-9]+$ && "$build" =~ ^[0-9]+$ && "$build" -gt "$old_build" ]] ||
            fail "Increment CFBundleVersion for Sparkle."
    fi
    bash Scripts/package-mac.sh "$work/inputs" "${app[0]}" --notarize "$identity" "$profile"
    download=Blunderstudy-arm64
else
    bash Scripts/package-mac.sh "$work/inputs" "${app[0]}"
    download=Blunderstudy-arm64-local
fi
mv .build/distribution.????????/{"$download".zip,"$download".dmg,appcast.xml} "$work/assets/"
cd "$root"
mkdir -p .build
output="$(mktemp -d "$root/.build/distribution.XXXXXXXX")"
assets=("$download.dmg" "$download.zip" appcast.xml Blunderstudy-source.tar.gz Blunderstudy-dependencies.tar.gz "${stockfish[@]}"
        Maia3-source.tar.gz maia3-5m.pt MODEL.md Maia3-conversion-sources-v1.tar.gz
        Murphy-2-source.tar.gz murphy-fast.pt LICENSE AGPL-3.0.txt THIRD_PARTY_NOTICES.md)
(cd "$work/assets" && mv "${assets[@]}" "$output/")
(cd "$output" && shasum -a 256 "${assets[@]}" > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
echo "Verified $output/$download.dmg"
if [[ "$mode" = release ]]; then
    check_checkout
    check_remote
    cd "$output"
    gh release create "$tag" --repo "$repo" --target "$sha" --draft --title "$tag" --generate-notes "${assets[@]}" SHA256SUMS
fi
