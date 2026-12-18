import Foundation

/// Version information shared by the updater and network user agents.
public enum LyriftBuildInfo {
    /// Version reported when not running from an app bundle (`swift run`, unit tests).
    /// `BuildInfoTests` keeps it equal to `Resources/Info.plist`, so a release bump cannot forget it.
    public static let fallbackVersion = "0.4.0"

    /// `CFBundleShortVersionString` of `bundle`, or `fallbackVersion` when it is missing or empty.
    public static func version(in bundle: Bundle = .main) -> String {
        let raw = bundle.infoDictionary?["CFBundleShortVersionString"] as? String
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? fallbackVersion : trimmed
    }
}
