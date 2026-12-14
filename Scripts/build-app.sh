#!/bin/bash
# Builds WinDiskImager.app (universal arm64 + x86_64) into ./dist.
#
#   ./Scripts/build-app.sh                       # ad-hoc signed, for this Mac only
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" ./Scripts/build-app.sh
#                                                # Developer ID signed
#   MAKE_DMG=1 ./Scripts/build-app.sh            # + .dmg (not notarized)
#   SIGN_IDENTITY="..." NOTARY_PROFILE=windiskimager ./Scripts/build-app.sh
#                                                # + notarized, stapled .dmg for distribution
#
# The .dmg needs create-dmg (brew install create-dmg), which lays out the window
# through Finder, so macOS may ask to let your terminal control Finder.
#
# One-time notary setup (stores credentials in the keychain):
#   xcrun notarytool store-credentials windiskimager \
#       --apple-id you@example.com --team-id TEAMID --password <app-specific-password>
#
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
IDENTITY="${SIGN_IDENTITY:--}"
ARCHS=(--arch arm64 --arch x86_64)
[[ "${UNIVERSAL:-1}" == "0" ]] && ARCHS=()

swift build -c "$CONFIG" "${ARCHS[@]}" --product WinDiskImager
swift build -c "$CONFIG" "${ARCHS[@]}" --product windiskimager-cli
BIN="$(swift build -c "$CONFIG" "${ARCHS[@]}" --show-bin-path)"

APP="dist/WinDiskImager.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$BIN/WinDiskImager" "$APP/Contents/MacOS/WinDiskImager"
cp "$BIN/windiskimager-cli" "$APP/Contents/MacOS/windiskimager-cli"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
mkdir -p "$APP/Contents/Resources/ThirdParty/wimlib"
cp ThirdParty/wimlib/COPYING* "$APP/Contents/Resources/ThirdParty/wimlib/"

# Sign inside-out: helper first, then the bundle. Notarization requires the
# hardened runtime and a secure timestamp (not available for ad-hoc signing).
SIGN_ARGS=(--force --sign "$IDENTITY" --options runtime)
[[ "$IDENTITY" != "-" ]] && SIGN_ARGS+=(--timestamp)
codesign "${SIGN_ARGS[@]}" --identifier org.windiskimager.cli "$APP/Contents/MacOS/windiskimager-cli"
codesign "${SIGN_ARGS[@]}" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
echo "Built $APP (signed with: $IDENTITY)"

if [[ -n "${NOTARY_PROFILE:-}" && "$IDENTITY" == "-" ]]; then
    echo "Notarization needs SIGN_IDENTITY (Developer ID Application)." >&2
    exit 1
fi

if [[ "${MAKE_DMG:-0}" == "1" || -n "${NOTARY_PROFILE:-}" ]]; then
    command -v create-dmg >/dev/null || { echo "The .dmg needs create-dmg: brew install create-dmg" >&2; exit 1; }
    VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
    DMG="dist/WinDiskImager-$VERSION.dmg"
    STAGE="dist/dmg-stage"
    rm -rf "$STAGE" "$DMG"
    mkdir -p "$STAGE"
    cp -R "$APP" "$STAGE/"
    # Icon positions match the arrow drawn in dmg-background.tiff (660x400 pt).
    create-dmg \
        --volname "WinDiskImager" \
        --volicon Resources/AppIcon.icns \
        --background Resources/dmg-background.tiff \
        --window-size 660 400 \
        --icon-size 128 \
        --icon "WinDiskImager.app" 165 185 \
        --app-drop-link 495 185 \
        --hide-extension "WinDiskImager.app" \
        "$DMG" "$STAGE"
    rm -rf "$STAGE"
    [[ "$IDENTITY" != "-" ]] && codesign --force --sign "$IDENTITY" --timestamp "$DMG"
    echo "Built $DMG"
fi

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    echo "Submitting $DMG for notarization (usually a few minutes)..."
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
    xcrun stapler staple "$APP"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
    spctl --assess --type execute --verbose=2 "$APP"
    echo "Notarized: $DMG"
fi
