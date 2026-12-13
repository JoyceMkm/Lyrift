import CryptoKit
import Foundation

public enum UpdateInstallStage: Equatable, Sendable {
    case downloading(progress: Double)
    case verifying
    case mounting
    case preparingSwap
    case readyToRelaunch
}

/// Downloads a GitHub Release `.dmg`, verifies SHA256 (when available), stages the new `.app`
/// on the same filesystem, and spawns a detached atomic swap-and-relaunch helper script.
public final class UpdateInstaller: Sendable {
    public static let expectedBundleIdentifier = "com.lyrift.app"

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 300
            self.session = URLSession(configuration: config)
        }
    }

    /// Downloads, verifies, mounts, stages, and schedules an atomic overwrite of `targetAppURL`.
    /// When this function returns cleanly, the caller should immediately terminate the app so
    /// the detached helper swaps the bundle and relaunches the new version.
    public func installUpdate(
        release: ReleaseInfo,
        targetAppURL: URL = Bundle.main.bundleURL,
        onStage: @escaping @Sendable (UpdateInstallStage) -> Void
    ) async throws {
        guard let dmgURL = release.dmgDownloadURL else {
            throw UpdateError.missingDownloadAsset
        }

        // Validate we are running from a writable `.app` bundle.
        guard targetAppURL.pathExtension == "app" else {
            throw UpdateError.notInstalledAsAppBundle
        }
        let parentDir = targetAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            throw UpdateError.bundleNotWritable(targetAppURL.path)
        }

        let workID = UUID().uuidString.prefix(8)
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrift-update-\(workID)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        let dmgLocalURL = workDir.appendingPathComponent(release.dmgFileName ?? "Lyrift.dmg")
        let mountDir = workDir.appendingPathComponent("mount", isDirectory: true)
        let stagedAppURL = parentDir.appendingPathComponent(".Lyrift-update-\(workID).app")

        var mounted = false
        defer {
            if mounted {
                _ = try? Self.runProcess("/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-force"])
            }
            try? FileManager.default.removeItem(at: workDir)
        }

        // 1. Stream download `.dmg` while computing SHA256.
        onStage(.downloading(progress: 0))
        let computedSHA256 = try await downloadAndHash(from: dmgURL, to: dmgLocalURL) { progress in
            onStage(.downloading(progress: progress))
        }

        // 2. Verify SHA256 if the release provides a `.sha256` checksum asset.
        if let shaURL = release.sha256DownloadURL {
            onStage(.verifying)
            let (shaData, shaResp) = try await session.data(from: shaURL)
            if let http = shaResp as? HTTPURLResponse, http.statusCode == 200,
               let shaText = String(data: shaData, encoding: .utf8),
               let expectedSHA = UpdateService.parseSHA256(from: shaText)
            {
                guard expectedSHA == computedSHA256 else {
                    throw UpdateError.checksumMismatch(expected: expectedSHA, actual: computedSHA256)
                }
            }
        }

        // 3. Silently mount DMG read-only.
        onStage(.mounting)
        try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
        let attachResult = try Self.runProcess(
            "/usr/bin/hdiutil",
            arguments: ["attach", "-nobrowse", "-readonly", "-mountpoint", mountDir.path, dmgLocalURL.path]
        )
        guard attachResult.exitCode == 0 else {
            throw UpdateError.mountFailed(attachResult.output)
        }
        mounted = true

        // 4. Locate and verify `Lyrift.app` inside the mounted DMG.
        let sourceAppURL = try findAppBundle(in: mountDir)
        try verifyBundleIdentifier(at: sourceAppURL)

        // 5. Stage new app next to the existing app on the same volume for atomic replacement.
        onStage(.preparingSwap)
        try? FileManager.default.removeItem(at: stagedAppURL)
        let copyResult = try Self.runProcess(
            "/usr/bin/ditto",
            arguments: [sourceAppURL.path, stagedAppURL.path]
        )
        guard copyResult.exitCode == 0 else {
            throw UpdateError.installFailed(copyResult.output)
        }
        _ = try? Self.runProcess("/usr/bin/xattr", arguments: ["-cr", stagedAppURL.path])

        // Detach DMG before handing off to the swap script.
        _ = try? Self.runProcess("/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-force"])
        mounted = false

        // 6. Launch detached swap-and-relaunch script.
        try launchSwapHelper(
            currentPID: ProcessInfo.processInfo.processIdentifier,
            targetAppURL: targetAppURL,
            stagedAppURL: stagedAppURL
        )

        onStage(.readyToRelaunch)
    }

    private func downloadAndHash(
        from remoteURL: URL,
        to localURL: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        var request = URLRequest(url: remoteURL)
        request.setValue("Lyrift-Updater", forHTTPHeaderField: "User-Agent")

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw UpdateError.httpError(code)
        }

        let expectedBytes = http.expectedContentLength
        FileManager.default.createFile(atPath: localURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: localURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        var buffer = Data()
        buffer.reserveCapacity(65_536)
        var totalReceived: Int64 = 0
        var lastReportedProgress: Double = 0

        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= 65_536 {
                try handle.write(contentsOf: buffer)
                hasher.update(data: buffer)
                totalReceived += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)

                if expectedBytes > 0 {
                    let progress = min(0.99, Double(totalReceived) / Double(expectedBytes))
                    if progress - lastReportedProgress >= 0.02 {
                        lastReportedProgress = progress
                        onProgress(progress)
                    }
                }
            }
        }

        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            hasher.update(data: buffer)
            totalReceived += Int64(buffer.count)
        }

        onProgress(1.0)
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func findAppBundle(in directory: URL) throws -> URL {
        let direct = directory.appendingPathComponent("Lyrift.app")
        if FileManager.default.fileExists(atPath: direct.path) {
            return direct
        }
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        if let found = items.first(where: { $0.pathExtension == "app" }) {
            return found
        }
        throw UpdateError.appNotFoundInDMG
    }

    private func verifyBundleIdentifier(at appURL: URL) throws {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard
            let data = try? Data(contentsOf: plistURL),
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let bundleID = plist["CFBundleIdentifier"] as? String
        else {
            throw UpdateError.bundleIdentifierMismatch("unknown")
        }
        guard bundleID == Self.expectedBundleIdentifier else {
            throw UpdateError.bundleIdentifierMismatch(bundleID)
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

        let script = """
        #!/bin/sh
        PID=\(currentPID)
        TARGET=\(Self.shellQuote(targetAppURL.path))
        STAGED=\(Self.shellQuote(stagedAppURL.path))
        BACKUP=\(Self.shellQuote(backupURL.path))
        SELF_SCRIPT=\(Self.shellQuote(scriptURL.path))

        # Wait up to 15s for the current Lyrift process to exit cleanly.
        COUNT=0
        while kill -0 "$PID" 2>/dev/null && [ "$COUNT" -lt 75 ]; do
            sleep 0.2
            COUNT=$((COUNT + 1))
        done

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

        /usr/bin/xattr -cr "$TARGET" 2>/dev/null || true
        /usr/bin/open "$TARGET"
        rm -f "$SELF_SCRIPT"
        """

        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [scriptURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func runProcess(_ path: String, arguments: [String]) throws -> (exitCode: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        try process.run()
        process.waitUntilExit()

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (process.terminationStatus, text)
    }
}
