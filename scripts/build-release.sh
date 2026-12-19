#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Lyrift"
VERSION_RAW="${1:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/Resources/Info.plist")}"
VERSION="${VERSION_RAW#v}"
VERSION="${VERSION#V}"
ARCH="${2:-arm64}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"

if [[ -z "$VERSION" ]]; then
    echo "Error: release version cannot be empty" >&2
    exit 1
fi

case "$ARCH" in
    arm64|x86_64|universal) ;;
    *)
        echo "Error: unsupported architecture '$ARCH' (expected arm64, x86_64, or universal)" >&2
        exit 1
        ;;
esac

DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"
DMG_NAME="${APP_NAME}-${VERSION}-${ARCH}.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"
SHA_PATH="${DMG_PATH}.sha256"
SIG_PATH="${DMG_PATH}.sig"
STAGING_DIR="$(mktemp -d)"

cleanup() {
    rm -rf "$STAGING_DIR"
}
trap cleanup EXIT

# Notarization credentials (optional; requires a Developer ID CODESIGN_IDENTITY):
#   NOTARYTOOL_KEYCHAIN_PROFILE                          profile saved with `xcrun notarytool store-credentials`, or
#   APPLE_ID + APPLE_TEAM_ID + APPLE_APP_SPECIFIC_PASSWORD
NOTARY_ARGS=()
if [[ -n "${NOTARYTOOL_KEYCHAIN_PROFILE:-}" ]]; then
    NOTARY_ARGS=(--keychain-profile "$NOTARYTOOL_KEYCHAIN_PROFILE")
elif [[ -n "${APPLE_ID:-}" || -n "${APPLE_TEAM_ID:-}" || -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" ]]; then
    if [[ -z "${APPLE_ID:-}" || -z "${APPLE_TEAM_ID:-}" || -z "${APPLE_APP_SPECIFIC_PASSWORD:-}" ]]; then
        echo "Error: notarization needs all of APPLE_ID, APPLE_TEAM_ID and APPLE_APP_SPECIFIC_PASSWORD" >&2
        exit 1
    fi
    NOTARY_ARGS=(--apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_SPECIFIC_PASSWORD")
fi
if [[ ${#NOTARY_ARGS[@]} -gt 0 && "$CODESIGN_IDENTITY" == "-" ]]; then
    echo "Error: notarization requires a Developer ID CODESIGN_IDENTITY, not ad-hoc signing" >&2
    exit 1
fi

# Submits $1 for notarization, waits for the verdict, then staples the ticket to $2 (defaults to $1).
notarize_and_staple() {
    local submission="$1"
    local staple_target="${2:-$1}"
    echo "Notarizing $(basename "$submission")..."
    xcrun notarytool submit "$submission" "${NOTARY_ARGS[@]}" --wait --timeout 30m
    xcrun stapler staple "$staple_target"
    xcrun stapler validate "$staple_target"
}

# Pass VERSION and ARCH into build-app.sh so DMG filename version and Info.plist
# CFBundleShortVersionString never diverge (preventing infinite auto-update loops).
"$ROOT_DIR/scripts/build-app.sh" release "$VERSION" "$ARCH"

BUNDLE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_BUNDLE/Contents/Info.plist")"
if [[ "$BUNDLE_VERSION" != "$VERSION" ]]; then
    echo "Error: bundle CFBundleShortVersionString ($BUNDLE_VERSION) does not match release version ($VERSION)" >&2
    exit 1
fi

if [[ ${#NOTARY_ARGS[@]} -gt 0 ]]; then
    APP_ZIP="$STAGING_DIR/${APP_NAME}-notarize.zip"
    ditto -c -k --keepParent "$APP_BUNDLE" "$APP_ZIP"
    notarize_and_staple "$APP_ZIP" "$APP_BUNDLE"
    rm -f "$APP_ZIP"
fi

/usr/bin/ditto "$APP_BUNDLE" "$STAGING_DIR/${APP_NAME}.app"
ln -s /Applications "$STAGING_DIR/Applications"

rm -f "$DMG_PATH" "$SHA_PATH" "$SIG_PATH"
echo "Creating DMG: $DMG_PATH..."
hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH"

if [[ "$CODESIGN_IDENTITY" != "-" ]]; then
    echo "Signing DMG with identity '$CODESIGN_IDENTITY'..."
    codesign --force --sign "$CODESIGN_IDENTITY" --timestamp "$DMG_PATH"
fi

# Stapling rewrites the DMG, so it must happen before the checksum and signature below.
if [[ ${#NOTARY_ARGS[@]} -gt 0 ]]; then
    notarize_and_staple "$DMG_PATH"
fi

(cd "$DIST_DIR" && shasum -a 256 "$DMG_NAME" > "$(basename "$SHA_PATH")")

# Optional Ed25519 signature over the raw 32-byte SHA-256 digest of the (stapled) DMG,
# matching UpdateInstaller.verifyEd25519Signature(_:forSHA256Digest:publicKeyBase64:).
# Key input: LYRIFT_ED25519_PRIVATE_KEY or LYRIFT_ED25519_PRIVATE_KEY_FILE (see scripts/ed25519-tool.swift).
if [[ -n "${LYRIFT_ED25519_PRIVATE_KEY:-}" || -n "${LYRIFT_ED25519_PRIVATE_KEY_FILE:-}" ]]; then
    echo "Signing DMG SHA-256 digest with Ed25519..."
    swift "$ROOT_DIR/scripts/ed25519-tool.swift" sign "$DMG_PATH" "$SIG_PATH"
fi

echo "Release artifacts ready:"
echo "  App: $APP_BUNDLE"
echo "  DMG: $DMG_PATH"
echo "  SHA: $SHA_PATH"
if [[ -f "$SIG_PATH" ]]; then
    echo "  SIG: $SIG_PATH"
fi
cat "$SHA_PATH"
