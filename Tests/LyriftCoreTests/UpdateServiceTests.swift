import Foundation
import XCTest
@testable import LyriftCore

final class UpdateServiceTests: XCTestCase {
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
        XCTAssertNil(SemanticVersion(parsing: "not-a-version"))
    }

    func testConvertReleaseSelectsArm64DMGAndMatchingSHA256() throws {
        let dto = GitHubReleaseDTO(
            tagName: "v0.2.0",
            name: "Lyrift 0.2.0",
            body: "- Added auto-updater",
            htmlURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/tag/v0.2.0")!,
            assets: [
                GitHubAssetDTO(
                    name: "Lyrift-0.2.0-x86_64.dmg",
                    browserDownloadURL: URL(string: "https://example.com/Lyrift-0.2.0-x86_64.dmg")!
                ),
                GitHubAssetDTO(
                    name: "Lyrift-0.2.0-arm64.dmg",
                    browserDownloadURL: URL(string: "https://example.com/Lyrift-0.2.0-arm64.dmg")!
                ),
                GitHubAssetDTO(
                    name: "Lyrift-0.2.0-arm64.dmg.sha256",
                    browserDownloadURL: URL(string: "https://example.com/Lyrift-0.2.0-arm64.dmg.sha256")!
                )
            ]
        )

        let release = try UpdateService.convertRelease(dto)
        XCTAssertEqual(release.version, SemanticVersion(major: 0, minor: 2, patch: 0))
        XCTAssertEqual(release.dmgFileName, "Lyrift-0.2.0-arm64.dmg")
        XCTAssertEqual(release.dmgDownloadURL?.lastPathComponent, "Lyrift-0.2.0-arm64.dmg")
        XCTAssertEqual(release.sha256DownloadURL?.lastPathComponent, "Lyrift-0.2.0-arm64.dmg.sha256")
    }

    func testParsesValidSHA256Output() {
        let valid = "466ec46b3eed57a2889e0d99f4630d9650e07c3b900740fdddcb2f9b27953353  Lyrift-0.1.0-arm64.dmg\n"
        XCTAssertEqual(
            UpdateService.parseSHA256(from: valid),
            "466ec46b3eed57a2889e0d99f4630d9650e07c3b900740fdddcb2f9b27953353"
        )
        XCTAssertNil(UpdateService.parseSHA256(from: "too-short"))
    }
}
