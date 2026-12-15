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
    case kugou

    public var displayName: String {
        switch self {
        case .lrclib: return L10n.Providers.lrclib
        case .netease: return L10n.Providers.netease
        case .kugou: return L10n.Providers.kugou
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
    public let isUserSelected: Bool

    public init(
        trackID: String,
        trackName: String,
        artistName: String,
        provider: LyricsProviderID,
        kind: LyricsKind,
        lines: [LyricLine],
        plainText: String? = nil,
        lrcOffset: TimeInterval = 0,
        fetchedAt: Date = Date(),
        isUserSelected: Bool = false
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
        self.isUserSelected = isUserSelected
    }

    private enum CodingKeys: String, CodingKey {
        case trackID
        case trackName
        case artistName
        case provider
        case kind
        case lines
        case plainText
        case lrcOffset
        case fetchedAt
        case isUserSelected
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.trackID = try container.decode(String.self, forKey: .trackID)
        self.trackName = try container.decode(String.self, forKey: .trackName)
        self.artistName = try container.decode(String.self, forKey: .artistName)
        self.provider = try container.decode(LyricsProviderID.self, forKey: .provider)
        self.kind = try container.decode(LyricsKind.self, forKey: .kind)
        self.lines = try container.decode([LyricLine].self, forKey: .lines).sorted { $0.time < $1.time }
        self.plainText = try container.decodeIfPresent(String.self, forKey: .plainText)
        self.lrcOffset = try container.decodeIfPresent(TimeInterval.self, forKey: .lrcOffset) ?? 0
        self.fetchedAt = try container.decode(Date.self, forKey: .fetchedAt)
        self.isUserSelected = try container.decodeIfPresent(Bool.self, forKey: .isUserSelected) ?? false
    }

    public func markingUserSelected(_ selected: Bool = true) -> LyricsDocument {
        LyricsDocument(
            trackID: trackID,
            trackName: trackName,
            artistName: artistName,
            provider: provider,
            kind: kind,
            lines: lines,
            plainText: plainText,
            lrcOffset: lrcOffset,
            fetchedAt: fetchedAt,
            isUserSelected: selected
        )
    }

    public var hasTranslation: Bool {
        lines.contains { $0.translation != nil }
    }
}
