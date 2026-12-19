#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Lyrift"
BUNDLE_DIR="$ROOT_DIR/dist/${APP_NAME}.app"
CONFIGURATION="${1:-release}"
VERSION_INPUT="${2:-}"
ARCH="${3:-arm64}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
ENTITLEMENTS="$ROOT_DIR/Resources/Lyrift.entitlements"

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

CLEAN_VERSION=""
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

RESOLVED_BUILD_NUMBER="${BUILD_NUMBER:-}"
if [[ -z "$RESOLVED_BUILD_NUMBER" && -n "$CLEAN_VERSION" ]]; then
    CORE_VERSION="${CLEAN_VERSION%%[-+]*}"
    if [[ "$CORE_VERSION" =~ ^([0-9]+)(\.([0-9]+))?(\.([0-9]+))?$ ]]; then
        MAJOR="${BASH_REMATCH[1]}"
        MINOR="${BASH_REMATCH[3]:-0}"
        PATCH="${BASH_REMATCH[5]:-0}"
        # Use base-10 arithmetic (10#...) so leading zeros never parse as octal.
        RESOLVED_BUILD_NUMBER="$(( 10#$MAJOR * 10000 + 10#$MINOR * 100 + 10#$PATCH ))"
    fi
fi
if [[ -n "$RESOLVED_BUILD_NUMBER" ]]; then
    if [[ ! "$RESOLVED_BUILD_NUMBER" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
        echo "Error: invalid BUILD_NUMBER '$RESOLVED_BUILD_NUMBER' (expected numeric CFBundleVersion such as 42 or 1.0.0)" >&2
        exit 1
    fi
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $RESOLVED_BUILD_NUMBER" "$BUNDLE_DIR/Contents/Info.plist"
    echo "Set CFBundleVersion to $RESOLVED_BUILD_NUMBER"
fi

# Embed the Ed25519 update-signing public key so this build verifies future updates (fail-closed).
# Taken from LYRIFT_ED25519_PUBLIC_KEY, or derived from the private key used to sign releases.
UPDATE_PUBLIC_KEY="${LYRIFT_ED25519_PUBLIC_KEY:-}"
if [[ -z "$UPDATE_PUBLIC_KEY" && ( -n "${LYRIFT_ED25519_PRIVATE_KEY:-}" || -n "${LYRIFT_ED25519_PRIVATE_KEY_FILE:-}" ) ]]; then
    UPDATE_PUBLIC_KEY="$(swift "$ROOT_DIR/scripts/ed25519-tool.swift" public-key)"
fi
if [[ -n "$UPDATE_PUBLIC_KEY" ]]; then
    # A raw 32-byte Ed25519 key is exactly 44 Base64 characters; anything else would make every update fail.
    if [[ ! "$UPDATE_PUBLIC_KEY" =~ ^[A-Za-z0-9+/]{43}=$ ]]; then
        echo "Error: Ed25519 update public key must be Base64 of 32 raw bytes" >&2
        exit 1
    fi
    if /usr/libexec/PlistBuddy -c "Print :LyriftUpdatePublicKey" "$BUNDLE_DIR/Contents/Info.plist" >/dev/null 2>&1; then
        /usr/libexec/PlistBuddy -c "Set :LyriftUpdatePublicKey $UPDATE_PUBLIC_KEY" "$BUNDLE_DIR/Contents/Info.plist"
    else
        /usr/libexec/PlistBuddy -c "Add :LyriftUpdatePublicKey string $UPDATE_PUBLIC_KEY" "$BUNDLE_DIR/Contents/Info.plist"
    fi
    echo "Embedded Ed25519 update public key"
else
    echo "Warning: no Ed25519 update public key; this build will not verify update signatures."
fi

if [[ "$CODESIGN_IDENTITY" == "-" ]]; then
    # NOTE: Ad-hoc signing (`-`) binds the designated requirement to this build's CDHash.
    # Because the CDHash changes on every rebuild, macOS TCC Automation permissions
    # (e.g., Spotify AppleEvents control) may need to be re-granted after updating.
    # Set CODESIGN_IDENTITY to a "Developer ID Application: ..." certificate for stable TCC identity.
    echo "Warning: Ad-hoc signing (-). Each build produces a new CDHash, so macOS TCC Automation permissions may require re-approval after updates."
    codesign --force --deep --sign - \
        --entitlements "$ENTITLEMENTS" \
        --identifier "com.lyrift.app" \
        "$BUNDLE_DIR"
else
    echo "Signing with identity '$CODESIGN_IDENTITY' (Hardened Runtime + timestamp)..."
    codesign --force --deep \
        --sign "$CODESIGN_IDENTITY" \
        --options runtime \
        --timestamp \
        --entitlements "$ENTITLEMENTS" \
        --identifier "com.lyrift.app" \
        "$BUNDLE_DIR"
    echo "Note: Signed with Hardened Runtime. scripts/build-release.sh notarizes when notary credentials are set."
fi

codesign --verify --deep --strict "$BUNDLE_DIR"

# Without this entitlement the Hardened Runtime silently blocks every Apple Event to Spotify.
SIGNED_ENTITLEMENTS="$(codesign -d --entitlements - --xml "$BUNDLE_DIR" 2>/dev/null || true)"
if [[ "$SIGNED_ENTITLEMENTS" != *"com.apple.security.automation.apple-events"* ]]; then
    echo "Error: signed bundle is missing the com.apple.security.automation.apple-events entitlement" >&2
    exit 1
fi

echo "Built app bundle: $BUNDLE_DIR"
