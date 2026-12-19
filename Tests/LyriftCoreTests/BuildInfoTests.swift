import Foundation
import XCTest
@testable import LyriftCore

final class BuildInfoTests: XCTestCase {
    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // LyriftCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent()
    }

    func testFallbackVersionMatchesInfoPlist() throws {
        let plistURL = repositoryRoot.appendingPathComponent("Resources/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(
            LyriftBuildInfo.fallbackVersion,
            plist["CFBundleShortVersionString"] as? String,
            "Bump LyriftBuildInfo.fallbackVersion together with Resources/Info.plist"
        )
        XCTAssertNotNil(SemanticVersion(parsing: LyriftBuildInfo.fallbackVersion))
    }

    func testEntitlementsAllowAppleEventsUnderHardenedRuntime() throws {
        let url = repositoryRoot.appendingPathComponent("Resources/Lyrift.entitlements")
        let data = try Data(contentsOf: url)
        let entitlements = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(entitlements["com.apple.security.automation.apple-events"] as? Bool, true)
    }

    func testUpdatePublicKeyIsReadFromInfoDictionary() {
        XCTAssertNil(UpdateInstaller.publicKey(fromInfoDictionary: nil))
        XCTAssertNil(UpdateInstaller.publicKey(fromInfoDictionary: [UpdateInstaller.publicKeyInfoPlistKey: "  "]))
        XCTAssertEqual(
            UpdateInstaller.publicKey(fromInfoDictionary: [UpdateInstaller.publicKeyInfoPlistKey: " abc= \n"]),
            "abc="
        )
    }
}
