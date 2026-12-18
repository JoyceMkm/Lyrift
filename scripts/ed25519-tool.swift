// Ed25519 helper for Lyrift update signing.
//
// Usage (run with `swift scripts/ed25519-tool.swift <command>`):
//   generate <private-key-path>   Create a new key pair. Writes the Base64 private seed to
//                                 <private-key-path> (mode 0600, never overwrites) and prints the
//                                 Base64 public key. Store the private key as the
//                                 LYRIFT_ED25519_PRIVATE_KEY secret; never commit it.
//   public-key                    Print the Base64 public key for the configured private key.
//   sign <file> <signature-path>  Sign the raw SHA-256 digest of <file>, matching
//                                 UpdateInstaller.verifyEd25519Signature(_:forSHA256Digest:publicKeyBase64:).
//
// The private key is read from LYRIFT_ED25519_PRIVATE_KEY_FILE (path) or LYRIFT_ED25519_PRIVATE_KEY
// (Base64 32-byte seed, RFC 8410 PKCS#8 PEM text, or a path to a key file).
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("Error: \(message)\n".utf8))
    exit(1)
}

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

func sha256Digest(of fileURL: URL) -> Data {
    guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
        fail("Could not open file for hashing: \(fileURL.path)")
    }
    defer { try? handle.close() }

    var hasher = SHA256()
    let chunkSize = 256 * 1024
    while true {
        let chunk: Data?
        do {
            chunk = try autoreleasepool { try handle.read(upToCount: chunkSize) }
        } catch {
            fail("Failed reading \(fileURL.path) while hashing: \(error)")
        }
        guard let chunk, !chunk.isEmpty else { break }
        hasher.update(data: chunk)
    }
    return Data(hasher.finalize())
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "generate":
    guard arguments.count == 2 else { fail("Usage: ed25519-tool.swift generate <private-key-path>") }
    let keyPath = arguments[1]
    // O_EXCL refuses an existing file or symlink atomically, and the 0600 mode applies at creation,
    // so the seed is never readable by other users, not even briefly.
    let fd = open(keyPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else {
        let reason = String(cString: strerror(errno))
        fail("Could not create private key file at \(keyPath) (\(reason)); existing files are never overwritten")
    }
    let privateKey = Curve25519.Signing.PrivateKey()
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    do {
        try handle.write(contentsOf: Data((privateKey.rawRepresentation.base64EncodedString() + "\n").utf8))
        try handle.close()
    } catch {
        fail("Could not write private key to \(keyPath): \(error)")
    }
    print(privateKey.publicKey.rawRepresentation.base64EncodedString())

case "public-key":
    guard arguments.count == 1 else { fail("Usage: ed25519-tool.swift public-key") }
    print(loadPrivateKey().publicKey.rawRepresentation.base64EncodedString())

case "sign":
    guard arguments.count == 3 else { fail("Usage: ed25519-tool.swift sign <file> <signature-path>") }
    let privateKey = loadPrivateKey()
    let digest = sha256Digest(of: URL(fileURLWithPath: arguments[1]))
    let signature: Data
    do {
        signature = try privateKey.signature(for: digest)
    } catch {
        fail("Failed to sign SHA-256 digest: \(error)")
    }
    guard privateKey.publicKey.isValidSignature(signature, for: digest) else {
        fail("Self-check of generated Ed25519 signature failed")
    }
    do {
        try (signature.base64EncodedString() + "\n").write(
            to: URL(fileURLWithPath: arguments[2]),
            atomically: true,
            encoding: .utf8
        )
    } catch {
        fail("Failed writing signature file \(arguments[2]): \(error)")
    }

default:
    fail("Unknown command. Use: generate <private-key-path> | public-key | sign <file> <signature-path>")
}
