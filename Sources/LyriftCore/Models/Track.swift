import CryptoKit
import Foundation

public struct Track: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let artist: String
    public let album: String
    public let duration: TimeInterval
    public let artworkURL: URL?

    private static let bracketNoiseRegex = try! NSRegularExpression(
        pattern: #"\s*[\(\[（【]\s*(?:\d{4}\s*(?:-\s*)?)?(?:(?:feat|ft)(?:\.|\b)|featuring\b|with\b|remaster(?:ed)?\b|live\b|acoustic\b|radio\s+edit\b|single\s+version\b|album\s+version\b|deluxe\b|bonus\s+track\b|explicit\b|clean\b|tv\s+size\b|original\s+(?:motion\s+picture\s+)?soundtrack\b|from\b)[^\)\]）】]*[\)\]）】]"#,
        options: [.caseInsensitive]
    )

    private static let dashNoiseRegex = try! NSRegularExpression(
        pattern: #"\s+[-–]\s+(?:\d{4}\s+)?(?:remaster(?:ed)?\b|live\b|acoustic\b|radio\s+edit\b|single\s+version\b|album\s+version\b|mono\b|stereo\b|deluxe\b|instrumental\b|tv\s+size\b|original\s+(?:motion\s+picture\s+)?soundtrack\b|from\b).*$"#,
        options: [.caseInsensitive]
    )

    private static let primaryArtistSeparators = [
        ",",
        ";",
        " feat.",
        " feat ",
        " ft.",
        " ft ",
        " featuring ",
        " x ",
        " / "
    ]

    public init(
        id: String,
        name: String,
        artist: String,
        album: String = "",
        duration: TimeInterval = 0,
        artworkURL: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.artist = artist
        self.album = album
        self.duration = duration
        self.artworkURL = artworkURL
    }

    public var displayTitle: String {
        if artist.isEmpty {
            return name
        }
        return "\(artist) — \(name)"
    }

    /// Returns `false` for non-music Spotify items such as advertisements and podcast episodes.
    public var isMusicTrack: Bool {
        let lowercasedID = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowercasedID.hasPrefix("spotify:ad:") || lowercasedID.hasPrefix("spotify:episode:") {
            return false
        }
        return true
    }

    /// Legacy safe filename/key identifier kept for backward-compatible offset and cache migration.
    public var cacheKey: String {
        let raw = id.isEmpty ? "\(artist.lowercased())::\(name.lowercased())" : id
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }.map(String.init).joined()
    }

    /// Fixed-length SHA-256 hex digest of the canonical track identifier.
    /// Case-insensitive-APFS-safe (preserves base62 Spotify URI casing) and always 64 ASCII bytes.
    public var diskCacheKey: String {
        let canonical = id.isEmpty ? "\(artist.lowercased())::\(name.lowercased())" : id
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Strips noisy suffixes such as "(feat. ...)", "- 2011 Remaster", "(TV Size)",
    /// "(Original Soundtrack)", "(From ...)", and full-width bracket variants to improve fuzzy lyrics search hit rate.
    public var cleanedName: String {
        var result = name
        for regex in [Self.bracketNoiseRegex, Self.dashNoiseRegex] {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? name.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
    }

    /// Extracts primary artist before common collaboration separators while preserving band/duo names containing " & ".
    public var primaryArtist: String {
        var current = artist
        for sep in Self.primaryArtistSeparators {
            if let range = current.range(of: sep, options: .caseInsensitive) {
                let prefix = String(current[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !prefix.isEmpty {
                    current = prefix
                }
            }
        }
        return current.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
