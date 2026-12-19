import Foundation

public struct LyricWord: Codable, Equatable, Sendable {
    public let startTime: TimeInterval
    public let duration: TimeInterval
    public let text: String

    public init(startTime: TimeInterval, duration: TimeInterval, text: String) {
        self.startTime = max(0, startTime.isFinite ? startTime : 0)
        self.duration = max(0, duration.isFinite ? duration : 0)
        self.text = text
    }

    public var endTime: TimeInterval {
        startTime + duration
    }

    private enum CodingKeys: String, CodingKey {
        case startTime
        case duration
        case text
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawStart = try container.decode(TimeInterval.self, forKey: .startTime)
        let rawDuration = try container.decode(TimeInterval.self, forKey: .duration)
        let text = try container.decode(String.self, forKey: .text)
        self.init(startTime: rawStart, duration: rawDuration, text: text)
    }
}

public struct LyricLine: Identifiable, Codable, Equatable, Sendable {
    public let time: TimeInterval
    public let text: String
    public let translation: String?
    public let romanization: String?
    public let words: [LyricWord]?

    public var id: String {
        "\(Int((time * 1000).rounded()))_\(text)"
    }

    public init(
        time: TimeInterval,
        text: String,
        translation: String? = nil,
        romanization: String? = nil,
        words: [LyricWord]? = nil
    ) {
        self.time = max(0, time.isFinite ? time : 0)
        self.text = text
        self.translation = translation?.isEmpty == true ? nil : translation
        self.romanization = romanization?.isEmpty == true ? nil : romanization
        self.words = (words?.isEmpty == false) ? words : nil
    }

    private enum CodingKeys: String, CodingKey {
        case time
        case text
        case translation
        case romanization
        case words
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let time = try container.decode(TimeInterval.self, forKey: .time)
        let text = try container.decode(String.self, forKey: .text)
        let translation = try container.decodeIfPresent(String.self, forKey: .translation)
        let romanization = try container.decodeIfPresent(String.self, forKey: .romanization)
        let words = try container.decodeIfPresent([LyricWord].self, forKey: .words)
        self.init(
            time: time,
            text: text,
            translation: translation,
            romanization: romanization,
            words: words
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(time, forKey: .time)
        try container.encode(text, forKey: .text)
        try container.encodeIfPresent(translation, forKey: .translation)
        try container.encodeIfPresent(romanization, forKey: .romanization)
        try container.encodeIfPresent(words, forKey: .words)
    }

    /// Computes piecewise word-level character/span karaoke progress in `[0, 1]` when `words` is non-empty,
    /// falling back smoothly to linear line progress using `lineEndTime` otherwise.
    public func karaokeProgress(at effectiveTime: TimeInterval, lineEndTime: TimeInterval?) -> Double {
        guard effectiveTime.isFinite else { return 0 }

        if let words, !words.isEmpty {
            var totalWeight = 0.0
            for word in words {
                totalWeight += Double(word.text.count)
            }

            if totalWeight > 0 {
                var completedWeight = 0.0
                for index in words.indices {
                    let word = words[index]
                    let weight = Double(word.text.count)
                    guard weight > 0 else { continue }

                    let start = word.startTime
                    let end: TimeInterval
                    if word.duration > 0 {
                        end = start + word.duration
                    } else if index + 1 < words.count, words[index + 1].startTime > start {
                        end = words[index + 1].startTime
                    } else if let lineEndTime, lineEndTime.isFinite, lineEndTime > start {
                        end = lineEndTime
                    } else {
                        end = start
                    }

                    if effectiveTime < start {
                        continue
                    } else if end <= start || effectiveTime >= end {
                        completedWeight += weight
                    } else {
                        let fraction = (effectiveTime - start) / (end - start)
                        completedWeight += weight * min(1.0, max(0.0, fraction))
                    }
                }
                return min(1.0, max(0.0, completedWeight / totalWeight))
            }
        }

        if effectiveTime < time {
            return 0
        }
        guard let lineEndTime, lineEndTime.isFinite, lineEndTime > time else {
            return 1
        }
        let progress = (effectiveTime - time) / (lineEndTime - time)
        return min(1.0, max(0.0, progress))
    }
}

public enum LyricsProviderID: String, Codable, Equatable, Sendable, CaseIterable {
    case lrclib
    case netease
    case kugou
    case local

    public var displayName: String {
        switch self {
        case .lrclib: return L10n.Providers.lrclib
        case .netease: return L10n.Providers.netease
        case .kugou: return L10n.Providers.kugou
        case .local: return L10n.Providers.local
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
    /// Duration of the recording the lyrics were timed against, as reported by the provider.
    /// Lyrics timed against a different edit (longer intro, radio edit) drift by a constant amount.
    public let sourceDuration: TimeInterval?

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
        isUserSelected: Bool = false,
        sourceDuration: TimeInterval? = nil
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
        self.sourceDuration = sourceDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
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
        case sourceDuration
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
        self.sourceDuration = try container.decodeIfPresent(TimeInterval.self, forKey: .sourceDuration)
            .flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    public func markingUserSelected(_ selected: Bool = true) -> LyricsDocument {
        copy(isUserSelected: selected, sourceDuration: sourceDuration)
    }

    /// Returns a copy annotated with the provider-reported duration of the matched recording.
    public func withSourceDuration(_ duration: TimeInterval?) -> LyricsDocument {
        copy(isUserSelected: isUserSelected, sourceDuration: duration)
    }

    /// Absolute difference between the matched recording and `trackDuration`, or `nil` if either is unknown.
    public func durationMismatch(against trackDuration: TimeInterval) -> TimeInterval? {
        guard let sourceDuration, trackDuration > 0 else { return nil }
        return abs(sourceDuration - trackDuration)
    }

    private func copy(isUserSelected: Bool, sourceDuration: TimeInterval?) -> LyricsDocument {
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
            isUserSelected: isUserSelected,
            sourceDuration: sourceDuration
        )
    }

    public var hasTranslation: Bool {
        lines.contains { $0.translation != nil }
    }

    public var hasRomanization: Bool {
        lines.contains { $0.romanization != nil }
    }

    public var hasWordTimings: Bool {
        lines.contains { !($0.words?.isEmpty ?? true) }
    }
}
