import Foundation

public struct LyricLine: Identifiable, Codable, Equatable, Sendable {
    public let time: TimeInterval
    public let text: String
    public let translation: String?

    public var id: String {
        "\(Int((time * 1000).rounded()))_\(text)"
    }

    public init(time: TimeInterval, text: String, translation: String? = nil) {
        self.time = max(0, time)
        self.text = text
        self.translation = translation?.isEmpty == true ? nil : translation
    }
}

public enum LyricsProviderID: String, Codable, Equatable, Sendable, CaseIterable {
    case lrclib
    case netease
    case local

    public var displayName: String {
        switch self {
        case .lrclib: return "LRCLIB"
        case .netease: return "网易云音乐"
        case .local: return "本地歌词"
        }
    }
}

public enum LyricsKind: String, Codable, Equatable, Sendable {
    case synced
    case plain
    case instrumental
}

public struct LyricsDocument: Codable, Equatable, Sendable {
    public let trackID: String
    public let trackName: String
    public let artistName: String
    public let provider: LyricsProviderID
    public let kind: LyricsKind
    public let lines: [LyricLine]
    public let plainText: String?
    /// Embedded `[offset:ms]` tag converted to seconds.
    /// Positive values cause lyrics to appear earlier (equivalent to adding offset to lookup position).
    public let lrcOffset: TimeInterval
    public let fetchedAt: Date

    public init(
        trackID: String,
        trackName: String,
        artistName: String,
        provider: LyricsProviderID,
        kind: LyricsKind,
        lines: [LyricLine],
        plainText: String? = nil,
        lrcOffset: TimeInterval = 0,
        fetchedAt: Date = Date()
    ) {
        self.trackID = trackID
        self.trackName = trackName
        self.artistName = artistName
        self.provider = provider
        self.kind = kind
        self.lines = lines.sorted { $0.time < $1.time }
        self.plainText = plainText
        self.lrcOffset = lrcOffset
        self.fetchedAt = fetchedAt
    }

    public var hasTranslation: Bool {
        lines.contains { $0.translation != nil }
    }
}
