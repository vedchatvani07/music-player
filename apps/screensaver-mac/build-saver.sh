#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIST_DIR="$SCRIPT_DIR/dist"
SAVER_DIR="$DIST_DIR/MELO.saver"
CONTENTS_DIR="$SAVER_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
BUILD_TMP="$SCRIPT_DIR/.build"

rm -rf "$SAVER_DIR" "$BUILD_TMP"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$BUILD_TMP"

echo "[MELO.saver] Compiling arm64 slice..."
xcrun swiftc \
  -parse-as-library \
  -emit-library \
  -module-name MELO \
  -target arm64-apple-macosx12.0 \
  -framework Cocoa \
  -framework ScreenSaver \
  -framework WebKit \
  "$SCRIPT_DIR/MeloScreenSaverView.swift" \
  -o "$BUILD_TMP/MELO-arm64"

echo "[MELO.saver] Compiling x86_64 slice..."
xcrun swiftc \
  -parse-as-library \
  -emit-library \
  -module-name MELO \
  -target x86_64-apple-macosx12.0 \
  -framework Cocoa \
  -framework ScreenSaver \
  -framework WebKit \
  "$SCRIPT_DIR/MeloScreenSaverView.swift" \
  -o "$BUILD_TMP/MELO-x86_64"

echo "[MELO.saver] Linking universal Mach-O bundle binary..."
lipo -create "$BUILD_TMP/MELO-arm64" "$BUILD_TMP/MELO-x86_64" -output "$MACOS_DIR/MELO"
chmod +x "$MACOS_DIR/MELO"

cp "$SCRIPT_DIR/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$SCRIPT_DIR/Resources/index.html" "$RESOURCES_DIR/index.html"

echo "[MELO.saver] Ad-hoc signing bundle..."
codesign --force --deep --sign - "$SAVER_DIR"

rm -rf "$BUILD_TMP"
echo "[MELO.saver] Built universal bundle at: $SAVER_DIR"
