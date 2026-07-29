#!/bin/bash
# Builds Shaw Sound Blocker.app and packages it into a distributable .dmg
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="Shaw Sound Blocker"
BIN_NAME="ShawSoundBlocker"
BUILD_DIR="build"
APP="$BUILD_DIR/$APP_NAME.app"
DMG="$BUILD_DIR/$BIN_NAME.dmg"

echo "==> Building (release, universal)…"
swift build -c release --arch arm64 --arch x86_64

echo "==> Assembling $APP_NAME.app…"
rm -rf "$APP" "$DMG"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp ".build/apple/Products/Release/$BIN_NAME" "$APP/Contents/MacOS/$BIN_NAME"

echo "==> Signing (ad-hoc)…"
codesign --force --deep --sign - "$APP"

echo "==> Creating DMG…"
STAGE="$BUILD_DIR/dmg-stage"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

echo "==> Done: $DMG"
