#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [ -d /Library/Developer/CommandLineTools ]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
mkdir -p "$CLANG_MODULE_CACHE_PATH" .build/cache
swift build --build-system native --disable-sandbox --cache-path "$PWD/.build/cache" -c release
BIN=$(swift build --build-system native --disable-sandbox --cache-path "$PWD/.build/cache" -c release --show-bin-path)
DESTINATION="$PWD/Digitakt Sample Manager.app"
# Stage a complete signed bundle without overwriting a running executable.
STAGING=$(mktemp -d "${TMPDIR:-/tmp}/dsm-app-bundle.XXXXXX")
APP="$STAGING/Digitakt Sample Manager.app"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/DT2SampleManager" "$APP/Contents/MacOS/DT2SampleManager"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>DT2SampleManager</string>
<key>CFBundleIdentifier</key><string>com.dt2samplemanager.app</string>
<key>CFBundleName</key><string>Digitakt Sample Manager</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>ja</string></array>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0.1</string>
<key>CFBundleVersion</key><string>18</string>
<key>LSApplicationCategoryType</key><string>public.app-category.music</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
bash "$PWD/build-icon.sh" "$APP"
xattr -cr "$APP"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
if [ -e "$DESTINATION" ]; then
  mv "$DESTINATION" "$STAGING/previous.app"
fi
if ! mv "$APP" "$DESTINATION"; then
  if [ -e "$STAGING/previous.app" ]; then mv "$STAGING/previous.app" "$DESTINATION"; fi
  exit 1
fi
xattr -cr "$DESTINATION"
codesign --verify --deep --strict "$DESTINATION"
printf 'Built: %s\n' "$DESTINATION"
