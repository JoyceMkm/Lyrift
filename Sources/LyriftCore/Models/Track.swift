import CryptoKit
import Foundation

public struct Track: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let artist: String
    public let album: String
    public let duration: TimeInterval

    private static let bracketNoiseRegex = try! NSRegularExpression(
        pattern: #"\s*[\(\[（【]\s*(?:\d{4}\s*(?:-\s*)?)?(?:(?:feat|ft)(?:\.|\b)|featuring\b|with\b|remaster(?:ed)?\b|live\b|acoustic\b|radio\s+edit\b|single\s+version\b|album\s+version\b|deluxe\b|bonus\s+track\b|explicit\b|clean\b|tv\s+size\b|original\s+(?:motion\s+picture\s+)?soundtrack\b|from\b)[^\)\]）】]*[\)\]）】]"#,
        options: [.caseInsensitive]
    )

    private static let dashNoiseRegex = try! NSRegularExpression(
        pattern: #"\s+[-–]\s+(?:\d{4}\s+)?(?:remaster(?:ed)?\b|live\b|acoustic\b|radio\s+edit\b|single\s+version\b|album\s+version\b|mono\b|stereo\b|deluxe\b|instrumental\b|tv\s+size\b|original\s+(?:motion\s+picture\s+)?soundtrack\b|from\b).*$"#,
        options: [.caseInsensitive]
    )

    private static let trailingBracketSubtitleRegex = try! NSRegularExpression(
        pattern: #"\s*[\(\[（【][^\)\]）】]*[\)\]）】]\s*$"#
    )

    private static let dashSubtitleSeparatorRegex = try! NSRegularExpression(
        pattern: #"\s+[-–—]\s+"#
    )

    private static let traditionalToSimplified = StringTransform("Traditional-Simplified")

    private static let cacheKeyAllowedCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))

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
        duration: TimeInterval = 0
    ) {
        self.id = id
        self.name = name
        self.artist = artist
        self.album = album
        self.duration = duration
    }

    public var displayTitle: String {
        if artist.isEmpty {
            return name
        }
        return "\(artist) — \(name)"
    }

    /// Returns `false` for non-music Spotify items such as advertisements and podcast episodes.
    public var isMusicTrack: Bool {
        !isAdvertisement && !isPodcastEpisode
    }

    /// `true` for Spotify advertisement items (`spotify:ad:` URIs, case-insensitive).
    public var isAdvertisement: Bool {
        normalizedID.hasPrefix("spotify:ad:")
    }

    /// `true` for Spotify podcast episodes (`spotify:episode:` URIs, case-insensitive).
    public var isPodcastEpisode: Bool {
        normalizedID.hasPrefix("spotify:episode:")
    }

    private var normalizedID: String {
        id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Legacy safe filename/key identifier kept for backward-compatible offset and cache migration.
    public var cacheKey: String {
        let raw = id.isEmpty ? "\(artist.lowercased())::\(name.lowercased())" : id
        return raw.unicodeScalars.map { Self.cacheKeyAllowedCharacters.contains($0) ? Character($0) : "_" }.map(String.init).joined()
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

    /// Strips general trailing parenthetical/bracketed subtitles (including full-width brackets)
    /// and trailing " - <subtitle>" / " – <subtitle>" segments, ONLY when a base title of at least
    /// 2 non-whitespace characters remains.
    public var strippedSubtitleName: String {
        var current = cleanedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return "" }

        while true {
            var changed = false

            let fullRange = NSRange(current.startIndex..., in: current)
            if let match = Self.trailingBracketSubtitleRegex.firstMatch(in: current, range: fullRange),
               let swiftRange = Range(match.range, in: current)
            {
                let candidate = String(current[..<swiftRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if Self.hasSufficientBaseTitle(candidate) {
                    current = candidate
                    changed = true
                }
            }

            if !changed {
                let dashRange = NSRange(current.startIndex..., in: current)
                let matches = Self.dashSubtitleSeparatorRegex.matches(in: current, range: dashRange)
                if let lastMatch = matches.last,
                   let swiftRange = Range(lastMatch.range, in: current)
                {
                    let candidate = String(current[..<swiftRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if Self.hasSufficientBaseTitle(candidate) {
                        current = candidate
                        changed = true
                    }
                }
            }

            if !changed {
                break
            }
        }

        return current
    }

    /// Ordered, deduplicated, non-empty search title variants derived from `[cleanedName, strippedSubtitleName]`
    /// plus their `Traditional-Simplified` transformed forms when different.
    public var searchTitleVariants: [String] {
        var rawBases: [String] = []
        let cleaned = cleanedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = strippedSubtitleName.trimmingCharacters(in: .whitespacesAndNewlines)

        if !cleaned.isEmpty { rawBases.append(cleaned) }
        if !stripped.isEmpty { rawBases.append(stripped) }

        var candidates = rawBases
        for base in rawBases {
            guard !base.utf8.allSatisfy({ $0 < 0x80 }) else { continue }
            if let simplified = base.applyingTransform(Self.traditionalToSimplified, reverse: false)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !simplified.isEmpty,
               simplified != base
            {
                candidates.append(simplified)
            }
        }

        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(candidates.count)
        for item in candidates where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    private static func hasSufficientBaseTitle(_ candidate: String) -> Bool {
        var nonWhitespaceCount = 0
        for character in candidate where !character.isWhitespace {
            nonWhitespaceCount += 1
            if nonWhitespaceCount >= 2 {
                return true
            }
        }
        return false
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
