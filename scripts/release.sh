#!/usr/bin/env bash
# Builds a signed, notarized PawPause.dmg ready to attach to a GitHub release.
#
# One-time setup on your Mac:
#   1. A "Developer ID Application" certificate in your keychain (Xcode > Settings > Accounts).
#   2. Notary credentials saved in the keychain:
#        xcrun notarytool store-credentials pawpause-notary --apple-id YOUR_APPLE_ID --team-id B44E49U8CW
#      (use an app-specific password from appleid.apple.com when asked)
#
# Usage: scripts/release.sh            (or NOTARY_PROFILE=other-name scripts/release.sh)
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILE="${NOTARY_PROFILE:-pawpause-notary}"
OUT=build/release
rm -rf "$OUT"
mkdir -p "$OUT/dmg"

echo "==> Running detector tests"
swift test

echo "==> Archiving"
xcodebuild -project PawPause.xcodeproj -scheme PawPause -configuration Release \
  -archivePath "$OUT/PawPause.xcarchive" archive

echo "==> Exporting with Developer ID"
xcodebuild -exportArchive -archivePath "$OUT/PawPause.xcarchive" \
  -exportOptionsPlist scripts/ExportOptions.plist -exportPath "$OUT/export"

APP="$OUT/export/PawPause.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")

echo "==> Building DMG for v$VERSION"
cp -R "$APP" "$OUT/dmg/"
ln -s /Applications "$OUT/dmg/Applications"
hdiutil create -volname "Paw Pause" -srcfolder "$OUT/dmg" -ov -format UDZO "$OUT/PawPause.dmg"
codesign --sign "Developer ID Application" --timestamp "$OUT/PawPause.dmg"

echo "==> Notarizing (takes a few minutes)"
xcrun notarytool submit "$OUT/PawPause.dmg" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$OUT/PawPause.dmg"

echo "==> Done: $OUT/PawPause.dmg (v$VERSION)"
echo "    Upload it to a GitHub release tagged v$VERSION."
