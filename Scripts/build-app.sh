#!/bin/bash
# Builds WinDiskImager.app (universal arm64 + x86_64) into ./dist.
#
#   ./Scripts/build-app.sh                       # ad-hoc signed, for this Mac only
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" ./Scripts/build-app.sh
#                                                # Developer ID signed
#   SIGN_IDENTITY="..." NOTARY_PROFILE=windiskimager ./Scripts/build-app.sh
#                                                # + notarized, stapled .dmg for distribution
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

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    [[ "$IDENTITY" == "-" ]] && { echo "Notarization needs SIGN_IDENTITY (Developer ID Application)." >&2; exit 1; }
    VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
    DMG="dist/WinDiskImager-$VERSION.dmg"
    STAGE="dist/dmg-stage"
    rm -rf "$STAGE" "$DMG"
    mkdir -p "$STAGE"
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    hdiutil create -volname "WinDiskImager" -srcfolder "$STAGE" -format UDZO -ov "$DMG" >/dev/null
    rm -rf "$STAGE"
    codesign --force --sign "$IDENTITY" --timestamp "$DMG"

    echo "Submitting $DMG for notarization (usually a few minutes)..."
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
    xcrun stapler staple "$APP"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
    spctl --assess --type execute --verbose=2 "$APP"
    echo "Notarized: $DMG"
fi
