#!/bin/bash
# Build from this checkout. SwiftPM fetches the pinned FSRS package on first build.
set -euo pipefail
cd "$(dirname "$0")"

configuration=debug
build_only=0
for arg in "$@"; do
    case "$arg" in
        --release) configuration=release ;;
        --build-only) build_only=1 ;;
        *) echo "Usage: bash run-mac.sh [--release] [--build-only]" >&2; exit 2 ;;
    esac
done
public="${BLUNDERSTUDY_PUBLIC_BUILD:-0}"
if [[ "$public" = 1 ]]; then
    if [[ "$build_only" != 1 ]]; then
        echo "Public builds require --build-only." >&2
        exit 1
    fi
    configuration=release
fi

if [[ "$(uname -s)" != Darwin ]]; then
    echo "Blunderstudy requires macOS 15 or later. On Linux, run bash Scripts/build-core.sh before swift test." >&2
    exit 1
fi
if ! xcrun --find swift >/dev/null 2>&1; then
    echo "Install Xcode with Swift 6 and open it once to finish setup." >&2
    exit 1
fi
name="$(plutil -extract CFBundleName raw Packaging/Info.plist)"
executable="$(plutil -extract CFBundleExecutable raw Packaging/Info.plist)"
echo "Building $name ($configuration) for $(sw_vers -productVersion) on $(uname -m)"
xcrun swift --version
build=(xcrun swift build -c "$configuration")
output="$PWD/.build"
identity="${BLUNDERSTUDY_SIGNING_IDENTITY:--}"
if [[ "$public" = 1 ]]; then
    # SwiftPM writes its scratch path into resource accessors, and Rust
    # includes crate paths in panic messages. Keep home directories out.
    scratch="$(mktemp -d /private/tmp/blunderstudy.XXXXXXXX)"
    trap 'rm -rf "$scratch"' EXIT
    build+=(--scratch-path "$scratch" --disable-automatic-resolution -debug-info-format none)
    export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/cargo"$'\x1f'"--remap-path-prefix=$PWD=/src"
    mkdir -p "$output"
    output="$(mktemp -d "$output/public.XXXXXXXX")"
    sparkle="$output/sparkle"
    bash Scripts/package-sparkle.sh prepare "$sparkle" "${BLUNDERSTUDY_RELEASE_INPUTS:-$HOME/Library/Caches/Blunderstudy-release}"
    build+=(-Xswiftc "-F$sparkle" -Xlinker "-F$sparkle" -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
    identity=-
fi
bash Scripts/build-core.sh
"${build[@]}" --product "$executable"
bin="$("${build[@]}" --show-bin-path)"
if [[ "$public" = 1 ]]; then
    # Reuse the release build of TrainerCore. The verifier stays outside the app.
    "${build[@]}" --product PackageSmoke
    install -m 755 "$bin/PackageSmoke" "$output/PackageSmoke"
fi
app="$output/$name.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources/Pieces"
# Replace the executable by rename so a running preview keeps its own copy.
cp "$bin/$executable" "$contents/MacOS/$executable.next"
mv -f "$contents/MacOS/$executable.next" "$contents/MacOS/$executable"
# Remove retired artwork and sounds from incremental builds as well as clean ones.
/usr/bin/rsync -a --delete App/Pieces/ "$contents/Resources/Pieces/"
rm -rf "$contents/Resources/MoveSounds"
# Ship the same legal notices in clean and incremental builds, independent
# of which SwiftPM scratch directory holds the dependency checkout.
install -m 644 Sources/TrainerCore/{OpeningNames,StarterPuzzles}.txt "$contents/Resources/"
rm -f "$contents/Resources/murphy-1.json"
install -m 644 Sources/TrainerCore/murphy-{2,fast}.json "$contents/Resources/"
# Public packaging requires the compiled network. Local builds use it when prepared.
if [[ "$public" != 1 ]]; then
    cache="$HOME/Library/Caches/Blunderstudy-release"
    fast=MurphyFast.mlmodelc
    rm -rf "$contents/Resources/$fast"
    if [[ "$(uname -m)" == arm64 && ( -e "$cache/$fast" || -L "$cache/$fast" ) ]]; then
        bash Scripts/package-maia.sh --murphy-fast "$cache" "$contents/Resources/$fast"
    fi
fi
install -m 644 LICENSE THIRD_PARTY_NOTICES.md "$contents/Resources/"
mkdir -p "$contents/Resources/Licenses"
/usr/bin/rsync -a --delete Licenses/ "$contents/Resources/Licenses/"
install -m 644 Licenses/swift-fsrs.txt "$contents/Resources/FSRS-LICENSE.txt"
# Build both scales from the transparent master without changing the source.
iconfile="$(plutil -extract CFBundleIconFile raw Packaging/Info.plist)"
master="App/AppIcon.png"
iconset="$output/${iconfile%.icns}.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$master" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$master" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$contents/Resources/$iconfile"
cp Packaging/Info.plist "$contents/Info.plist"
# Existing installs keep their preferences, including the pending Lichess game.
if [[ "$public" != 1 && -f .local-bundle-id ]]; then
    identifier="$(cat .local-bundle-id)"
    if [[ ! "$identifier" =~ ^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$ ]]; then
        echo "Invalid bundle identifier in .local-bundle-id" >&2
        exit 1
    fi
    plutil -replace CFBundleIdentifier -string "$identifier" "$contents/Info.plist"
    # Only private builds can carry existing service names. Never bundle the
    # source plist, a login grant or a worker profile.
    aliases="$(bash Scripts/support-path.sh library)/BuildAliases.plist"
    if [[ -f "$aliases" ]]; then
        worker="$(plutil -extract PreviousWorker raw "$aliases")"
        service="$(plutil -extract PreviousLoginService raw "$aliases")"
        if [[ ! "$worker" =~ ^[a-z][a-z0-9-]{0,30}$ || "$service" != "local.${worker//-/}.board.lichess" ]]; then
            echo "Invalid service name in BuildAliases.plist" >&2
            exit 1
        fi
        plutil -insert PreviousWorker -string "$worker" "$contents/Info.plist"
        plutil -insert PreviousLoginService -string "$service" "$contents/Info.plist"
    fi
fi
plutil -lint "$contents/Info.plist"
# Keep the local helper between builds only while its bytes, recipe, toolchain
# and signing identity match. Public distribution always builds it separately.
if [[ "$public" != 1 ]]; then
    smallnet="$contents/Helpers/stockfish-19-smallnet"
    stamp="$output/SmallNet.sha256"
    smallnet_stamp() {
        { shasum -a 256 Scripts/build-smallnet.sh Scripts/release-inputs.txt "$smallnet"
          xcrun clang --version
          echo "$identity"
        } | shasum -a 256
    }
    if [[ "$(uname -m)" != arm64 ]]; then
        if [[ -f "$smallnet" ]]; then unlink "$smallnet"; fi
    elif [[ ! -x "$smallnet" || -L "$smallnet" || ! -f "$stamp" ]] ||
        ! smallnet_stamp | cmp -s "$stamp" - || ! codesign --verify --strict "$smallnet"; then
        if [[ -f "$smallnet" || -L "$smallnet" ]]; then unlink "$smallnet"; fi
        bash Scripts/build-smallnet.sh --local "$contents"
        if [[ -x "$smallnet" ]]; then
            codesign --force --sign "$identity" "$smallnet"
            codesign --verify --strict "$smallnet"
            smallnet_stamp > "$stamp"
        fi
    fi
fi
# The linker can leave absolute archive names in Rust debug symbols even
# when Swift debug information is off. Strip them before signing the app.
if [[ "$public" = 1 ]]; then
    xcrun strip -S "$contents/MacOS/$executable"
fi
# Prefer a consistent identity for Keychain access when one is configured.
codesign --force --sign "$identity" "$app"
codesign --verify --strict --deep "$app"
# An incremental rebuild otherwise leaves the outer bundle's modification date unchanged.
touch "$app"
if [[ "$build_only" = 1 ]]; then
    echo "Built $app"
    exit 0
fi
echo "Opening $app"
open "$app"
