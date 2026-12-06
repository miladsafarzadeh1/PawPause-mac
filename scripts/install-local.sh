#!/usr/bin/env bash
# Build Paw Pause, install it to /Applications and launch it, like a real install.
# Testing from /Applications avoids the permission confusion of running from Xcode's
# hidden build folder.
#
# Usage:
#   scripts/install-local.sh                      build, install, launch
#   scripts/install-local.sh --reset-permissions  same, but first clear old permission
#                                                 entries and settings (use this the
#                                                 first time, or if permissions act up)
set -euo pipefail
cd "$(dirname "$0")/.."

APP_ID=com.milad.PawPause
DERIVED=build/DerivedData
BUILT="$DERIVED/Build/Products/Release/PawPause.app"

echo "==> Building (Release)"
xcodebuild -project PawPause.xcodeproj -scheme PawPause -configuration Release \
  -derivedDataPath "$DERIVED" -allowProvisioningUpdates -quiet build

echo "==> Quitting any running Paw Pause"
osascript -e "tell application id \"$APP_ID\" to quit" >/dev/null 2>&1 || true
pkill -x PawPause >/dev/null 2>&1 || true

if [[ "${1:-}" == "--reset-permissions" ]]; then
  echo "==> Clearing old permission entries and settings"
  tccutil reset Accessibility "$APP_ID" >/dev/null 2>&1 || true
  tccutil reset ListenEvent "$APP_ID" >/dev/null 2>&1 || true
  defaults delete "$APP_ID" >/dev/null 2>&1 || true
fi

echo "==> Installing to /Applications/PawPause.app"
rm -rf /Applications/PawPause.app
ditto "$BUILT" /Applications/PawPause.app

echo "==> Launching"
open /Applications/PawPause.app
echo "Done. Look for the paw in the menu bar."
