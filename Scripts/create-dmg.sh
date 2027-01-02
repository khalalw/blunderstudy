#!/bin/bash
# Build and verify the drag-to-Applications image without a Finder session.
set -euo pipefail
if [[ $# != 2 || "$1" != /*/Blunderstudy.app || "$2" != /*.dmg || -e "$2" || -L "$2" ]]; then
    echo "Usage: bash Scripts/create-dmg.sh /path/to/Blunderstudy.app /path/to/new.dmg" >&2
    exit 1
fi
app="$1"
output="$2"
scripts="$(cd "$(dirname "$0")" && pwd -P)"
codesign --verify --strict --deep "$app"
work="$(mktemp -d /private/tmp/blunderstudy-image.XXXXXXXX)"
volume="$work/mount"
cleanup() {
    if [[ -d "$volume" ]]; then
        hdiutil detach -quiet "$volume" || return 1
    fi
    rm -rf "$work"
}
trap cleanup EXIT

# HFS+ preserves bundle contents and gives Finder stable file IDs for the background.
size="$(du -Ask "$app" | cut -f 1)"
hdiutil create -quiet -size "$((size + 32768))k" -fs HFS+ -nospotlight -volname Blunderstudy "$work/writable.dmg"
hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$volume" "$work/writable.dmg"
ditto "$app" "$volume/Blunderstudy.app"
ln -s /Applications "$volume/Applications"
icon="$(plutil -extract CFBundleIconFile raw "$app/Contents/Info.plist")"
cp "$app/Contents/Resources/$icon" "$volume/.VolumeIcon.icns"
xcrun SetFile -a C "$volume"
xcrun swift "$scripts/dmg-background.swift" "$volume/.background.tiff"
python3 "$scripts/dmg-layout.py" "$volume"
hdiutil detach -quiet "$volume"

hdiutil convert -quiet -format UDZO -o "$work/installer.dmg" "$work/writable.dmg"
hdiutil attach -quiet -readonly -verify -nobrowse -noautoopen -mountpoint "$volume" "$work/installer.dmg"
codesign --verify --strict --deep "$volume/Blunderstudy.app"
[[ -s "$volume/.DS_Store" && -s "$volume/.background.tiff" && "$(readlink "$volume/Applications")" = /Applications ]] ||
    { echo "Invalid installer layout or Applications link." >&2; exit 1; }
hdiutil detach -quiet "$volume"
mv "$work/installer.dmg" "$output"
