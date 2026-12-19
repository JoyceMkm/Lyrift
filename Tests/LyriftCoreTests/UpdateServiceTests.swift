import CryptoKit
import Foundation
import XCTest
@testable import LyriftCore

final class UpdateServiceTests: XCTestCase {
    private var tempDirectories: [URL] = []

    override func tearDown() {
        MockUpdateURLProtocol.reset()
        for dir in tempDirectories {
            // Restore write permissions in case a test made a subdirectory read-only.
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            if let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) {
                for case let url as URL in enumerator {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
                }
            }
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirectories.removeAll()
        super.tearDown()
    }

    // MARK: - SemanticVersion

    func testSemanticVersionParsingAndComparison() {
        let v010 = SemanticVersion(parsing: "v0.1.0")
        let v020 = SemanticVersion(parsing: "0.2.0")
        let v020Beta = SemanticVersion(parsing: "v0.2.0-beta.1")
        let v100 = SemanticVersion(parsing: "v1.0.0")

        XCTAssertNotNil(v010)
        XCTAssertNotNil(v020)
        XCTAssertNotNil(v020Beta)
        XCTAssertNotNil(v100)

        XCTAssertLessThan(v010!, v020Beta!)
        XCTAssertLessThan(v020Beta!, v020!)
        XCTAssertLessThan(v020!, v100!)
        XCTAssertEqual(SemanticVersion(parsing: "v0.1.0"), SemanticVersion(parsing: "0.1.0"))
        XCTAssertEqual(SemanticVersion(parsing: "V1.2.3+build.42"), SemanticVersion(major: 1, minor: 2, patch: 3))
        XCTAssertNil(SemanticVersion(parsing: "not-a-version"))
    }

    func testParsesValidSHA256Output() {
        let valid = "466ec46b3eed57a2889e0d99f4630d9650e07c3b900740fdddcb2f9b27953353  Lyrift-0.1.0-arm64.dmg\n"
        XCTAssertEqual(
            UpdateService.parseSHA256(from: valid),
            "466ec46b3eed57a2889e0d99f4630d9650e07c3b900740fdddcb2f9b27953353"
        )
        let upper = "466EC46B3EED57A2889E0D99F4630D9650E07C3B900740FDDDCB2F9B27953353"
        XCTAssertEqual(
            UpdateService.parseSHA256(from: upper),
            "466ec46b3eed57a2889e0d99f4630d9650e07c3b900740fdddcb2f9b27953353"
        )
        XCTAssertNil(UpdateService.parseSHA256(from: "too-short"))
        XCTAssertNil(UpdateService.parseSHA256(from: String(repeating: "z", count: 64)))
    }

    // MARK: - Repository Validation & Asset Selection

    func testRepositoryValidationRejectsPathAndQueryInjection() {
        XCTAssertTrue(UpdateService.isValidRepository("JoyceMkm/Lyrift"))
        XCTAssertTrue(UpdateService.isValidRepository("org_1-name/repo.2_test"))
        XCTAssertTrue(UpdateService.isValidRepository("  JoyceMkm/Lyrift  "))

        let invalidRepos = [
            "",
            "Lyrift",
            "owner/repo/extra",
            "owner/repo?per_page=100",
            "owner/repo#fragment",
            "../repo",
            "owner/..",
            "./repo",
            "owner/.",
            "owner/repo%2fother",
            "owner/repo name",
            "owner/repo\nX-Injected: true",
            "/owner/repo",
            "owner/repo/"
        ]
        for repo in invalidRepos {
            XCTAssertFalse(UpdateService.isValidRepository(repo), "Expected invalid repository: \(repo)")
        }
    }

    func testConvertReleaseSelectsArchitectureDMGAndStrictMatchingChecksumAndSig() throws {
        let dto = GitHubReleaseDTO(
            tagName: "v0.2.0",
            name: "Lyrift 0.2.0",
            body: "- Added auto-updater",
            htmlURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/tag/v0.2.0")!,
            assets: [
                GitHubAssetDTO(
                    name: "Lyrift-0.2.0-x86_64.dmg",
                    browserDownloadURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-x86_64.dmg")!
                ),
                GitHubAssetDTO(
                    name: "Lyrift-0.2.0-x86_64.dmg.sha256",
                    browserDownloadURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-x86_64.dmg.sha256")!
                ),
                GitHubAssetDTO(
                    name: "Lyrift-0.2.0-arm64.dmg",
                    browserDownloadURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-arm64.dmg")!
                ),
                GitHubAssetDTO(
                    name: "Lyrift-0.2.0-arm64.dmg.sha256",
                    browserDownloadURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-arm64.dmg.sha256")!
                ),
                GitHubAssetDTO(
                    name: "Lyrift-0.2.0-arm64.dmg.sig",
                    browserDownloadURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-arm64.dmg.sig")!
                )
            ]
        )

        let arm64Release = try UpdateService.convertRelease(dto, architecture: .arm64)
        XCTAssertEqual(arm64Release.version, SemanticVersion(major: 0, minor: 2, patch: 0))
        XCTAssertEqual(arm64Release.dmgFileName, "Lyrift-0.2.0-arm64.dmg")
        XCTAssertEqual(arm64Release.dmgDownloadURL?.lastPathComponent, "Lyrift-0.2.0-arm64.dmg")
        XCTAssertEqual(arm64Release.sha256DownloadURL?.lastPathComponent, "Lyrift-0.2.0-arm64.dmg.sha256")
        XCTAssertEqual(arm64Release.signatureDownloadURL?.lastPathComponent, "Lyrift-0.2.0-arm64.dmg.sig")
        XCTAssertTrue(arm64Release.canAutoInstall)

        let intelRelease = try UpdateService.convertRelease(dto, architecture: .x86_64)
        XCTAssertEqual(intelRelease.dmgFileName, "Lyrift-0.2.0-x86_64.dmg")
        XCTAssertEqual(intelRelease.sha256DownloadURL?.lastPathComponent, "Lyrift-0.2.0-x86_64.dmg.sha256")
        XCTAssertNil(intelRelease.signatureDownloadURL)
        XCTAssertTrue(intelRelease.canAutoInstall)
    }

    func testConvertReleaseFallsBackToUniversalThenGenericDMGAndNeverCrossArchitecture() throws {
        let universalDTO = GitHubReleaseDTO(
            tagName: "v0.3.0",
            name: nil,
            body: nil,
            htmlURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/tag/v0.3.0")!,
            assets: [
                GitHubAssetDTO(
                    name: "Lyrift-0.3.0.dmg",
                    browserDownloadURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.3.0/Lyrift-0.3.0.dmg")!
                ),
                GitHubAssetDTO(
                    name: "Lyrift-0.3.0-universal.dmg",
                    browserDownloadURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.3.0/Lyrift-0.3.0-universal.dmg")!
                )
            ]
        )
        XCTAssertEqual(
            try UpdateService.convertRelease(universalDTO, architecture: .arm64).dmgFileName,
            "Lyrift-0.3.0-universal.dmg"
        )
        XCTAssertEqual(
            try UpdateService.convertRelease(universalDTO, architecture: .x86_64).dmgFileName,
            "Lyrift-0.3.0-universal.dmg"
        )

        let genericOnlyDTO = GitHubReleaseDTO(
            tagName: "v0.3.0",
            name: nil,
            body: nil,
            htmlURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/tag/v0.3.0")!,
            assets: [
                GitHubAssetDTO(
                    name: "Lyrift-0.3.0.dmg",
                    browserDownloadURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.3.0/Lyrift-0.3.0.dmg")!
                )
            ]
        )
        XCTAssertEqual(
            try UpdateService.convertRelease(genericOnlyDTO, architecture: .x86_64).dmgFileName,
            "Lyrift-0.3.0.dmg"
        )

        // arm64-only release must NOT select arm64 DMG on x86_64.
        let armOnlyDTO = GitHubReleaseDTO(
            tagName: "v0.3.0",
            name: nil,
            body: nil,
            htmlURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/tag/v0.3.0")!,
            assets: [
                GitHubAssetDTO(
                    name: "Lyrift-0.3.0-arm64.dmg",
                    browserDownloadURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.3.0/Lyrift-0.3.0-arm64.dmg")!
                )
            ]
        )
        let intelResult = try UpdateService.convertRelease(armOnlyDTO, architecture: .x86_64)
        XCTAssertNil(intelResult.dmgFileName)
        XCTAssertFalse(intelResult.canAutoInstall)
    }

    func testStrictSHA256MatchingDoesNotFallbackToAnotherArchChecksum() throws {
        let dto = GitHubReleaseDTO(
            tagName: "v0.2.0",
            name: "Lyrift 0.2.0",
            body: "",
            htmlURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/tag/v0.2.0")!,
            assets: [
                GitHubAssetDTO(
                    name: "Lyrift-0.2.0-arm64.dmg",
                    browserDownloadURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-arm64.dmg")!
                ),
                GitHubAssetDTO(
                    name: "Lyrift-0.2.0-x86_64.dmg.sha256",
                    browserDownloadURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-x86_64.dmg.sha256")!
                ),
                GitHubAssetDTO(
                    name: "Lyrift-0.2.0-x86_64.dmg.sig",
                    browserDownloadURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-x86_64.dmg.sig")!
                )
            ]
        )

        let release = try UpdateService.convertRelease(dto, architecture: .arm64)
        XCTAssertEqual(release.dmgFileName, "Lyrift-0.2.0-arm64.dmg")
        XCTAssertNil(release.sha256DownloadURL, "Must NOT select another architecture's .sha256 file")
        XCTAssertNil(release.signatureDownloadURL, "Must NOT select another architecture's .sig file")
        XCTAssertFalse(release.canAutoInstall)
    }

    func testTrustedDownloadURLValidationAndCustomAllowlist() throws {
        let trustedDTO = GitHubReleaseDTO(
            tagName: "v0.2.0",
            name: "Lyrift 0.2.0",
            body: "",
            htmlURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/tag/v0.2.0")!,
            assets: [
                GitHubAssetDTO(
                    name: "Lyrift-0.2.0-arm64.dmg",
                    browserDownloadURL: URL(string: "https://objects.githubusercontent.com/assets/Lyrift-0.2.0-arm64.dmg")!
                ),
                GitHubAssetDTO(
                    name: "Lyrift-0.2.0-arm64.dmg.sha256",
                    browserDownloadURL: URL(string: "https://release-assets.githubusercontent.com/assets/Lyrift-0.2.0-arm64.dmg.sha256")!
                )
            ]
        )
        let release = try UpdateService.convertRelease(trustedDTO, architecture: .arm64)
        XCTAssertTrue(release.canAutoInstall)

        // Reject HTTP (non-HTTPS)
        let httpDTO = GitHubReleaseDTO(
            tagName: "v0.2.0",
            name: nil,
            body: nil,
            htmlURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/tag/v0.2.0")!,
            assets: [
                GitHubAssetDTO(
                    name: "Lyrift-0.2.0-arm64.dmg",
                    browserDownloadURL: URL(string: "http://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-arm64.dmg")!
                )
            ]
        )
        XCTAssertThrowsError(try UpdateService.convertRelease(httpDTO, architecture: .arm64)) { error in
            guard case UpdateError.untrustedDownloadURL = error else {
                return XCTFail("Expected untrustedDownloadURL, got \(error)")
            }
        }

        // Reject untrusted host by default, allow when injected
        let customHostDTO = GitHubReleaseDTO(
            tagName: "v0.2.0",
            name: nil,
            body: nil,
            htmlURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/tag/v0.2.0")!,
            assets: [
                GitHubAssetDTO(
                    name: "Lyrift-0.2.0-arm64.dmg",
                    browserDownloadURL: URL(string: "https://evil.example.com/Lyrift-0.2.0-arm64.dmg")!
                )
            ]
        )
        XCTAssertThrowsError(try UpdateService.convertRelease(customHostDTO, architecture: .arm64)) { error in
            guard case UpdateError.untrustedDownloadURL = error else {
                return XCTFail("Expected untrustedDownloadURL, got \(error)")
            }
        }

        let customAllowed = try UpdateService.convertRelease(
            customHostDTO,
            architecture: .arm64,
            allowedDownloadHosts: ["evil.example.com"]
        )
        XCTAssertEqual(customAllowed.dmgDownloadURL?.host, "evil.example.com")
    }

    func testPlainTextNotesDropMarkdownSyntax() throws {
        let release = ReleaseInfo(
            tagName: "v1.0.0",
            version: SemanticVersion(major: 1, minor: 0, patch: 0),
            title: "v1.0.0",
            notes: """
            ## What's Changed

            * **Faster** lookup by @someone in [#12](https://example.com/12)\r
              - `LRCLIB` first
            #hashtag stays
            """,
            htmlURL: try XCTUnwrap(URL(string: "https://example.com")),
            dmgDownloadURL: nil,
            dmgFileName: nil,
            sha256DownloadURL: nil,
            publishedAt: nil
        )
        XCTAssertEqual(
            release.plainTextNotes,
            """
            What's Changed
            • Faster lookup by @someone in #12
            • LRCLIB first
            #hashtag stays
            """
        )
    }

    // MARK: - UpdateService.checkForUpdates (Mock URLProtocol)

    func testCheckForUpdatesUpdateAvailableUpToDateAndErrors() async throws {
        let session = makeMockSession()
        let service = UpdateService(session: session)
        let archToken = UpdateArchitecture.current.rawValue

        let releaseJSON = """
        {
          "tag_name": "v0.2.0",
          "name": "Lyrift 0.2.0",
          "body": "Security hardened updater",
          "html_url": "https://github.com/JoyceMkm/Lyrift/releases/tag/v0.2.0",
          "published_at": "2026-05-01T12:00:00Z",
          "assets": [
            {
              "name": "Lyrift-0.2.0-\(archToken).dmg",
              "browser_download_url": "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-\(archToken).dmg"
            },
            {
              "name": "Lyrift-0.2.0-\(archToken).dmg.sha256",
              "browser_download_url": "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-\(archToken).dmg.sha256"
            },
            {
              "name": "Lyrift-0.2.0-\(archToken).dmg.sig",
              "browser_download_url": "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-\(archToken).dmg.sig"
            }
          ]
        }
        """

        // 1. 200 -> updateAvailable
        MockUpdateURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.github.com/repos/JoyceMkm/Lyrift/releases/latest")
            return .data(statusCode: 200, data: Data(releaseJSON.utf8))
        }
        let availableResult = try await service.checkForUpdates(
            currentVersion: SemanticVersion(major: 0, minor: 1, patch: 0),
            repository: "JoyceMkm/Lyrift"
        )
        guard case let .updateAvailable(release) = availableResult else {
            return XCTFail("Expected .updateAvailable, got \(availableResult)")
        }
        XCTAssertEqual(release.version, SemanticVersion(major: 0, minor: 2, patch: 0))
        XCTAssertTrue(release.canAutoInstall)
        XCTAssertNotNil(release.signatureDownloadURL)

        // 2. 200 -> upToDate
        let upToDateResult = try await service.checkForUpdates(
            currentVersion: SemanticVersion(major: 0, minor: 2, patch: 0),
            repository: "JoyceMkm/Lyrift"
        )
        XCTAssertEqual(
            upToDateResult,
            .upToDate(
                current: SemanticVersion(major: 0, minor: 2, patch: 0),
                latest: SemanticVersion(major: 0, minor: 2, patch: 0)
            )
        )

        // 3. 404 -> noReleasePublished
        MockUpdateURLProtocol.setHandler { _ in
            .data(statusCode: 404, data: Data("{\"message\":\"Not Found\"}".utf8))
        }
        await assertThrowsUpdateError(.noReleasePublished) {
            _ = try await service.checkForUpdates(
                currentVersion: SemanticVersion(major: 0, minor: 1, patch: 0),
                repository: "JoyceMkm/Lyrift"
            )
        }

        // 4. 500 -> httpError(500)
        MockUpdateURLProtocol.setHandler { _ in
            .data(statusCode: 500, data: Data("Internal Server Error".utf8))
        }
        await assertThrowsUpdateError(.httpError(500)) {
            _ = try await service.checkForUpdates(
                currentVersion: SemanticVersion(major: 0, minor: 1, patch: 0),
                repository: "JoyceMkm/Lyrift"
            )
        }

        // 5. Invalid repository / path traversal -> invalidRepository (must never hit network)
        MockUpdateURLProtocol.setHandler { request in
            XCTFail("Network should not be called for invalid repository: \(request.url?.absoluteString ?? "")")
            return .data(statusCode: 500, data: Data())
        }
        for badRepo in ["../evil", "owner/..", "owner/repo?foo=1", "owner/repo/extra", "owner/repo#x"] {
            await assertThrowsUpdateError(.invalidRepository) {
                _ = try await service.checkForUpdates(
                    currentVersion: SemanticVersion(major: 0, minor: 1, patch: 0),
                    repository: badRepo
                )
            }
        }
    }

    // MARK: - UpdateInstaller Fail-Closed SHA256

    func testInstallerFailsClosedWhenSHA256MissingHTTP500MalformedOrMismatched() async throws {
        let session = makeMockSession()
        let installer = UpdateInstaller(session: session)
        let targetApp = try makeDummyInstalledApp()

        let dmgURL = URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-arm64.dmg")!
        let shaURL = URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-arm64.dmg.sha256")!
        let dmgPayload = Data("fake-dmg-payload-bytes".utf8)
        let actualSHA = sha256Hex(of: dmgPayload)

        // 1. Missing .sha256 URL -> missingChecksumAsset (without even downloading DMG)
        MockUpdateURLProtocol.setHandler { _ in
            XCTFail("DMG should not be downloaded when sha256DownloadURL is nil")
            return .data(statusCode: 200, data: dmgPayload)
        }
        let releaseMissingSHA = makeReleaseInfo(dmgURL: dmgURL, shaURL: nil)
        await assertThrowsUpdateError(.missingChecksumAsset) {
            try await installer.installUpdate(release: releaseMissingSHA, targetAppURL: targetApp) { _ in }
        }

        // 2. .sha256 returns HTTP 500 -> checksumDownloadFailed(500)
        MockUpdateURLProtocol.setHandler { request in
            if request.url == dmgURL {
                return .data(statusCode: 200, data: dmgPayload)
            }
            return .data(statusCode: 500, data: Data("server error".utf8))
        }
        let releaseWithSHA = makeReleaseInfo(dmgURL: dmgURL, shaURL: shaURL)
        await assertThrowsUpdateError(.checksumDownloadFailed(500)) {
            try await installer.installUpdate(release: releaseWithSHA, targetAppURL: targetApp) { _ in }
        }

        // 3. .sha256 malformed text -> invalidChecksumFormat
        MockUpdateURLProtocol.setHandler { request in
            if request.url == dmgURL {
                return .data(statusCode: 200, data: dmgPayload)
            }
            return .data(statusCode: 200, data: Data("not-a-valid-sha256\n".utf8))
        }
        await assertThrowsUpdateError(.invalidChecksumFormat) {
            try await installer.installUpdate(release: releaseWithSHA, targetAppURL: targetApp) { _ in }
        }

        // 4. .sha256 invalid UTF-8 bytes -> invalidChecksumFormat
        MockUpdateURLProtocol.setHandler { request in
            if request.url == dmgURL {
                return .data(statusCode: 200, data: dmgPayload)
            }
            return .data(statusCode: 200, data: Data([0xFF, 0xFE, 0xFD, 0xFC]))
        }
        await assertThrowsUpdateError(.invalidChecksumFormat) {
            try await installer.installUpdate(release: releaseWithSHA, targetAppURL: targetApp) { _ in }
        }

        // 5. .sha256 digest mismatch -> checksumMismatch
        let wrongSHA = String(repeating: "a", count: 64)
        XCTAssertNotEqual(wrongSHA, actualSHA)
        MockUpdateURLProtocol.setHandler { request in
            if request.url == dmgURL {
                return .data(statusCode: 200, data: dmgPayload)
            }
            return .data(statusCode: 200, data: Data("\(wrongSHA)  Lyrift-0.2.0-arm64.dmg\n".utf8))
        }
        await assertThrowsUpdateError(.checksumMismatch(expected: wrongSHA, actual: actualSHA)) {
            try await installer.installUpdate(release: releaseWithSHA, targetAppURL: targetApp) { _ in }
        }
    }

    func testInstallerBlocksUntrustedURLsAndUntrustedRedirects() async throws {
        let session = makeMockSession()
        let installer = UpdateInstaller(session: session)
        let targetApp = try makeDummyInstalledApp()

        let dmgURL = URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-arm64.dmg")!
        let shaURL = URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-arm64.dmg.sha256")!
        let evilURL = URL(string: "https://evil.attacker.invalid/Lyrift.dmg")!

        // Direct untrusted DMG URL
        let evilRelease = makeReleaseInfo(dmgURL: evilURL, shaURL: shaURL)
        await assertThrowsUpdateError(.untrustedDownloadURL(evilURL.absoluteString)) {
            try await installer.installUpdate(release: evilRelease, targetAppURL: targetApp) { _ in }
        }

        // Trusted DMG URL redirecting to untrusted host
        MockUpdateURLProtocol.setHandler { request in
            if request.url == dmgURL {
                return .redirect(to: evilURL)
            }
            return .data(statusCode: 200, data: Data())
        }
        let redirectRelease = makeReleaseInfo(dmgURL: dmgURL, shaURL: shaURL)
        await assertThrowsUpdateError(.untrustedDownloadURL(evilURL.absoluteString)) {
            try await installer.installUpdate(release: redirectRelease, targetAppURL: targetApp) { _ in }
        }
    }

    // MARK: - UpdateInstaller Ed25519 Signature Verification

    func testInstallerEd25519ValidSignaturePassesAndTamperedOrBadSignatureFails() async throws {
        let session = makeMockSession()
        let targetApp = try makeDummyInstalledApp()
        let dmgData = try await makeSignedAppDMGData(bundleIdentifier: UpdateInstaller.expectedBundleIdentifier, signBundle: true)
        let dmgDigest = Data(SHA256.hash(data: dmgData))
        let dmgSHA = sha256Hex(of: dmgData)

        let signingKey = Curve25519.Signing.PrivateKey()
        let publicKeyBase64 = signingKey.publicKey.rawRepresentation.base64EncodedString()
        let validRawSig = try signingKey.signature(for: dmgDigest)
        let validBase64Sig = Data((validRawSig.base64EncodedString() + "\n").utf8)

        let dmgURL = URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-arm64.dmg")!
        let shaURL = URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-arm64.dmg.sha256")!
        let sigURL = URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-arm64.dmg.sig")!
        let release = makeReleaseInfo(dmgURL: dmgURL, shaURL: shaURL, sigURL: sigURL)

        // 1. Valid Base64 Ed25519 signature -> passes full install pipeline
        MockUpdateURLProtocol.setHandler { request in
            switch request.url {
            case dmgURL: return .data(statusCode: 200, data: dmgData)
            case shaURL: return .data(statusCode: 200, data: Data("\(dmgSHA)  Lyrift-0.2.0-arm64.dmg\n".utf8))
            case sigURL: return .data(statusCode: 200, data: validBase64Sig)
            default: return .data(statusCode: 404, data: Data())
            }
        }

        let capturedStaged = LockedBox<URL?>(nil)
        let installer = UpdateInstaller(
            session: session,
            publicKeyBase64: publicKeyBase64,
            swapLauncher: { _, _, staged in
                capturedStaged.set(staged)
            }
        )
        try await installer.installUpdate(release: release, targetAppURL: targetApp) { _ in }

        let stagedURL = try XCTUnwrap(capturedStaged.get())
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagedURL.path))
        try? FileManager.default.removeItem(at: stagedURL)

        // 2. Valid raw 64-byte Ed25519 signature -> also passes
        MockUpdateURLProtocol.setHandler { request in
            switch request.url {
            case dmgURL: return .data(statusCode: 200, data: dmgData)
            case shaURL: return .data(statusCode: 200, data: Data("\(dmgSHA)  Lyrift-0.2.0-arm64.dmg\n".utf8))
            case sigURL: return .data(statusCode: 200, data: validRawSig)
            default: return .data(statusCode: 404, data: Data())
            }
        }
        capturedStaged.set(nil)
        try await installer.installUpdate(release: release, targetAppURL: targetApp) { _ in }
        let stagedRawURL = try XCTUnwrap(capturedStaged.get())
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagedRawURL.path))
        try? FileManager.default.removeItem(at: stagedRawURL)

        // 3. Tampered DMG (even with matching tampered SHA256!) -> fails with invalidSignature
        let tamperedDMG = dmgData + Data([0x42])
        let tamperedSHA = sha256Hex(of: tamperedDMG)
        MockUpdateURLProtocol.setHandler { request in
            switch request.url {
            case dmgURL: return .data(statusCode: 200, data: tamperedDMG)
            case shaURL: return .data(statusCode: 200, data: Data("\(tamperedSHA)  Lyrift-0.2.0-arm64.dmg\n".utf8))
            case sigURL: return .data(statusCode: 200, data: validBase64Sig)
            default: return .data(statusCode: 404, data: Data())
            }
        }
        await assertThrowsUpdateError(.invalidSignature) {
            try await installer.installUpdate(release: release, targetAppURL: targetApp) { _ in }
        }

        // 4. Signature created with a different private key -> fails with invalidSignature
        let wrongKey = Curve25519.Signing.PrivateKey()
        let wrongKeySig = try wrongKey.signature(for: dmgDigest)
        MockUpdateURLProtocol.setHandler { request in
            switch request.url {
            case dmgURL: return .data(statusCode: 200, data: dmgData)
            case shaURL: return .data(statusCode: 200, data: Data("\(dmgSHA)  Lyrift-0.2.0-arm64.dmg\n".utf8))
            case sigURL: return .data(statusCode: 200, data: Data(wrongKeySig.base64EncodedString().utf8))
            default: return .data(statusCode: 404, data: Data())
            }
        }
        await assertThrowsUpdateError(.invalidSignature) {
            try await installer.installUpdate(release: release, targetAppURL: targetApp) { _ in }
        }

        // 5. Missing .sig asset when public key is configured -> fails with missingSignatureAsset
        let releaseNoSig = makeReleaseInfo(dmgURL: dmgURL, shaURL: shaURL, sigURL: nil)
        await assertThrowsUpdateError(.missingSignatureAsset) {
            try await installer.installUpdate(release: releaseNoSig, targetAppURL: targetApp) { _ in }
        }

        // 6. .sig HTTP 500 -> signatureDownloadFailed(500)
        MockUpdateURLProtocol.setHandler { request in
            switch request.url {
            case dmgURL: return .data(statusCode: 200, data: dmgData)
            case shaURL: return .data(statusCode: 200, data: Data("\(dmgSHA)  Lyrift-0.2.0-arm64.dmg\n".utf8))
            case sigURL: return .data(statusCode: 500, data: Data())
            default: return .data(statusCode: 404, data: Data())
            }
        }
        await assertThrowsUpdateError(.signatureDownloadFailed(500)) {
            try await installer.installUpdate(release: release, targetAppURL: targetApp) { _ in }
        }

        // 7. Malformed .sig -> invalidSignatureFormat
        MockUpdateURLProtocol.setHandler { request in
            switch request.url {
            case dmgURL: return .data(statusCode: 200, data: dmgData)
            case shaURL: return .data(statusCode: 200, data: Data("\(dmgSHA)  Lyrift-0.2.0-arm64.dmg\n".utf8))
            case sigURL: return .data(statusCode: 200, data: Data("not-base64-or-64-bytes".utf8))
            default: return .data(statusCode: 404, data: Data())
            }
        }
        await assertThrowsUpdateError(.invalidSignatureFormat) {
            try await installer.installUpdate(release: release, targetAppURL: targetApp) { _ in }
        }

        // 8. Invalid public key -> invalidPublicKey
        let badKeyInstaller = UpdateInstaller(session: session, publicKeyBase64: "not-a-32-byte-key")
        await assertThrowsUpdateError(.invalidPublicKey) {
            try await badKeyInstaller.installUpdate(release: release, targetAppURL: targetApp) { _ in }
        }
    }

    // MARK: - runProcess Pipe Deadlock & Cancellation

    func testRunProcessHandlesOutputOver128KBWithoutDeadlockAndSupportsCancellation() async throws {
        // Produce 200,000 bytes (> 64KB macOS pipe buffer & > 128KB requirement).
        let result = try await UpdateInstaller.runProcess(
            "/usr/bin/awk",
            arguments: ["BEGIN { for (i = 0; i < 20000; i++) printf \"0123456789\" }"]
        )
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.output.count, 200_000)

        // Verify cooperative cancellation terminates the child process promptly.
        let start = Date()
        let task = Task {
            try await UpdateInstaller.runProcess("/bin/sleep", arguments: ["30"])
        }
        try await Task.sleep(nanoseconds: 150_000_000)
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            XCTAssertLessThan(Date().timeIntervalSince(start), 5.0)
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
    }

    // MARK: - Target Validation, Sanitization, Bundle ID & Code Signature

    func testSanitizedDMGFileNameAndAppLocationValidation() throws {
        XCTAssertEqual(UpdateInstaller.sanitizedDMGFileName("../../evil.dmg"), "evil.dmg")
        XCTAssertEqual(UpdateInstaller.sanitizedDMGFileName("/tmp/path/Lyrift-0.2.0.dmg"), "Lyrift-0.2.0.dmg")
        XCTAssertEqual(UpdateInstaller.sanitizedDMGFileName(".."), "Lyrift.dmg")
        XCTAssertEqual(UpdateInstaller.sanitizedDMGFileName("."), "Lyrift.dmg")
        XCTAssertEqual(UpdateInstaller.sanitizedDMGFileName(""), "Lyrift.dmg")
        XCTAssertEqual(UpdateInstaller.sanitizedDMGFileName(nil), "Lyrift.dmg")

        // App Translocation detection
        let translocatedURL = URL(fileURLWithPath: "/private/var/folders/ab/cd/T/AppTranslocation/1234-5678/d/Lyrift.app")
        XCTAssertThrowsError(try UpdateInstaller.validateTargetAppLocation(translocatedURL)) { error in
            guard case UpdateError.appTranslocated = error else {
                return XCTFail("Expected appTranslocated, got \(error)")
            }
        }

        // Non-.app target
        let nonAppURL = makeTempDir().appendingPathComponent("Lyrift")
        XCTAssertThrowsError(try UpdateInstaller.validateTargetAppLocation(nonAppURL)) { error in
            XCTAssertEqual(error as? UpdateError, .notInstalledAsAppBundle)
        }

        // Read-only target .app bundle
        let readOnlyApp = try makeDummyInstalledApp()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyApp.path)
        XCTAssertThrowsError(try UpdateInstaller.validateTargetAppLocation(readOnlyApp)) { error in
            guard case UpdateError.bundleNotWritable = error else {
                return XCTFail("Expected bundleNotWritable, got \(error)")
            }
        }
    }

    func testBundleIdentifierAndCodeSignatureVerification() async throws {
        let installer = UpdateInstaller(session: makeMockSession())

        let validApp = try await makeAppBundle(
            bundleIdentifier: UpdateInstaller.expectedBundleIdentifier,
            signBundle: true
        )
        XCTAssertNoThrow(try installer.verifyBundleIdentifier(at: validApp))
        try await installer.verifyCodeSignature(at: validApp)

        // Wrong CFBundleIdentifier
        let wrongIDApp = try await makeAppBundle(bundleIdentifier: "com.evil.spoof", signBundle: true)
        XCTAssertThrowsError(try installer.verifyBundleIdentifier(at: wrongIDApp)) { error in
            XCTAssertEqual(error as? UpdateError, .bundleIdentifierMismatch("com.evil.spoof"))
        }

        // Missing Info.plist
        let emptyApp = makeTempDir().appendingPathComponent("Broken.app", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyApp, withIntermediateDirectories: true)
        XCTAssertThrowsError(try installer.verifyBundleIdentifier(at: emptyApp)) { error in
            XCTAssertEqual(error as? UpdateError, .bundleIdentifierMismatch("unknown"))
        }

        // Unsigned app fails codesign --verify --deep --strict
        let unsignedApp = try await makeAppBundle(
            bundleIdentifier: UpdateInstaller.expectedBundleIdentifier,
            signBundle: false
        )
        do {
            try await installer.verifyCodeSignature(at: unsignedApp)
            XCTFail("Expected codeSignatureVerificationFailed for unsigned app")
        } catch let error as UpdateError {
            guard case .codeSignatureVerificationFailed = error else {
                return XCTFail("Expected codeSignatureVerificationFailed, got \(error)")
            }
        }

        // Tampered ad-hoc signed app (modified Info.plist after signing) fails strict codesign
        let tamperedApp = try await makeAppBundle(
            bundleIdentifier: UpdateInstaller.expectedBundleIdentifier,
            signBundle: true
        )
        let extraFile = tamperedApp.appendingPathComponent("Contents/Resources/tampered.txt")
        try Data("tampered".utf8).write(to: extraFile)
        do {
            try await installer.verifyCodeSignature(at: tamperedApp)
            XCTFail("Expected codeSignatureVerificationFailed for tampered app")
        } catch let error as UpdateError {
            guard case .codeSignatureVerificationFailed = error else {
                return XCTFail("Expected codeSignatureVerificationFailed, got \(error)")
            }
        }
    }

    // MARK: - Cleanup on Failure & Safe Swap Helper Abort

    func testStagedBundleIsCleanedUpOnFailure() async throws {
        let session = makeMockSession()
        let targetApp = try makeDummyInstalledApp()
        let parentDir = targetApp.deletingLastPathComponent()

        let dmgData = try await makeSignedAppDMGData(
            bundleIdentifier: UpdateInstaller.expectedBundleIdentifier,
            signBundle: true
        )
        let dmgSHA = sha256Hex(of: dmgData)

        let dmgURL = URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-arm64.dmg")!
        let shaURL = URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-arm64.dmg.sha256")!
        MockUpdateURLProtocol.setHandler { request in
            if request.url == dmgURL {
                return .data(statusCode: 200, data: dmgData)
            }
            return .data(statusCode: 200, data: Data("\(dmgSHA)  Lyrift-0.2.0-arm64.dmg\n".utf8))
        }

        let stagedURLBox = LockedBox<URL?>(nil)
        let installer = UpdateInstaller(
            session: session,
            swapLauncher: { _, _, staged in
                XCTAssertTrue(
                    FileManager.default.fileExists(atPath: staged.path),
                    "Staged app bundle should exist before swap helper runs"
                )
                stagedURLBox.set(staged)
                throw UpdateError.installFailed("simulated swap failure")
            }
        )

        let release = makeReleaseInfo(dmgURL: dmgURL, shaURL: shaURL)
        await assertThrowsUpdateError(.installFailed("simulated swap failure")) {
            try await installer.installUpdate(release: release, targetAppURL: targetApp) { _ in }
        }

        let stagedURL = try XCTUnwrap(stagedURLBox.get())
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: stagedURL.path),
            "defer must clean up staged .Lyrift-update-*.app on failure"
        )
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: parentDir.path)
            .filter { $0.hasPrefix(".Lyrift-update-") }
        XCTAssertTrue(leftovers.isEmpty, "No orphan staged bundles should remain: \(leftovers)")
    }

    func testSwapHelperScriptAbortsSafelyWhenOldPIDStillRunning() async throws {
        let dir = makeTempDir()
        let targetApp = dir.appendingPathComponent("Lyrift.app", isDirectory: true)
        let stagedApp = dir.appendingPathComponent(".Lyrift-update-test.app", isDirectory: true)
        let backupApp = dir.appendingPathComponent(".Lyrift-backup-test.app", isDirectory: true)
        let scriptURL = dir.appendingPathComponent("swap-test.sh")

        try FileManager.default.createDirectory(at: targetApp, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: targetApp.appendingPathComponent("marker.txt"))
        try FileManager.default.createDirectory(at: stagedApp, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: stagedApp.appendingPathComponent("marker.txt"))

        // Pass our own live PID with a short wait (2 iterations = ~0.4s) so the process is still running.
        let script = UpdateInstaller.buildSwapHelperScript(
            currentPID: ProcessInfo.processInfo.processIdentifier,
            targetAppURL: targetApp,
            stagedAppURL: stagedApp,
            backupURL: backupApp,
            scriptURL: scriptURL,
            maxWaitIterations: 2
        )
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let result = try await UpdateInstaller.runProcess("/bin/sh", arguments: [scriptURL.path])
        XCTAssertEqual(result.exitCode, 1, "Swap script must abort with exit 1 when old PID is still running")
        XCTAssertEqual(
            try String(contentsOf: targetApp.appendingPathComponent("marker.txt"), encoding: .utf8),
            "original",
            "Target app must remain untouched when old PID is still running"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedApp.path), "Staged bundle should be cleaned up on abort")
        XCTAssertFalse(FileManager.default.fileExists(atPath: scriptURL.path), "Swap script should clean itself up on abort")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupApp.path), "No backup bundle should be created on abort")
    }

    // MARK: - Ephemeral URLSessions

    func testDefaultUpdaterSessionsAreEphemeralWithNoDiskCache() {
        let service = UpdateService()
        let serviceConfig = service.session.configuration
        XCTAssertNil(serviceConfig.urlCache, "UpdateService default session must disable URLCache")
        XCTAssertEqual(serviceConfig.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertTrue(
            serviceConfig.urlCredentialStorage !== URLCredentialStorage.shared,
            "UpdateService default session must use ephemeral credential storage"
        )
        XCTAssertTrue(
            serviceConfig.httpCookieStorage !== HTTPCookieStorage.shared,
            "UpdateService default session must use ephemeral cookie storage"
        )

        let installer = UpdateInstaller()
        let installerConfig = installer.session.configuration
        XCTAssertNil(installerConfig.urlCache, "UpdateInstaller default session must disable URLCache")
        XCTAssertEqual(installerConfig.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertTrue(
            installerConfig.urlCredentialStorage !== URLCredentialStorage.shared,
            "UpdateInstaller default session must use ephemeral credential storage"
        )
        XCTAssertTrue(
            installerConfig.httpCookieStorage !== HTTPCookieStorage.shared,
            "UpdateInstaller default session must use ephemeral cookie storage"
        )
    }

    // MARK: - scripts/ed25519-tool.swift CLI Integration

    func testEd25519ToolCLIGeneratePublicKeySignAndVerifyRoundTrip() async throws {
        let toolURL = repositoryRootURL().appendingPathComponent("scripts/ed25519-tool.swift")
        XCTAssertTrue(FileManager.default.fileExists(atPath: toolURL.path), "Expected tool at \(toolURL.path)")

        let dir = makeTempDir()
        let keyFileURL = dir.appendingPathComponent("release-signing.key")

        // 1. generate: writes 0600 private key file and prints valid Base64 public key.
        let genResult = try await runEd25519Tool(toolURL: toolURL, arguments: ["generate", keyFileURL.path])
        XCTAssertEqual(genResult.exitCode, 0, "generate failed: \(genResult.output)")
        let generatedPublicKey = genResult.output
        XCTAssertNoThrow(try UpdateInstaller.parsePublicKey(base64: generatedPublicKey))

        let attrs = try FileManager.default.attributesOfItem(atPath: keyFileURL.path)
        let posixPermissions = (attrs[.posixPermissions] as? NSNumber)?.uint16Value
        XCTAssertEqual(posixPermissions, 0o600, "Generated private key file must be created with 0600 permissions")

        let originalKeyContent = try String(contentsOf: keyFileURL, encoding: .utf8)
        let trimmedSeedBase64 = originalKeyContent.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawSeed = try XCTUnwrap(Data(base64Encoded: trimmedSeedBase64))
        XCTAssertEqual(rawSeed.count, 32)

        // 2. generate no-clobber: refuses to overwrite an existing file or symlink.
        let clobberResult = try await runEd25519Tool(toolURL: toolURL, arguments: ["generate", keyFileURL.path])
        XCTAssertNotEqual(clobberResult.exitCode, 0, "generate must refuse to overwrite an existing key file")
        XCTAssertEqual(
            try String(contentsOf: keyFileURL, encoding: .utf8),
            originalKeyContent,
            "Refused generate must not modify existing key file"
        )

        let symlinkURL = dir.appendingPathComponent("symlink.key")
        let symlinkTargetURL = dir.appendingPathComponent("nonexistent-target.key")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: symlinkTargetURL)
        let symlinkResult = try await runEd25519Tool(toolURL: toolURL, arguments: ["generate", symlinkURL.path])
        XCTAssertNotEqual(symlinkResult.exitCode, 0, "generate must refuse to follow symlinks (O_NOFOLLOW)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: symlinkTargetURL.path))

        // 3. public-key: derives matching Base64 public key from key file.
        let pubKeyResult = try await runEd25519Tool(
            toolURL: toolURL,
            arguments: ["public-key"],
            extraEnvironment: ["LYRIFT_ED25519_PRIVATE_KEY_FILE": keyFileURL.path]
        )
        XCTAssertEqual(pubKeyResult.exitCode, 0, "public-key failed: \(pubKeyResult.output)")
        XCTAssertEqual(pubKeyResult.output, generatedPublicKey)

        // Prepare sample artifact payload and its raw 32-byte SHA-256 digest.
        let payloadURL = dir.appendingPathComponent("Lyrift-test.dmg")
        let payloadData = Data("lyrift-ed25519-cli-round-trip-payload".utf8)
        try payloadData.write(to: payloadURL)
        let digest = Data(SHA256.hash(data: payloadData))

        // 4a. sign with Base64 seed via LYRIFT_ED25519_PRIVATE_KEY env var.
        let sigBase64URL = dir.appendingPathComponent("payload-base64.sig")
        let signBase64Result = try await runEd25519Tool(
            toolURL: toolURL,
            arguments: ["sign", payloadURL.path, sigBase64URL.path],
            extraEnvironment: ["LYRIFT_ED25519_PRIVATE_KEY": trimmedSeedBase64]
        )
        XCTAssertEqual(signBase64Result.exitCode, 0, "sign (Base64) failed: \(signBase64Result.output)")
        let sigBase64Data = try Data(contentsOf: sigBase64URL)
        XCTAssertNoThrow(
            try UpdateInstaller.verifyEd25519Signature(
                sigBase64Data,
                forSHA256Digest: digest,
                publicKeyBase64: generatedPublicKey
            )
        )

        // 4b. sign with raw 32-byte binary key file via LYRIFT_ED25519_PRIVATE_KEY_FILE.
        let rawKeyFileURL = dir.appendingPathComponent("raw-32byte.key")
        try rawSeed.write(to: rawKeyFileURL)
        let rawPubResult = try await runEd25519Tool(
            toolURL: toolURL,
            arguments: ["public-key"],
            extraEnvironment: ["LYRIFT_ED25519_PRIVATE_KEY_FILE": rawKeyFileURL.path]
        )
        XCTAssertEqual(rawPubResult.exitCode, 0, "public-key (raw) failed: \(rawPubResult.output)")
        XCTAssertEqual(rawPubResult.output, generatedPublicKey)

        let sigRawKeyURL = dir.appendingPathComponent("payload-raw.sig")
        let signRawResult = try await runEd25519Tool(
            toolURL: toolURL,
            arguments: ["sign", payloadURL.path, sigRawKeyURL.path],
            extraEnvironment: ["LYRIFT_ED25519_PRIVATE_KEY_FILE": rawKeyFileURL.path]
        )
        XCTAssertEqual(signRawResult.exitCode, 0, "sign (raw) failed: \(signRawResult.output)")
        let sigRawKeyData = try Data(contentsOf: sigRawKeyURL)
        XCTAssertNoThrow(
            try UpdateInstaller.verifyEd25519Signature(
                sigRawKeyData,
                forSHA256Digest: digest,
                publicKeyBase64: generatedPublicKey
            )
        )

        // 4c. sign with RFC 8410 PKCS#8 PEM via LYRIFT_ED25519_PRIVATE_KEY.
        let pkcs8Prefix = Data([
            0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06,
            0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20
        ])
        let pem = """
        -----BEGIN PRIVATE KEY-----
        \((pkcs8Prefix + rawSeed).base64EncodedString())
        -----END PRIVATE KEY-----
        """
        let pemPubResult = try await runEd25519Tool(
            toolURL: toolURL,
            arguments: ["public-key"],
            extraEnvironment: ["LYRIFT_ED25519_PRIVATE_KEY": pem]
        )
        XCTAssertEqual(pemPubResult.exitCode, 0, "public-key (PEM) failed: \(pemPubResult.output)")
        XCTAssertEqual(pemPubResult.output, generatedPublicKey)

        let sigPEMURL = dir.appendingPathComponent("payload-pem.sig")
        let signPEMResult = try await runEd25519Tool(
            toolURL: toolURL,
            arguments: ["sign", payloadURL.path, sigPEMURL.path],
            extraEnvironment: ["LYRIFT_ED25519_PRIVATE_KEY": pem]
        )
        XCTAssertEqual(signPEMResult.exitCode, 0, "sign (PEM) failed: \(signPEMResult.output)")
        let sigPEMData = try Data(contentsOf: sigPEMURL)
        XCTAssertNoThrow(
            try UpdateInstaller.verifyEd25519Signature(
                sigPEMData,
                forSHA256Digest: digest,
                publicKeyBase64: generatedPublicKey
            )
        )

        // Tampered digest must be rejected by UpdateInstaller.verifyEd25519Signature.
        let tamperedDigest = Data(SHA256.hash(data: payloadData + Data([0x01])))
        XCTAssertThrowsError(
            try UpdateInstaller.verifyEd25519Signature(
                sigPEMData,
                forSHA256Digest: tamperedDigest,
                publicKeyBase64: generatedPublicKey
            )
        ) { error in
            XCTAssertEqual(error as? UpdateError, .invalidSignature)
        }
    }

    // MARK: - Test Fixtures & Helpers

    private func repositoryRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // LyriftCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private func runEd25519Tool(
        toolURL: URL,
        arguments: [String],
        extraEnvironment: [String: String] = [:]
    ) async throws -> (exitCode: Int32, output: String) {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
                process.arguments = [toolURL.path] + arguments
                process.standardInput = FileHandle.nullDevice

                var env = ProcessInfo.processInfo.environment
                env.removeValue(forKey: "LYRIFT_ED25519_PRIVATE_KEY")
                env.removeValue(forKey: "LYRIFT_ED25519_PRIVATE_KEY_FILE")
                for (key, value) in extraEnvironment {
                    env[key] = value
                }
                process.environment = env

                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                try? pipe.fileHandleForWriting.close()
                let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
                try? pipe.fileHandleForReading.close()
                process.waitUntilExit()

                let output = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                continuation.resume(returning: (process.terminationStatus, output))
            }
        }
    }

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockUpdateURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrift-updater-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirectories.append(dir)
        return dir
    }

    private func makeDummyInstalledApp() throws -> URL {
        let dir = makeTempDir()
        let appURL = dir.appendingPathComponent("Lyrift.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        return appURL
    }

    private func makeAppBundle(bundleIdentifier: String, signBundle: Bool) async throws -> URL {
        let dir = makeTempDir()
        let appURL = dir.appendingPathComponent("Lyrift.app", isDirectory: true)
        let macOSDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        let resourcesDir = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)

        // Copy a tiny signed macOS system binary as the executable so codesign seals a real Mach-O.
        let execURL = macOSDir.appendingPathComponent("Lyrift")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: execURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)

        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleExecutable</key>
            <string>Lyrift</string>
            <key>CFBundleIdentifier</key>
            <string>\(bundleIdentifier)</string>
            <key>CFBundleName</key>
            <string>Lyrift</string>
            <key>CFBundlePackageType</key>
            <string>APPL</string>
            <key>CFBundleShortVersionString</key>
            <string>0.2.0</string>
            <key>CFBundleVersion</key>
            <string>2</string>
        </dict>
        </plist>
        """
        try Data(plist.utf8).write(to: appURL.appendingPathComponent("Contents/Info.plist"))

        if signBundle {
            let signResult = try await UpdateInstaller.runProcess(
                "/usr/bin/codesign",
                arguments: ["--force", "--deep", "--sign", "-", "--identifier", bundleIdentifier, appURL.path]
            )
            XCTAssertEqual(signResult.exitCode, 0, "codesign fixture failed: \(signResult.output)")
        } else {
            // Strip any signature copied from /usr/bin/true so the bundle is genuinely unsigned.
            _ = try await UpdateInstaller.runProcess(
                "/usr/bin/codesign",
                arguments: ["--remove-signature", execURL.path]
            )
        }
        return appURL
    }

    private func makeSignedAppDMGData(bundleIdentifier: String, signBundle: Bool) async throws -> Data {
        let appURL = try await makeAppBundle(bundleIdentifier: bundleIdentifier, signBundle: signBundle)
        let stagingDir = makeTempDir()
        try FileManager.default.copyItem(at: appURL, to: stagingDir.appendingPathComponent("Lyrift.app"))

        let dmgURL = makeTempDir().appendingPathComponent("Lyrift-0.2.0-arm64.dmg")
        let createResult = try await UpdateInstaller.runProcess(
            "/usr/bin/hdiutil",
            arguments: [
                "create",
                "-volname", "Lyrift",
                "-srcfolder", stagingDir.path,
                "-ov",
                "-format", "UDZO",
                dmgURL.path
            ]
        )
        XCTAssertEqual(createResult.exitCode, 0, "hdiutil create fixture failed: \(createResult.output)")
        return try Data(contentsOf: dmgURL)
    }

    private func makeReleaseInfo(
        dmgURL: URL?,
        shaURL: URL?,
        sigURL: URL? = nil
    ) -> ReleaseInfo {
        ReleaseInfo(
            tagName: "v0.2.0",
            version: SemanticVersion(major: 0, minor: 2, patch: 0),
            title: "Lyrift 0.2.0",
            notes: "Test release",
            htmlURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/tag/v0.2.0")!,
            dmgDownloadURL: dmgURL,
            dmgFileName: dmgURL?.lastPathComponent,
            sha256DownloadURL: shaURL,
            publishedAt: nil,
            signatureDownloadURL: sigURL
        )
    }

    private func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func assertThrowsUpdateError(
        _ expected: UpdateError,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ operation: () async throws -> Void
    ) async {
        do {
            try await operation()
            XCTFail("Expected UpdateError.\(expected), but no error was thrown", file: file, line: line)
        } catch let error as UpdateError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("Expected UpdateError.\(expected), got \(error)", file: file, line: line)
        }
    }
}

// MARK: - Thread-safe Test Helpers

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Value) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

private enum MockHTTPResponse: Sendable {
    case data(statusCode: Int, data: Data, headers: [String: String] = [:])
    case redirect(to: URL, statusCode: Int = 302)
}

private final class MockUpdateURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> MockHTTPResponse)?

    static func setHandler(_ newHandler: @escaping @Sendable (URLRequest) -> MockHTTPResponse) {
        lock.lock()
        handler = newHandler
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        handler = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lock.lock()
        let currentHandler = Self.handler
        Self.lock.unlock()

        guard let currentHandler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        switch currentHandler(request) {
        case let .data(statusCode, data, headers):
            var allHeaders = headers
            if allHeaders["Content-Length"] == nil {
                allHeaders["Content-Length"] = String(data.count)
            }
            let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: allHeaders
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)

        case let .redirect(destinationURL, statusCode):
            let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": destinationURL.absoluteString]
            )!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: destinationURL), redirectResponse: response)
        }
    }

    override func stopLoading() {}
}
