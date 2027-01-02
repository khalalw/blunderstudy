#!/bin/bash
# Only public packages include the updater. Keep the tools and signing material outside the app.
set -euo pipefail
mode="$1"
sparkle="$2"
if [[ "$mode" = prepare ]]; then
    inputs="$3"
    read -r hash archive < <(awk '$2 ~ /^Sparkle-.*\.tar\.xz$/ {print $1, $2}' Scripts/release-inputs.txt)
    mkdir "$sparkle"
    cp "$inputs/$archive" "$sparkle/"
    (cd "$sparkle" && echo "$hash  $archive" | shasum -a 256 -c - && tar -xf "$archive")
    codesign --verify --strict --deep "$sparkle/Sparkle.framework"
    for tool in generate_keys generate_appcast sign_update; do
        codesign --verify --strict "$sparkle/bin/$tool"
    done
    exit 0
fi

work="$3"
identity="$4"
app="$work/Blunderstudy.app"
plist="$app/Contents/Info.plist"
account=io.github.khalalw.blunderstudy
if [[ "$identity" = - ]]; then
    key=(--ed-key-file "$work/test.key")
else
    key=(--account "$account")
fi

case "$mode" in
    embed)
        if [[ "$identity" = - ]]; then
            # A rehearsal must never request access to the real signing key.
            public="$(swift -e '
                import CryptoKit
                import Foundation
                let key = Curve25519.Signing.PrivateKey()
                try key.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
                print(key.publicKey.rawRepresentation.base64EncodedString())
            ' "$work/test.key")"
            timestamp=--timestamp=none
        else
            public="$("$sparkle/bin/generate_keys" "${key[@]}" -p)" ||
                { echo "Missing Sparkle signing key. See docs/release.md." >&2; exit 1; }
            timestamp=--timestamp
        fi
        [[ "$public" =~ ^[a-zA-Z0-9+/]{43}=$ ]] || { echo "Invalid Sparkle public key." >&2; exit 1; }
        plutil -insert SUPublicEDKey -string "$public" "$plist"
        plutil -insert SUFeedURL -string "https://github.com/khalalw/blunderstudy/releases/latest/download/appcast.xml" "$plist"
        for flag in SURequireSignedFeed SUVerifyUpdateBeforeExtraction SURequireFeedBundleIdentifier; do
            plutil -insert "$flag" -bool true "$plist"
        done
        plutil -insert SUSignedFeedFailureExpirationInterval -integer 0 "$plist"
        for flag in SUEnableAutomaticChecks SUAllowsAutomaticUpdates SUAllowsPackageUpdates SUSendProfileInfo; do
            plutil -insert "$flag" -bool false "$plist"
        done

        framework="$app/Contents/Frameworks/Sparkle.framework"
        version="$framework/Versions/B"
        ditto --noextattr --norsrc --noqtn "$sparkle/Sparkle.framework" "$framework"
        install -m 644 "$sparkle/LICENSE" "$app/Contents/Resources/Licenses/Sparkle.txt"
        # This app isn't sandboxed. Sparkle's optional XPC services aren't used.
        rm -rf "$framework/XPCServices" "$version/XPCServices"
        for target in "$version/Autoupdate" "$version/Updater.app" "$framework"; do
            codesign --force --sign "$identity" --options runtime "$timestamp" "$target"
            codesign --verify --strict --deep "$target"
        done
        otool -L "$app/Contents/MacOS/Blunderstudy" | grep -F '@rpath/Sparkle.framework/Versions/B/Sparkle' >/dev/null
        ;;
    feed)
        zip="$5"
        tag="v$(plutil -extract CFBundleShortVersionString raw "$plist")"
        prefix="https://github.com/khalalw/blunderstudy/releases/download/$tag/"
        # Give generate_appcast exactly one archive, the verified ZIP of the stapled app.
        mkdir "$work/feed"
        ln "$work/$zip" "$work/feed/$zip"
        "$sparkle/bin/generate_appcast" "${key[@]}" --maximum-deltas 0 --download-url-prefix "$prefix" "$work/feed"
        feed="$work/feed/appcast.xml"
        "$sparkle/bin/sign_update" "${key[@]}" --verify "$feed"
        [[ "$(xmllint --xpath 'string(/rss/channel/item/enclosure/@url)' "$feed")" = "$prefix$zip" ]] ||
            { echo "Unexpected appcast download URL." >&2; exit 1; }
        signature="$(xmllint --xpath 'string(/rss/channel/item/enclosure/@*[local-name()="edSignature"])' "$feed")"
        "$sparkle/bin/sign_update" "${key[@]}" --verify "$work/$zip" "$signature"
        ;;
    *) exit 64 ;;
esac
