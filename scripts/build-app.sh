#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Lyrift"
BUNDLE_DIR="$ROOT_DIR/dist/${APP_NAME}.app"
CONFIGURATION="${1:-release}"

echo "Building ${APP_NAME} (${CONFIGURATION}, arm64)..."
cd "$ROOT_DIR"
swift build -c "$CONFIGURATION" --arch arm64

BIN_DIR="$(swift build -c "$CONFIGURATION" --arch arm64 --show-bin-path)"
EXECUTABLE="$BIN_DIR/$APP_NAME"

if [[ ! -f "$EXECUTABLE" ]]; then
    echo "Error: executable not found at $EXECUTABLE" >&2
    exit 1
fi

rm -rf "$BUNDLE_DIR"
mkdir -p "$BUNDLE_DIR/Contents/MacOS"
mkdir -p "$BUNDLE_DIR/Contents/Resources"

cp "$EXECUTABLE" "$BUNDLE_DIR/Contents/MacOS/$APP_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$BUNDLE_DIR/Contents/Info.plist"
if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
    cp "$ROOT_DIR/Resources/AppIcon.icns" "$BUNDLE_DIR/Contents/Resources/AppIcon.icns"
fi
chmod +x "$BUNDLE_DIR/Contents/MacOS/$APP_NAME"

# Ad-hoc sign with a stable bundle identifier so macOS Automation permissions persist
codesign --force --deep --sign - --identifier "com.lyrift.app" "$BUNDLE_DIR"

echo "Built app bundle: $BUNDLE_DIR"
