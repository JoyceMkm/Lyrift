import CryptoKit
import Foundation
import OSLog

public enum UpdateInstallStage: Equatable, Sendable {
    case downloading(progress: Double)
    case verifying
    case mounting
    case preparingSwap
    case readyToRelaunch
}

/// Downloads a GitHub Release `.dmg`, verifies SHA256 (fail-closed) and optional Ed25519 signature,
/// validates bundle identifier and code signature, stages the new `.app` on the same filesystem,
/// and spawns a detached atomic swap-and-relaunch helper script.
///
/// ## Ed25519 Signature Scheme
/// When `publicKeyBase64` is configured (32-byte raw Ed25519 public key encoded as Base64):
/// - The signed message is the **raw 32-byte SHA-256 digest** of the downloaded `.dmg` file
///   (`Data(SHA256.hash(data: dmgBytes))`), matching `scripts/build-release.sh`.
/// - The signature asset (`<dmg>.sig`) may be either raw 64-byte binary or Base64-encoded 64-byte text.
/// - Verification is fail-closed: missing `.sig` asset, non-200 HTTP response, malformed signature,
///   invalid public key, or signature mismatch all throw a specific `UpdateError`.
public final class UpdateInstaller: Sendable {
    public static let expectedBundleIdentifier = "com.lyrift.app"

    /// Info.plist key holding the Base64 Ed25519 release-signing public key. `scripts/build-app.sh`
    /// writes it when the release signing key is configured, so every signed build verifies the
    /// next update against the key it shipped with.
    public static let publicKeyInfoPlistKey = "LyriftUpdatePublicKey"

    /// Built-in Base64-encoded 32-byte raw Ed25519 public key for release verification, if this build has one.
    public static let defaultPublicKeyBase64: String? = publicKey(fromInfoDictionary: Bundle.main.infoDictionary)

    static func publicKey(fromInfoDictionary info: [String: Any]?) -> String? {
        guard let raw = info?[publicKeyInfoPlistKey] as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    internal typealias SwapLauncher = @Sendable (Int32, URL, URL) throws -> Void

    private static let hashChunkSize = 256 * 1024 // 256 KB
    private static let logger = Logger(subsystem: "com.lyrift.app", category: "UpdateInstaller")

    internal let session: URLSession
    private let publicKeyBase64: String?
    private let allowedDownloadHosts: Set<String>
    private let swapLauncher: SwapLauncher?

    public convenience init(
        session: URLSession? = nil,
        publicKeyBase64: String? = UpdateInstaller.defaultPublicKeyBase64,
        allowedDownloadHosts: Set<String> = UpdateService.defaultAllowedDownloadHosts
    ) {
        self.init(
            session: session,
            publicKeyBase64: publicKeyBase64,
            allowedDownloadHosts: allowedDownloadHosts,
            swapLauncher: nil
        )
    }

    internal init(
        session: URLSession? = nil,
        publicKeyBase64: String? = UpdateInstaller.defaultPublicKeyBase64,
        allowedDownloadHosts: Set<String> = UpdateService.defaultAllowedDownloadHosts,
        swapLauncher: SwapLauncher?
    ) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 300
            self.session = URLSession(configuration: config)
        }
        self.publicKeyBase64 = publicKeyBase64
        self.allowedDownloadHosts = Set(allowedDownloadHosts.map { $0.lowercased() })
        self.swapLauncher = swapLauncher
    }

    /// Downloads, verifies, mounts, stages, and schedules an atomic overwrite of `targetAppURL`.
    /// When this function returns cleanly, the caller should immediately terminate the app so
    /// the detached helper swaps the bundle and relaunches the new version.
    public func installUpdate(
        release: ReleaseInfo,
        targetAppURL: URL = Bundle.main.bundleURL,
        onStage: @escaping @Sendable (UpdateInstallStage) -> Void
    ) async throws {
        // Pre-flight validation: fail closed before touching network or disk.
        guard let dmgURL = release.dmgDownloadURL else {
            Self.logger.error("Install aborted: release \(release.tagName, privacy: .public) has no DMG asset")
            throw UpdateError.missingDownloadAsset
        }
        try UpdateService.validateDownloadURL(dmgURL, allowedHosts: allowedDownloadHosts)

        guard let shaURL = release.sha256DownloadURL else {
            Self.logger.error("Install aborted: release \(release.tagName, privacy: .public) has no matching .sha256 asset")
            throw UpdateError.missingChecksumAsset
        }
        try UpdateService.validateDownloadURL(shaURL, allowedHosts: allowedDownloadHosts)

        let configuredPublicKey: Curve25519.Signing.PublicKey?
        let signatureURL: URL?
        if let publicKeyBase64 {
            configuredPublicKey = try Self.parsePublicKey(base64: publicKeyBase64)
            guard let sigURL = release.signatureDownloadURL else {
                Self.logger.error("Install aborted: Ed25519 public key is configured but release \(release.tagName, privacy: .public) lacks .sig asset")
                throw UpdateError.missingSignatureAsset
            }
            try UpdateService.validateDownloadURL(sigURL, allowedHosts: allowedDownloadHosts)
            signatureURL = sigURL
        } else {
            configuredPublicKey = nil
            signatureURL = nil
        }

        try Self.validateTargetAppLocation(targetAppURL)

        let parentDir = targetAppURL.deletingLastPathComponent()
        let workID = UUID().uuidString.prefix(8)
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrift-update-\(workID)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        let safeDMGName = Self.sanitizedDMGFileName(release.dmgFileName)
        let dmgLocalURL = workDir.appendingPathComponent(safeDMGName)
        let mountDir = workDir.appendingPathComponent("mount", isDirectory: true)
        let stagedAppURL = parentDir.appendingPathComponent(".Lyrift-update-\(workID).app")

        var mounted = false
        var swapLaunched = false

        defer {
            if !swapLaunched, FileManager.default.fileExists(atPath: stagedAppURL.path) {
                do {
                    try FileManager.default.removeItem(at: stagedAppURL)
                } catch {
                    Self.logger.warning("Failed to clean up staged bundle at \(stagedAppURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
            if FileManager.default.fileExists(atPath: workDir.path) {
                do {
                    try FileManager.default.removeItem(at: workDir)
                } catch {
                    Self.logger.warning("Failed to clean up temporary update directory \(workDir.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
        }

        do {
            // 1. Download `.dmg` via chunked URLSessionDownloadTask, then compute SHA256 in 256KB chunks.
            onStage(.downloading(progress: 0))
            try await downloadFile(from: dmgURL, to: dmgLocalURL) { progress in
                onStage(.downloading(progress: progress))
            }

            // 2. Fail-closed SHA256 + optional Ed25519 verification.
            onStage(.verifying)
            let digest = try await Self.computeSHA256(of: dmgLocalURL)
            let computedSHA256Hex = Self.hexString(from: digest)

            try await verifySHA256(from: shaURL, expectedActualHex: computedSHA256Hex)

            if let publicKey = configuredPublicKey, let signatureURL {
                try await verifyEd25519Signature(
                    from: signatureURL,
                    digestData: Data(digest),
                    publicKey: publicKey
                )
            }

            // 3. Silently mount DMG read-only off the cooperative thread pool.
            onStage(.mounting)
            try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
            let attachResult = try await Self.runProcess(
                "/usr/bin/hdiutil",
                arguments: ["attach", "-nobrowse", "-readonly", "-mountpoint", mountDir.path, dmgLocalURL.path]
            )
            guard attachResult.exitCode == 0 else {
                Self.logger.error("hdiutil attach failed (exit \(attachResult.exitCode)): \(attachResult.output, privacy: .public)")
                throw UpdateError.mountFailed(attachResult.output)
            }
            mounted = true

            // 4. Locate and verify `Lyrift.app` inside the mounted DMG (bundle ID + strict codesign).
            let sourceAppURL = try findAppBundle(in: mountDir)
            try verifyBundleIdentifier(at: sourceAppURL)
            try await verifyCodeSignature(at: sourceAppURL)

            // 5. Stage new app next to the existing app on the same volume for atomic replacement.
            onStage(.preparingSwap)
            if FileManager.default.fileExists(atPath: stagedAppURL.path) {
                try FileManager.default.removeItem(at: stagedAppURL)
            }
            let copyResult = try await Self.runProcess(
                "/usr/bin/ditto",
                arguments: [sourceAppURL.path, stagedAppURL.path]
            )
            guard copyResult.exitCode == 0 else {
                Self.logger.error("ditto staging failed (exit \(copyResult.exitCode)): \(copyResult.output, privacy: .public)")
                throw UpdateError.installFailed(copyResult.output)
            }

            // Only strip quarantine/extended attributes if the app is NOT Developer-ID notarized.
            let isNotarized = await Self.isDeveloperIDNotarized(at: stagedAppURL)
            if !isNotarized {
                let xattrResult = try await Self.runProcess("/usr/bin/xattr", arguments: ["-cr", stagedAppURL.path])
                if xattrResult.exitCode != 0 {
                    Self.logger.warning("xattr -cr on staged app exited \(xattrResult.exitCode): \(xattrResult.output, privacy: .public)")
                }
            }

            // Detach DMG before handing off to the swap script.
            await detachDMG(at: mountDir)
            mounted = false

            // 6. Launch detached swap-and-relaunch script.
            let currentPID = ProcessInfo.processInfo.processIdentifier
            if let swapLauncher {
                try swapLauncher(currentPID, targetAppURL, stagedAppURL)
            } else {
                try launchSwapHelper(
                    currentPID: currentPID,
                    targetAppURL: targetAppURL,
                    stagedAppURL: stagedAppURL
                )
            }
            swapLaunched = true

            onStage(.readyToRelaunch)
        } catch {
            if mounted {
                await detachDMG(at: mountDir)
                mounted = false
            }
            Self.logger.error("Update installation failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    // MARK: - Validation Helpers

    internal static func validateTargetAppLocation(_ targetAppURL: URL) throws {
        let standardizedPath = targetAppURL.standardizedFileURL.path
        let resolvedPath = targetAppURL.resolvingSymlinksInPath().path
        if standardizedPath.contains("/AppTranslocation/") || resolvedPath.contains("/AppTranslocation/") {
            logger.error("Refusing update for translocated app bundle: \(standardizedPath, privacy: .public)")
            throw UpdateError.appTranslocated(targetAppURL.path)
        }

        guard targetAppURL.pathExtension == "app" else {
            logger.error("Target URL is not an .app bundle: \(targetAppURL.path, privacy: .public)")
            throw UpdateError.notInstalledAsAppBundle
        }

        let parentDir = targetAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path),
              FileManager.default.isWritableFile(atPath: targetAppURL.path)
        else {
            logger.error("Target app bundle or parent directory is not writable: \(targetAppURL.path, privacy: .public)")
            throw UpdateError.bundleNotWritable(targetAppURL.path)
        }
    }

    internal static func sanitizedDMGFileName(_ rawName: String?) -> String {
        guard let rawName else { return "Lyrift.dmg" }
        let lastComponent = (rawName as NSString).lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lastComponent.isEmpty,
              lastComponent != ".",
              lastComponent != "..",
              lastComponent != "/",
              !lastComponent.contains("/")
        else {
            return "Lyrift.dmg"
        }
        return lastComponent
    }

    // MARK: - SHA256 & Ed25519 Verification

    internal static func computeSHA256(of fileURL: URL) async throws -> SHA256Digest {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let handle = try FileHandle(forReadingFrom: fileURL)
                    defer {
                        do {
                            try handle.close()
                        } catch {
                            logger.warning("Failed to close file handle after hashing \(fileURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                        }
                    }

                    var hasher = SHA256()
                    while true {
                        let chunk: Data? = try autoreleasepool {
                            try handle.read(upToCount: hashChunkSize)
                        }
                        guard let chunk, !chunk.isEmpty else { break }
                        hasher.update(data: chunk)
                    }
                    continuation.resume(returning: hasher.finalize())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    internal static func hexString(from digest: SHA256Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private func verifySHA256(from shaURL: URL, expectedActualHex: String) async throws {
        let (shaData, statusCode) = try await fetchTrustedData(from: shaURL)
        guard statusCode == 200 else {
            Self.logger.error("SHA256 download failed with HTTP \(statusCode) from \(shaURL.absoluteString, privacy: .public)")
            throw UpdateError.checksumDownloadFailed(statusCode)
        }
        guard let shaText = String(data: shaData, encoding: .utf8),
              let expectedSHA = UpdateService.parseSHA256(from: shaText)
        else {
            Self.logger.error("SHA256 file from \(shaURL.absoluteString, privacy: .public) could not be parsed")
            throw UpdateError.invalidChecksumFormat
        }
        guard expectedSHA == expectedActualHex else {
            Self.logger.error("SHA256 mismatch: expected \(expectedSHA, privacy: .public), actual \(expectedActualHex, privacy: .public)")
            throw UpdateError.checksumMismatch(expected: expectedSHA, actual: expectedActualHex)
        }
    }

    public static func parsePublicKey(base64: String) throws -> Curve25519.Signing.PublicKey {
        let cleaned = base64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawKey = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters),
              rawKey.count == 32
        else {
            logger.error("Configured Ed25519 public key is not valid 32-byte Base64")
            throw UpdateError.invalidPublicKey
        }
        do {
            return try Curve25519.Signing.PublicKey(rawRepresentation: rawKey)
        } catch {
            logger.error("Failed to construct Ed25519 public key: \(error.localizedDescription, privacy: .public)")
            throw UpdateError.invalidPublicKey
        }
    }

    /// Decodes an Ed25519 signature asset that is either raw 64 bytes or Base64-encoded 64 bytes.
    public static func decodeEd25519Signature(_ data: Data) throws -> Data {
        if data.count == 64 {
            return data
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw UpdateError.invalidSignatureFormat
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let decoded = Data(base64Encoded: trimmed, options: .ignoreUnknownCharacters),
              decoded.count == 64
        else {
            throw UpdateError.invalidSignatureFormat
        }
        return decoded
    }

    /// Verifies an Ed25519 signature (raw 64 bytes or Base64) over the raw 32-byte SHA-256 digest of a DMG.
    public static func verifyEd25519Signature(
        _ signatureData: Data,
        forSHA256Digest digestData: Data,
        publicKeyBase64: String
    ) throws {
        let publicKey = try parsePublicKey(base64: publicKeyBase64)
        let rawSignature = try decodeEd25519Signature(signatureData)
        guard publicKey.isValidSignature(rawSignature, for: digestData) else {
            logger.error("Ed25519 signature verification failed")
            throw UpdateError.invalidSignature
        }
    }

    private func verifyEd25519Signature(
        from signatureURL: URL,
        digestData: Data,
        publicKey: Curve25519.Signing.PublicKey
    ) async throws {
        let (sigData, statusCode) = try await fetchTrustedData(from: signatureURL)
        guard statusCode == 200 else {
            Self.logger.error("Ed25519 signature download failed with HTTP \(statusCode) from \(signatureURL.absoluteString, privacy: .public)")
            throw UpdateError.signatureDownloadFailed(statusCode)
        }
        let rawSignature = try Self.decodeEd25519Signature(sigData)
        guard publicKey.isValidSignature(rawSignature, for: digestData) else {
            Self.logger.error("Ed25519 signature mismatch for \(signatureURL.absoluteString, privacy: .public)")
            throw UpdateError.invalidSignature
        }
    }

    // MARK: - Trusted Networking

    private func fetchTrustedData(from remoteURL: URL) async throws -> (Data, Int) {
        try UpdateService.validateDownloadURL(remoteURL, allowedHosts: allowedDownloadHosts)

        var request = URLRequest(url: remoteURL)
        request.setValue("Lyrift-Updater", forHTTPHeaderField: "User-Agent")

        let redirectDelegate = RedirectValidatingDelegate(allowedDownloadHosts: allowedDownloadHosts)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: redirectDelegate)
        } catch {
            if let blockedURL = redirectDelegate.blockedURL {
                Self.logger.error("Blocked redirect to untrusted URL: \(blockedURL, privacy: .public)")
                throw UpdateError.untrustedDownloadURL(blockedURL)
            }
            throw error
        }

        if let blockedURL = redirectDelegate.blockedURL {
            Self.logger.error("Blocked redirect to untrusted URL: \(blockedURL, privacy: .public)")
            throw UpdateError.untrustedDownloadURL(blockedURL)
        }

        guard let http = response as? HTTPURLResponse else {
            return (data, 0)
        }
        if let finalURL = http.url {
            try UpdateService.validateDownloadURL(finalURL, allowedHosts: allowedDownloadHosts)
        }
        return (data, http.statusCode)
    }

    private func downloadFile(
        from remoteURL: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try Task.checkCancellation()
        try UpdateService.validateDownloadURL(remoteURL, allowedHosts: allowedDownloadHosts)

        var request = URLRequest(url: remoteURL)
        request.setValue("Lyrift-Updater", forHTTPHeaderField: "User-Agent")

        let delegate = DownloadTaskDelegate(
            destinationURL: destinationURL,
            allowedDownloadHosts: allowedDownloadHosts,
            onProgress: onProgress
        )
        let downloadTask = session.downloadTask(with: request)
        downloadTask.delegate = delegate

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if delegate.attach(continuation: continuation) {
                    downloadTask.resume()
                }
            }
        } onCancel: {
            delegate.cancel(task: downloadTask)
        }
    }

    // MARK: - Bundle Verification & Helpers

    private func findAppBundle(in directory: URL) throws -> URL {
        let direct = directory.appendingPathComponent("Lyrift.app")
        if FileManager.default.fileExists(atPath: direct.path) {
            return direct
        }
        let items: [URL]
        do {
            items = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch {
            Self.logger.error("Failed to list mounted DMG contents at \(directory.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw UpdateError.appNotFoundInDMG
        }
        if let found = items.first(where: { $0.pathExtension == "app" }) {
            return found
        }
        throw UpdateError.appNotFoundInDMG
    }

    internal func verifyBundleIdentifier(at appURL: URL) throws {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let data: Data
        do {
            data = try Data(contentsOf: plistURL)
        } catch {
            Self.logger.error("Failed to read Info.plist at \(plistURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw UpdateError.bundleIdentifierMismatch("unknown")
        }

        let plistObject: Any
        do {
            plistObject = try PropertyListSerialization.propertyList(from: data, format: nil)
        } catch {
            Self.logger.error("Failed to parse Info.plist at \(plistURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw UpdateError.bundleIdentifierMismatch("unknown")
        }

        guard let plist = plistObject as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String
        else {
            Self.logger.error("CFBundleIdentifier missing in \(plistURL.path, privacy: .public)")
            throw UpdateError.bundleIdentifierMismatch("unknown")
        }

        guard bundleID == Self.expectedBundleIdentifier else {
            Self.logger.error("CFBundleIdentifier mismatch: found \(bundleID, privacy: .public), expected \(Self.expectedBundleIdentifier, privacy: .public)")
            throw UpdateError.bundleIdentifierMismatch(bundleID)
        }
    }

    internal func verifyCodeSignature(at appURL: URL) async throws {
        let result = try await Self.runProcess(
            "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", appURL.path]
        )
        guard result.exitCode == 0 else {
            Self.logger.error("codesign verification failed for \(appURL.path, privacy: .public): \(result.output, privacy: .public)")
            throw UpdateError.codeSignatureVerificationFailed(result.output)
        }
    }

    internal static func isDeveloperIDNotarized(at appURL: URL) async -> Bool {
        do {
            let codesignInfo = try await runProcess(
                "/usr/bin/codesign",
                arguments: ["-dv", "--verbose=2", appURL.path]
            )
            guard codesignInfo.exitCode == 0,
                  codesignInfo.output.contains("Authority=Developer ID Application:")
            else {
                return false
            }

            let assessment = try await runProcess(
                "/usr/sbin/spctl",
                arguments: ["--assess", "--type", "execute", appURL.path]
            )
            return assessment.exitCode == 0
        } catch {
            logger.warning("Unable to check Developer ID notarization status for \(appURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func detachDMG(at mountDir: URL) async {
        do {
            let result = try await Self.runProcess(
                "/usr/bin/hdiutil",
                arguments: ["detach", mountDir.path, "-force"],
                cancellable: false
            )
            if result.exitCode != 0 {
                Self.logger.warning("hdiutil detach exited \(result.exitCode) for \(mountDir.path, privacy: .public): \(result.output, privacy: .public)")
            }
        } catch {
            Self.logger.warning("Failed to detach DMG at \(mountDir.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func launchSwapHelper(
        currentPID: Int32,
        targetAppURL: URL,
        stagedAppURL: URL
    ) throws {
        let backupURL = targetAppURL.deletingLastPathComponent()
            .appendingPathComponent(".Lyrift-backup-\(UUID().uuidString.prefix(6)).app")
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrift-swap-\(UUID().uuidString.prefix(8)).sh")

        let script = Self.buildSwapHelperScript(
            currentPID: currentPID,
            targetAppURL: targetAppURL,
            stagedAppURL: stagedAppURL,
            backupURL: backupURL,
            scriptURL: scriptURL
        )

        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [scriptURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    internal static func buildSwapHelperScript(
        currentPID: Int32,
        targetAppURL: URL,
        stagedAppURL: URL,
        backupURL: URL,
        scriptURL: URL,
        maxWaitIterations: Int = 75
    ) -> String {
        """
        #!/bin/sh
        PID=\(currentPID)
        TARGET=\(Self.shellQuote(targetAppURL.path))
        STAGED=\(Self.shellQuote(stagedAppURL.path))
        BACKUP=\(Self.shellQuote(backupURL.path))
        SELF_SCRIPT=\(Self.shellQuote(scriptURL.path))

        # Wait up to 15s (75 x 0.2s) for the current Lyrift process to exit cleanly.
        COUNT=0
        while kill -0 "$PID" 2>/dev/null && [ "$COUNT" -lt \(maxWaitIterations) ]; do
            sleep 0.2
            COUNT=$((COUNT + 1))
        done

        # Abort safely if the old process is still running instead of moving a live app bundle.
        if kill -0 "$PID" 2>/dev/null; then
            rm -rf "$STAGED" "$SELF_SCRIPT"
            exit 1
        fi

        # Atomic swap with rollback safety.
        rm -rf "$BACKUP"
        if mv "$TARGET" "$BACKUP"; then
            if mv "$STAGED" "$TARGET"; then
                rm -rf "$BACKUP"
            else
                mv "$BACKUP" "$TARGET"
                rm -rf "$STAGED"
                rm -f "$SELF_SCRIPT"
                exit 1
            fi
        else
            rm -rf "$STAGED"
            rm -f "$SELF_SCRIPT"
            exit 1
        fi

        # Only clear quarantine/xattrs when the installed bundle is not Developer-ID notarized.
        if ! (/usr/bin/codesign -dv --verbose=2 "$TARGET" 2>&1 | /usr/bin/grep -q "Authority=Developer ID Application:" && /usr/sbin/spctl --assess --type execute "$TARGET" >/dev/null 2>&1); then
            /usr/bin/xattr -cr "$TARGET" 2>/dev/null || true
        fi

        /usr/bin/open "$TARGET"
        rm -f "$SELF_SCRIPT"
        """
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Runs a child process off the Swift cooperative thread pool, draining stdout/stderr to EOF
    /// BEFORE calling `waitUntilExit()` to prevent 64KB pipe buffer deadlocks, with cancellation support.
    internal static func runProcess(
        _ path: String,
        arguments: [String],
        cancellable: Bool = true
    ) async throws -> (exitCode: Int32, output: String) {
        if cancellable {
            try Task.checkCancellation()
        }

        let state = ProcessCancellationState()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    if cancellable && state.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: path)
                    process.arguments = arguments
                    process.standardInput = FileHandle.nullDevice

                    let pipe = Pipe()
                    process.standardOutput = pipe
                    process.standardError = pipe

                    guard state.register(process, honorCancellation: cancellable) else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    do {
                        try process.run()
                    } catch {
                        continuation.resume(throwing: error)
                        return
                    }

                    if cancellable && state.isCancelled && process.isRunning {
                        process.terminate()
                    }

                    // Close parent's write end so the read handle receives EOF as soon as the child exits.
                    do {
                        try pipe.fileHandleForWriting.close()
                    } catch {
                        logger.debug("Closing process pipe write end for \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    }

                    // Drain stdout+stderr to EOF BEFORE waitUntilExit() to avoid pipe buffer deadlocks.
                    let data: Data
                    do {
                        data = try pipe.fileHandleForReading.readToEnd() ?? Data()
                    } catch {
                        logger.warning("Error reading output pipe for \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                        data = Data()
                    }

                    do {
                        try pipe.fileHandleForReading.close()
                    } catch {
                        logger.debug("Closing process pipe read end for \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    }

                    process.waitUntilExit()

                    if cancellable && state.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    let text = String(data: data, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    continuation.resume(returning: (process.terminationStatus, text))
                }
            }
        } onCancel: {
            if cancellable {
                state.cancel()
            }
        }
    }
}

// MARK: - Private Concurrency & Networking Helpers

private final class ProcessCancellationState: @unchecked Sendable {
    private let lock = NSLock()
    private var _isCancelled = false
    private var _process: Process?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isCancelled
    }

    func register(_ process: Process, honorCancellation: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if honorCancellation && _isCancelled {
            return false
        }
        _process = process
        return true
    }

    func cancel() {
        lock.lock()
        _isCancelled = true
        let runningProcess = _process
        lock.unlock()

        if let runningProcess, runningProcess.isRunning {
            runningProcess.terminate()
        }
    }
}

private final class RedirectValidatingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let allowedDownloadHosts: Set<String>
    private let lock = NSLock()
    private var _blockedURL: String?

    init(allowedDownloadHosts: Set<String>) {
        self.allowedDownloadHosts = allowedDownloadHosts
    }

    var blockedURL: String? {
        lock.lock()
        defer { lock.unlock() }
        return _blockedURL
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url,
              UpdateService.isTrustedDownloadURL(nextURL, allowedHosts: allowedDownloadHosts)
        else {
            let badURL = request.url?.absoluteString ?? "(missing)"
            lock.lock()
            if _blockedURL == nil {
                _blockedURL = badURL
            }
            lock.unlock()
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }
}

private final class DownloadTaskDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let allowedDownloadHosts: Set<String>
    private let onProgress: @Sendable (Double) -> Void

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var isCancelled = false
    private var didMoveFile = false
    private var lastReportedProgress: Double = 0
    private var finishError: Error?

    init(
        destinationURL: URL,
        allowedDownloadHosts: Set<String>,
        onProgress: @escaping @Sendable (Double) -> Void
    ) {
        self.destinationURL = destinationURL
        self.allowedDownloadHosts = allowedDownloadHosts
        self.onProgress = onProgress
    }

    /// Attaches the continuation before starting the download task.
    /// Returns `false` if already cancelled (having already resumed the continuation with `CancellationError`).
    func attach(continuation: CheckedContinuation<Void, Error>) -> Bool {
        lock.lock()
        if isCancelled {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return false
        }
        self.continuation = continuation
        lock.unlock()
        return true
    }

    func cancel(task: URLSessionDownloadTask) {
        lock.lock()
        isCancelled = true
        lock.unlock()
        task.cancel()
    }

    private func recordErrorIfNeeded(_ error: Error) {
        lock.lock()
        if finishError == nil {
            finishError = error
        }
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url,
              UpdateService.isTrustedDownloadURL(nextURL, allowedHosts: allowedDownloadHosts)
        else {
            let badURL = request.url?.absoluteString ?? "(missing)"
            recordErrorIfNeeded(UpdateError.untrustedDownloadURL(badURL))
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let progress = min(0.99, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        lock.lock()
        let shouldReport = progress - lastReportedProgress >= 0.02
        if shouldReport {
            lastReportedProgress = progress
        }
        lock.unlock()
        if shouldReport {
            onProgress(progress)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let http = downloadTask.response as? HTTPURLResponse else {
            recordErrorIfNeeded(UpdateError.httpError(0))
            return
        }
        if let finalURL = http.url,
           !UpdateService.isTrustedDownloadURL(finalURL, allowedHosts: allowedDownloadHosts)
        {
            recordErrorIfNeeded(UpdateError.untrustedDownloadURL(finalURL.absoluteString))
            return
        }
        guard http.statusCode == 200 else {
            recordErrorIfNeeded(UpdateError.httpError(http.statusCode))
            return
        }

        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: location, to: destinationURL)
            lock.lock()
            didMoveFile = true
            lock.unlock()
        } catch {
            recordErrorIfNeeded(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let cont = continuation
        continuation = nil
        let recordedError = finishError
        let moved = didMoveFile
        let cancelled = isCancelled
        lock.unlock()

        guard let cont else { return }

        if let recordedError {
            cont.resume(throwing: recordedError)
            return
        }
        if let error {
            if cancelled || (error as? URLError)?.code == .cancelled {
                cont.resume(throwing: CancellationError())
            } else {
                cont.resume(throwing: error)
            }
            return
        }
        if moved {
            onProgress(1.0)
            cont.resume(returning: ())
        } else {
            let code = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            cont.resume(throwing: UpdateError.httpError(code))
        }
    }
}
