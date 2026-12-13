import Foundation

public struct Track: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let artist: String
    public let album: String
    public let duration: TimeInterval
    public let artworkURL: URL?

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

    /// Safe filename/key identifier for caching and per-track offset lookup.
    public var cacheKey: String {
        let raw = id.isEmpty ? "\(artist.lowercased())::\(name.lowercased())" : id
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }.map(String.init).joined()
    }

    /// Strips noisy suffixes such as "(feat. ...)", "- 2011 Remaster", "(Deluxe Edition)"
    /// to improve fuzzy lyrics search hit rate.
    public var cleanedName: String {
        var result = name
        let patterns = [
            #"\s*[\(\[](?:feat\.?|ft\.?|featuring|with|remaster(?:ed)?|live|acoustic|radio edit|single version|album version|deluxe|bonus track|explicit|clean)[^\)\]]*[\)\]]"#,
            #"\s*-\s*(?:\d{4}\s+)?(?:remaster(?:ed)?|live|acoustic|radio edit|single version|mono|stereo|deluxe|instrumental).*$"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Extracts primary artist before common collaboration separators.
    public var primaryArtist: String {
        let separators = [",", " feat.", " ft.", " & ", " x ", " / "]
        var current = artist
        for sep in separators {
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
