#!/bin/sh
# Builds MacServ for release and packages it as a disk image to drag to Applications.
#
#   scripts/make-release.sh
#
# Signing (all optional; nothing secret lives in this repository):
#   DEVELOPER_ID_TEAM   Team ID of a "Developer ID Application" certificate in your keychain.
#                       Without it the app is signed with your local settings (or ad-hoc): fine for
#                       your own Macs, but other people's Macs won't open it without a right-click › Open.
#   NOTARY_PROFILE      A notarytool keychain profile (xcrun notarytool store-credentials …).
#                       With it, the disk image is notarised and stapled, so Gatekeeper opens it.
set -eu
cd "$(dirname "$0")/.."

VERSION=$(sed -n 's/^ *MARKETING_VERSION: *//p' project.yml | head -n 1)
BUILD_DIR=build/release
DMG="build/MacServ-${VERSION}.dmg"

command -v xcodegen >/dev/null || { echo "Install XcodeGen first: brew install xcodegen"; exit 1; }
xcodegen generate --quiet

set -- -project MacServ.xcodeproj -scheme MacServ -configuration Release -derivedDataPath "$BUILD_DIR"
if [ -n "${DEVELOPER_ID_TEAM:-}" ]; then
    set -- "$@" DEVELOPMENT_TEAM="$DEVELOPER_ID_TEAM" CODE_SIGN_STYLE=Manual \
        CODE_SIGN_IDENTITY="Developer ID Application" OTHER_CODE_SIGN_FLAGS=--timestamp \
        CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO   # else Xcode adds get-task-allow, which notarisation rejects
else
    echo "No DEVELOPER_ID_TEAM: signing with your local settings (Config/Signing.local.xcconfig) or ad-hoc."
    echo "That's fine for your own Macs; other people's Macs need a Developer ID build."
fi
xcodebuild "$@" clean build | grep -E '^(\*\*|error:)' || true

APP="$BUILD_DIR/Build/Products/Release/MacServ.app"
[ -d "$APP" ] || { echo "The build failed; run xcodebuild without the filter to see why."; exit 1; }
codesign --verify --deep --strict "$APP"

# Disk image: the app, and a shortcut to Applications to drag it onto.
STAGING=$(mktemp -d)
trap 'rm -rf "$STAGING"' EXIT
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
rm -f "$DMG"
hdiutil create -volname "MacServ $VERSION" -srcfolder "$STAGING" -fs HFS+ -format UDZO -quiet "$DMG"

if [ -n "${DEVELOPER_ID_TEAM:-}" ]; then
    codesign --sign "Developer ID Application" --timestamp "$DMG"
fi
if [ -n "${NOTARY_PROFILE:-}" ]; then
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
fi
echo "Made $DMG. Publish it on GitHub as the release v${VERSION} (a pre-release if it's a beta): MacServ checks that tag to find new versions."
