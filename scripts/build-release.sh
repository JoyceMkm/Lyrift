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

# Pass VERSION and ARCH into build-app.sh so DMG filename version and Info.plist
# CFBundleShortVersionString never diverge (preventing infinite auto-update loops).
"$ROOT_DIR/scripts/build-app.sh" release "$VERSION" "$ARCH"

BUNDLE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_BUNDLE/Contents/Info.plist")"
if [[ "$BUNDLE_VERSION" != "$VERSION" ]]; then
    echo "Error: bundle CFBundleShortVersionString ($BUNDLE_VERSION) does not match release version ($VERSION)" >&2
    exit 1
fi

cp -R "$APP_BUNDLE" "$STAGING_DIR/"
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

(cd "$DIST_DIR" && shasum -a 256 "$DMG_NAME" > "$(basename "$SHA_PATH")")

# Optional Ed25519 signature over the raw 32-byte SHA-256 digest of the DMG,
# matching UpdateInstaller.verifyEd25519Signature(_:forSHA256Digest:publicKeyBase64:).
# Accepts:
#   - LYRIFT_ED25519_PRIVATE_KEY: Base64-encoded 32-byte raw seed, PKCS#8 PEM text, or path to a key file
#   - LYRIFT_ED25519_PRIVATE_KEY_FILE: path to a key file (raw 32 bytes, Base64 text, or PKCS#8 PEM)
if [[ -n "${LYRIFT_ED25519_PRIVATE_KEY:-}" || -n "${LYRIFT_ED25519_PRIVATE_KEY_FILE:-}" ]]; then
    echo "Signing DMG SHA-256 digest with Ed25519..."
    swift - "$DMG_PATH" "$SIG_PATH" <<'SWIFT'
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("Error: \(message)\n".utf8))
    exit(1)
}

guard CommandLine.arguments.count == 3 else {
    fail("Usage: swift - <dmg-path> <sig-path>")
}
let dmgURL = URL(fileURLWithPath: CommandLine.arguments[1])
let sigURL = URL(fileURLWithPath: CommandLine.arguments[2])

func loadPrivateKey() -> Curve25519.Signing.PrivateKey {
    let env = ProcessInfo.processInfo.environment
    let rawInputData: Data
    if let keyFile = env["LYRIFT_ED25519_PRIVATE_KEY_FILE"], !keyFile.isEmpty {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: keyFile)) else {
            fail("Could not read LYRIFT_ED25519_PRIVATE_KEY_FILE at \(keyFile)")
        }
        rawInputData = data
    } else if let keyEnv = env["LYRIFT_ED25519_PRIVATE_KEY"], !keyEnv.isEmpty {
        let trimmed = keyEnv.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.contains("\n"), FileManager.default.fileExists(atPath: trimmed) {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: trimmed)) else {
                fail("Could not read Ed25519 private key file at \(trimmed)")
            }
            rawInputData = data
        } else {
            rawInputData = Data(trimmed.utf8)
        }
    } else {
        fail("No Ed25519 private key provided")
    }

    // 1. Raw 32-byte binary key
    if rawInputData.count == 32, let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: rawInputData) {
        return key
    }

    guard let text = String(data: rawInputData, encoding: .utf8) else {
        fail("Unsupported binary Ed25519 key length (\(rawInputData.count) bytes)")
    }
    let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)

    // 2. PKCS#8 PEM Ed25519 key (-----BEGIN PRIVATE KEY-----)
    if trimmedText.contains("BEGIN PRIVATE KEY") {
        let base64Body = trimmedText
            .components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") }
            .joined()
        guard let der = Data(base64Encoded: base64Body, options: .ignoreUnknownCharacters) else {
            fail("Invalid Base64 inside Ed25519 PKCS#8 PEM")
        }
        // Standard RFC 8410 Ed25519 PKCS#8 DER prefix (16 bytes) + 32-byte raw seed
        let ed25519PKCS8Prefix = Data([
            0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06,
            0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20
        ])
        guard der.count == 48, der.starts(with: ed25519PKCS8Prefix) else {
            fail("Unsupported PKCS#8 PEM structure; expected 48-byte RFC 8410 Ed25519 private key")
        }
        let seed = Data(der.suffix(32))
        do {
            return try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        } catch {
            fail("Failed to construct Ed25519 key from PKCS#8 seed: \(error)")
        }
    }

    // 3. Base64-encoded 32-byte raw seed
    guard let decoded = Data(base64Encoded: trimmedText, options: .ignoreUnknownCharacters),
          decoded.count == 32
    else {
        fail("Ed25519 key must be a 32-byte raw key, Base64-encoded 32-byte key, or RFC 8410 PKCS#8 PEM")
    }
    do {
        return try Curve25519.Signing.PrivateKey(rawRepresentation: decoded)
    } catch {
        fail("Failed to construct Ed25519 key: \(error)")
    }
}

let privateKey = loadPrivateKey()

guard let handle = try? FileHandle(forReadingFrom: dmgURL) else {
    fail("Could not open DMG for hashing: \(dmgURL.path)")
}
defer { try? handle.close() }

var hasher = SHA256()
let chunkSize = 256 * 1024
while true {
    let chunk: Data?
    do {
        chunk = try autoreleasepool { try handle.read(upToCount: chunkSize) }
    } catch {
        fail("Failed reading DMG while hashing: \(error)")
    }
    guard let chunk, !chunk.isEmpty else { break }
    hasher.update(data: chunk)
}

let digestData = Data(hasher.finalize())
let signature: Data
do {
    signature = try privateKey.signature(for: digestData)
} catch {
    fail("Failed to sign DMG SHA-256 digest: \(error)")
}

guard privateKey.publicKey.isValidSignature(signature, for: digestData) else {
    fail("Self-check of generated Ed25519 signature failed")
}

let sigContent = signature.base64EncodedString() + "\n"
do {
    try sigContent.write(to: sigURL, atomically: true, encoding: .utf8)
} catch {
    fail("Failed writing signature file \(sigURL.path): \(error)")
}
SWIFT
fi

echo "Release artifacts ready:"
echo "  App: $APP_BUNDLE"
echo "  DMG: $DMG_PATH"
echo "  SHA: $SHA_PATH"
if [[ -f "$SIG_PATH" ]]; then
    echo "  SIG: $SIG_PATH"
fi
cat "$SHA_PATH"
