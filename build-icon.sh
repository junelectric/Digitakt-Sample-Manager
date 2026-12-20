#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP=${1:?Pass the absolute app bundle path}
CATALOG="$PWD/Assets.xcassets"
RESOURCES="$APP/Contents/Resources"
mkdir -p "$RESOURCES"
XCODE_DEVELOPER=/Applications/Xcode.app/Contents/Developer
ACTOOL="$XCODE_DEVELOPER/usr/bin/actool"
if [ -x "$ACTOOL" ]; then
  PARTIAL="${APP%/*}/AppIcon-info.plist"
  DEVELOPER_DIR="$XCODE_DEVELOPER" "$ACTOOL" "$CATALOG" \
    --compile "$RESOURCES" --platform macosx --minimum-deployment-target 14.0 \
    --app-icon AppIcon --output-partial-info-plist "$PARTIAL" \
    --output-format human-readable-text
  /usr/libexec/PlistBuddy -c "Merge \"$PARTIAL\"" "$APP/Contents/Info.plist"
else
  # Command Line Tools-only builds use the identical asset PNGs as an icns.
  ICONSET="${APP%/*}/AppIcon.iconset"
  mkdir -p "$ICONSET"
  cp "$CATALOG/AppIcon.appiconset/"*.png "$ICONSET/"
  /usr/bin/iconutil -c icns "$ICONSET" -o "$RESOURCES/AppIcon.icns"
  /usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string AppIcon.icns' "$APP/Contents/Info.plist"
fi
