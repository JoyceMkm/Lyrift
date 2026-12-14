#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Lyrift"
BUNDLE_DIR="$ROOT_DIR/dist/${APP_NAME}.app"
CONFIGURATION="${1:-release}"
VERSION_INPUT="${2:-}"
ARCH="${3:-arm64}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"

case "$CONFIGURATION" in
    debug|release) ;;
    *)
        echo "Error: unsupported configuration '$CONFIGURATION' (expected debug or release)" >&2
        exit 1
        ;;
esac

echo "Building ${APP_NAME} (${CONFIGURATION}, ${ARCH})..."
cd "$ROOT_DIR"

case "$ARCH" in
    arm64|x86_64)
        swift build -c "$CONFIGURATION" --arch "$ARCH"
        BIN_DIR="$(swift build -c "$CONFIGURATION" --arch "$ARCH" --show-bin-path)"
        ;;
    universal)
        swift build -c "$CONFIGURATION" --arch arm64 --arch x86_64
        BIN_DIR="$(swift build -c "$CONFIGURATION" --arch arm64 --arch x86_64 --show-bin-path)"
        ;;
    *)
        echo "Error: unsupported architecture '$ARCH' (expected arm64, x86_64, or universal)" >&2
        exit 1
        ;;
esac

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
for lproj in "$ROOT_DIR"/Resources/*.lproj; do
    if [[ -d "$lproj" ]]; then
        cp -R "$lproj" "$BUNDLE_DIR/Contents/Resources/"
    fi
done
chmod +x "$BUNDLE_DIR/Contents/MacOS/$APP_NAME"

if [[ -n "$VERSION_INPUT" ]]; then
    CLEAN_VERSION="${VERSION_INPUT#v}"
    CLEAN_VERSION="${CLEAN_VERSION#V}"
    if [[ -z "$CLEAN_VERSION" ]]; then
        echo "Error: invalid empty version '$VERSION_INPUT'" >&2
        exit 1
    fi
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $CLEAN_VERSION" "$BUNDLE_DIR/Contents/Info.plist"
    echo "Set CFBundleShortVersionString to $CLEAN_VERSION"
fi

if [[ "$CODESIGN_IDENTITY" == "-" ]]; then
    # NOTE: Ad-hoc signing (`-`) binds the designated requirement to this build's CDHash.
    # Because the CDHash changes on every rebuild, macOS TCC Automation permissions
    # (e.g., Spotify AppleEvents control) may need to be re-granted after updating.
    # Set CODESIGN_IDENTITY to a "Developer ID Application: ..." certificate for stable TCC identity.
    echo "Warning: Ad-hoc signing (-). Each build produces a new CDHash, so macOS TCC Automation permissions may require re-approval after updates."
    codesign --force --deep --sign - --identifier "com.lyrift.app" "$BUNDLE_DIR"
else
    echo "Signing with identity '$CODESIGN_IDENTITY' (Hardened Runtime + timestamp)..."
    codesign --force --deep \
        --sign "$CODESIGN_IDENTITY" \
        --options runtime \
        --timestamp \
        --identifier "com.lyrift.app" \
        "$BUNDLE_DIR"
    echo "Note: Signed with Hardened Runtime (--options runtime --timestamp). For public distribution, submit the DMG/app for Apple notarization via notarytool."
fi

codesign --verify --deep --strict "$BUNDLE_DIR"

echo "Built app bundle: $BUNDLE_DIR"
