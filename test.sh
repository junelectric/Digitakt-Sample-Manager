#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [ -d /Library/Developer/CommandLineTools ]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
mkdir -p "$CLANG_MODULE_CACHE_PATH" .build/cache
TEST_FRAMEWORKS=/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/Library/Frameworks
EXTRA=()
if [ -d "$TEST_FRAMEWORKS" ]; then
  TEST_LIBS="$(dirname "$(dirname "$TEST_FRAMEWORKS")")/usr/lib"
  EXTRA=(-Xswiftc -I -Xswiftc "$TEST_LIBS" -Xlinker -L -Xlinker "$TEST_LIBS" -Xlinker -rpath -Xlinker "$TEST_LIBS" -Xswiftc -F -Xswiftc "$TEST_FRAMEWORKS" -Xlinker -rpath -Xlinker "$TEST_FRAMEWORKS")
fi
if [ -d "$TEST_FRAMEWORKS" ]; then
  swift build --build-tests --build-system native --disable-sandbox --cache-path "$PWD/.build/cache" "${EXTRA[@]}"
  BIN=$(swift build --build-system native --disable-sandbox --show-bin-path)
  "$(dirname "$TEST_FRAMEWORKS")/Xcode/Agents/xctest" "$BIN/DT2SampleManagerPackageTests.xctest"
else
  swift test --enable-xctest --build-system native --disable-sandbox --cache-path "$PWD/.build/cache"
fi
