import Foundation
import OSLog

public enum LyricsCandidatePayload: Equatable, Sendable {
    case lrclib(LRCLIBRecord)
    case netease(songID: Int)
    case kugou(id: String, accesskey: String)
}

public struct LyricsSearchCandidate: Identifiable, Equatable, Sendable {
    public let id: String
    public let provider: LyricsProviderID
    public let title: String
    public let artist: String
    public let album: String?
    public let duration: TimeInterval?
    public let hasSyncedLyrics: Bool?
    public let score: Double
    public let payload: LyricsCandidatePayload

    public init(
        id: String,
        provider: LyricsProviderID,
        title: String,
        artist: String,
        album: String? = nil,
        duration: TimeInterval? = nil,
        hasSyncedLyrics: Bool? = nil,
        score: Double = 0,
        payload: LyricsCandidatePayload
    ) {
        self.id = id
        self.provider = provider
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.hasSyncedLyrics = hasSyncedLyrics
        self.score = score
        self.payload = payload
    }

    public var isInstrumental: Bool {
        if case let .lrclib(record) = payload {
            return record.instrumental == true
        }
        return false
    }
}

public protocol LyricsProvider: Sendable {
    var id: LyricsProviderID { get }
    func fetchLyrics(for track: Track) async throws -> LyricsDocument?
    func searchCandidates(query: String, for track: Track) async throws -> [LyricsSearchCandidate]
    func fetchCandidate(_ candidate: LyricsSearchCandidate, for track: Track) async throws -> LyricsDocument?
}

public extension LyricsProvider {
    func searchCandidates(query: String, for track: Track) async throws -> [LyricsSearchCandidate] {
        []
    }

    func fetchCandidate(_ candidate: LyricsSearchCandidate, for track: Track) async throws -> LyricsDocument? {
        nil
    }
}

public enum LyricsProviderError: Error, LocalizedError, Equatable, Sendable {
    case httpError(provider: LyricsProviderID, statusCode: Int)
    case apiError(provider: LyricsProviderID, code: Int, message: String?)
    case invalidResponse(provider: LyricsProviderID)
    case timedOut(provider: LyricsProviderID)

    /// Whether retrying later (or after the network returns) may succeed. API-level rejections and
    /// malformed responses are treated as permanent so they can be negatively cached.
    public static func isTransient(_ error: Error) -> Bool {
        switch error {
        case is URLError:
            return true
        case let providerError as LyricsProviderError:
            switch providerError {
            case .httpError, .timedOut:
                return true
            case .apiError, .invalidResponse:
                return false
            }
        case is DecodingError:
            return false
        default:
            return true
        }
    }

    public var errorDescription: String? {
        switch self {
        case let .httpError(provider, statusCode):
            return L10n.Errors.providerHTTPError(provider: provider.displayName, statusCode: statusCode)
        case let .apiError(provider, code, message):
            return L10n.Errors.providerAPIError(provider: provider.displayName, code: code, message: message)
        case let .invalidResponse(provider):
            return L10n.Errors.providerInvalidResponse(provider: provider.displayName)
        case let .timedOut(provider):
            return L10n.Errors.providerTimedOut(provider: provider.displayName)
        }
    }
}

/// Shared ephemeral URLSession factory used by lyrics providers so no on-disk `Cache.db` is created.
public enum LyricsURLSessionFactory {
    public static func makeEphemeralSession(
        requestTimeout: TimeInterval = 8,
        resourceTimeout: TimeInterval = 12
    ) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        config.urlCache = nil
        return URLSession(configuration: config)
    }

    public static let shared: URLSession = makeEphemeralSession()
}

/// Shared fuzzy matching utility used by lyrics providers to score search candidates
/// by track title, artist, duration proximity, and synced-lyrics availability.
public enum LyricsMatcher {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let traditionalToSimplified = StringTransform("Traditional-Simplified")
    private static let allowedNormalizedScalars = CharacterSet.alphanumerics.union(.whitespaces)

    public static func normalize(_ input: String) -> String {
        guard !input.isEmpty else { return "" }

        // Fast ASCII path: skips ICU Traditional-Simplified transform, POSIX folding, and CharacterSet lookups.
        if input.utf8.allSatisfy({ $0 < 0x80 }) {
            var bytes: [UInt8] = []
            bytes.reserveCapacity(input.utf8.count)
            var pendingSpace = false

            for byte in input.utf8 {
                // Strip ASCII apostrophe and backtick so "don't" -> "dont".
                if byte == 0x27 || byte == 0x60 {
                    continue
                }
                let lower: UInt8
                if byte >= 0x41 && byte <= 0x5A {
                    lower = byte &+ 32
                } else {
                    lower = byte
                }
                let isAlnum = (lower >= 0x61 && lower <= 0x7A) || (lower >= 0x30 && lower <= 0x39)
                if isAlnum {
                    if pendingSpace && !bytes.isEmpty {
                        bytes.append(0x20)
                    }
                    pendingSpace = false
                    bytes.append(lower)
                } else {
                    pendingSpace = true
                }
            }
            return String(decoding: bytes, as: UTF8.self)
        }

        // 1. Normalize Traditional Chinese to Simplified Chinese for cross-script CJK matching.
        let simplified = input.applyingTransform(traditionalToSimplified, reverse: false) ?? input

        // 2. Strip apostrophes before punctuation replacement so "don't" -> "dont".
        let withoutApostrophes = simplified
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
            .replacingOccurrences(of: "\u{2018}", with: "")
            .replacingOccurrences(of: "`", with: "")

        // 3. Deterministic POSIX case/diacritic/width folding.
        let folded = withoutApostrophes.folding(
            options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
            locale: posixLocale
        )

        let stripped = folded.unicodeScalars.map { allowedNormalizedScalars.contains($0) ? Character($0) : " " }
        let collapsed = String(stripped)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Transliterates CJK and other non-Latin scripts into lowercase ASCII Latin tokens
    /// (with script-boundary separation so mixed Hanzi+Kana names stay tokenized cleanly).
    public static func romanize(_ input: String) -> String {
        let separated = separateScriptBoundaries(input)
        let latin = separated.applyingTransform(.toLatin, reverse: false) ?? separated
        let stripped = latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
        return normalize(stripped)
    }

    /// Computes a `[0, 1]` similarity score between two normalized strings, combining
    /// token Jaccard similarity with character bigram Dice similarity for CJK and spaceless strings.
    public static func textSimilarity(_ lhs: String, _ rhs: String) -> Double {
        normalizedTextSimilarity(normalize(lhs), normalize(rhs))
    }

    private static func normalizedTextSimilarity(_ a: String, _ b: String) -> Double {
        if a.isEmpty || b.isEmpty { return 0 }
        if a == b { return 1.0 }

        if min(a.count, b.count) >= 2 && (a.contains(b) || b.contains(a)) {
            let ratio = Double(min(a.count, b.count)) / Double(max(a.count, b.count))
            return 0.72 + 0.23 * ratio
        }

        let tokensA = Set(a.split(separator: " "))
        let tokensB = Set(b.split(separator: " "))
        let jaccard: Double
        if !tokensA.isEmpty && !tokensB.isEmpty {
            let intersection = tokensA.intersection(tokensB).count
            let union = tokensA.union(tokensB).count
            jaccard = union > 0 ? Double(intersection) / Double(union) : 0
        } else {
            jaccard = 0
        }

        if containsCJK(a) || containsCJK(b) || !a.contains(" ") || !b.contains(" ") {
            let compactA = a.replacingOccurrences(of: " ", with: "")
            let compactB = b.replacingOccurrences(of: " ", with: "")
            let dice = bigramDiceSimilarity(compactA, compactB)
            return max(jaccard, dice)
        }

        return jaccard
    }

    /// Overall score for a lyrics search candidate. Scores below `0.45` should generally be rejected.
    public static func scoreCandidate(
        track: Track,
        candidateTitle: String,
        candidateArtist: String,
        candidateDuration: TimeInterval?,
        hasSyncedLyrics: Bool,
        candidateTitleAliases: [String] = [],
        candidateArtistAliases: [String] = []
    ) -> Double {
        let trackTitles = deduplicatedNonEmpty([track.name, track.cleanedName, track.strippedSubtitleName].map(normalize))
        let candidateTitles = deduplicatedNonEmpty(([candidateTitle] + candidateTitleAliases).map(normalize))

        var titleScore: Double = 0
        for trackTitle in trackTitles {
            for candidate in candidateTitles {
                titleScore = max(titleScore, normalizedTextSimilarity(trackTitle, candidate))
                if titleScore >= 1.0 { break }
            }
            if titleScore >= 1.0 { break }
        }

        let trackArtistsRaw = deduplicatedNonEmpty([track.artist, track.primaryArtist])
        let candidateArtistsRaw = deduplicatedNonEmpty([candidateArtist] + candidateArtistAliases)
        let trackArtists = trackArtistsRaw.map { (raw: $0, normalized: normalize($0), isCJK: containsCJK($0)) }
        let candidateArtists = candidateArtistsRaw.map { (raw: $0, normalized: normalize($0), isCJK: containsCJK($0)) }

        var artistScore: Double = 0
        for trackArtist in trackArtists {
            for candidate in candidateArtists {
                artistScore = max(artistScore, normalizedTextSimilarity(trackArtist.normalized, candidate.normalized))
                if trackArtist.isCJK != candidate.isCJK {
                    artistScore = max(artistScore, romanizedArtistSimilarity(trackArtist.raw, candidate.raw))
                }
                if artistScore >= 1.0 { break }
            }
            if artistScore >= 1.0 { break }
        }

        // Require at least modest title overlap so unrelated songs never match.
        guard titleScore >= 0.35 else { return 0 }

        // Prevent false-positive same-title different-artist matches unless title and duration
        // match tightly (preserving cross-script aliases with 3-5s master silence differences).
        let hasTrackArtist = trackArtists.contains { !$0.normalized.isEmpty }
        let hasCandidateArtist = candidateArtists.contains { !$0.normalized.isEmpty }
        if hasTrackArtist && hasCandidateArtist && artistScore < 0.25 {
            let hasTightDurationMatch: Bool
            if let candidateDuration, candidateDuration > 0, track.duration > 0 {
                hasTightDurationMatch = abs(candidateDuration - track.duration) <= 5.5
            } else {
                hasTightDurationMatch = false
            }
            guard titleScore >= 0.85 && hasTightDurationMatch else {
                return 0
            }
        }

        var score = titleScore * 0.55 + artistScore * 0.30

        if let candidateDuration, candidateDuration > 0, track.duration > 0 {
            let delta = abs(candidateDuration - track.duration)
            if delta <= 2.5 {
                score += 0.20
            } else if delta <= 6.0 {
                score += 0.12
            } else if delta <= 12.0 {
                score += 0.04
            } else if delta <= 25.0 {
                let fraction = (delta - 12.0) / 13.0
                score -= (0.05 + 0.15 * fraction)
            } else {
                score -= 0.35
            }
        }

        if hasSyncedLyrics {
            score += 0.15
        }

        return max(0, score)
    }

    /// Scores a manual-search candidate against the playing track, falling back to relevance
    /// against the user-entered query when the user searches for an alternate title or artist.
    public static func scoreManualCandidate(
        query: String,
        track: Track,
        candidateTitle: String,
        candidateArtist: String,
        candidateDuration: TimeInterval?,
        hasSyncedLyrics: Bool,
        candidateTitleAliases: [String] = [],
        candidateArtistAliases: [String] = []
    ) -> Double {
        let trackScore = scoreCandidate(
            track: track,
            candidateTitle: candidateTitle,
            candidateArtist: candidateArtist,
            candidateDuration: candidateDuration,
            hasSyncedLyrics: hasSyncedLyrics,
            candidateTitleAliases: candidateTitleAliases,
            candidateArtistAliases: candidateArtistAliases
        )
        if trackScore > 0 {
            return trackScore
        }

        let normalizedQuery = normalize(query)
        let combined = [candidateTitle, candidateArtist]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        var querySim = max(
            normalizedTextSimilarity(normalizedQuery, normalize(candidateTitle)),
            normalizedTextSimilarity(normalizedQuery, normalize(combined))
        )
        for alias in candidateTitleAliases {
            querySim = max(querySim, normalizedTextSimilarity(normalizedQuery, normalize(alias)))
        }
        for alias in candidateArtistAliases {
            querySim = max(querySim, normalizedTextSimilarity(normalizedQuery, normalize(alias)) * 0.85)
        }

        var score = querySim * 0.40
        if let candidateDuration, candidateDuration > 0, track.duration > 0 {
            let delta = abs(candidateDuration - track.duration)
            if delta <= 5.5 {
                score += 0.08
            } else if delta <= 12.0 {
                score += 0.03
            }
        }
        if hasSyncedLyrics {
            score += 0.05
        }
        return max(0, score)
    }

    private static func deduplicatedNonEmpty(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(values.count)
        for value in values {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private static func romanizedArtistSimilarity(_ lhs: String, _ rhs: String) -> Double {
        let a = romanize(lhs)
        let b = romanize(rhs)
        guard !a.isEmpty, !b.isEmpty else { return 0 }

        if a == b { return 1.0 }

        let compactA = a.replacingOccurrences(of: " ", with: "")
        let compactB = b.replacingOccurrences(of: " ", with: "")
        if compactA == compactB { return 1.0 }

        var best: Double = 0
        if min(compactA.count, compactB.count) >= 4
            && (compactA.contains(compactB) || compactB.contains(compactA))
        {
            let ratio = Double(min(compactA.count, compactB.count)) / Double(max(compactA.count, compactB.count))
            best = max(best, 0.72 + 0.23 * ratio)
        }

        let tokensA = a.split(separator: " ").map(String.init)
        let tokensB = b.split(separator: " ").map(String.init)
        best = max(
            best,
            matchedSpanCoverage(
                sourceTokens: tokensA,
                targetTokens: tokensB,
                sourceCompactLength: compactA.count,
                targetCompactLength: compactB.count
            )
        )
        best = max(
            best,
            matchedSpanCoverage(
                sourceTokens: tokensB,
                targetTokens: tokensA,
                sourceCompactLength: compactB.count,
                targetCompactLength: compactA.count
            )
        )

        return best
    }

    private static func matchedSpanCoverage(
        sourceTokens: [String],
        targetTokens: [String],
        sourceCompactLength: Int,
        targetCompactLength: Int
    ) -> Double {
        guard !sourceTokens.isEmpty, !targetTokens.isEmpty else { return 0 }

        var usedTarget = Array(repeating: false, count: targetTokens.count)
        var matchedChars = 0
        var longestSpan = 0
        var matchedTokenCount = 0

        for token in sourceTokens {
            guard !token.isEmpty else { continue }
            var foundRange: Range<Int>?

            outer: for start in 0..<targetTokens.count where !usedTarget[start] {
                var joined = ""
                for end in start..<targetTokens.count {
                    if usedTarget[end] { break }
                    joined += targetTokens[end]
                    if joined == token {
                        foundRange = start..<(end + 1)
                        break outer
                    }
                    if joined.count >= token.count || !token.hasPrefix(joined) {
                        break
                    }
                }
            }

            if let range = foundRange {
                for idx in range {
                    usedTarget[idx] = true
                }
                matchedChars += token.count
                longestSpan = max(longestSpan, token.count)
                matchedTokenCount += 1
            }
        }

        guard matchedChars > 0 else { return 0 }

        if matchedTokenCount == sourceTokens.count
            && sourceCompactLength >= 4
            && matchedChars == targetCompactLength
        {
            return 0.95
        }

        if longestSpan >= 4 {
            let shorterLength = min(sourceCompactLength, targetCompactLength)
            guard shorterLength > 0 else { return 0 }
            let charRatio = Double(matchedChars) / Double(shorterLength)
            if charRatio >= 0.35 {
                return min(0.85, 0.35 + 0.55 * charRatio)
            }
        }

        return 0
    }

    private static func separateScriptBoundaries(_ input: String) -> String {
        var result = ""
        result.reserveCapacity(input.count + 4)
        var previousGroup = 0
        for scalar in input.unicodeScalars {
            let currentGroup = scriptGroup(for: scalar)
            if previousGroup != 0 && currentGroup != 0 && previousGroup != currentGroup {
                result.append(" ")
            }
            result.unicodeScalars.append(scalar)
            previousGroup = currentGroup
        }
        return result
    }

    private static func scriptGroup(for scalar: UnicodeScalar) -> Int {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2EBEF:
            return 1 // Han
        case 0x3040...0x309F, 0x30A0...0x30FF:
            return 2 // Kana
        case 0x1100...0x11FF, 0xAC00...0xD7AF:
            return 3 // Hangul
        case 0x0041...0x005A, 0x0061...0x007A, 0x00C0...0x024F:
            return 4 // Latin
        default:
            return 0
        }
    }

    private static func containsCJK(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3400...0x4DBF,
                 0x4E00...0x9FFF,
                 0xF900...0xFAFF,
                 0x20000...0x2EBEF,
                 0x3040...0x309F,
                 0x30A0...0x30FF,
                 0x1100...0x11FF,
                 0xAC00...0xD7AF:
                return true
            default:
                continue
            }
        }
        return false
    }

    private static func bigramDiceSimilarity(_ a: String, _ b: String) -> Double {
        if a.isEmpty || b.isEmpty { return 0 }
        if a == b { return 1.0 }
        let scalarsA = Array(a.unicodeScalars)
        let scalarsB = Array(b.unicodeScalars)
        guard scalarsA.count >= 2, scalarsB.count >= 2 else { return 0 }

        var countsA: [UInt64: Int] = [:]
        countsA.reserveCapacity(scalarsA.count - 1)
        for i in 0..<(scalarsA.count - 1) {
            let bigram = (UInt64(scalarsA[i].value) << 32) | UInt64(scalarsA[i + 1].value)
            countsA[bigram, default: 0] += 1
        }

        var intersection = 0
        for i in 0..<(scalarsB.count - 1) {
            let bigram = (UInt64(scalarsB[i].value) << 32) | UInt64(scalarsB[i + 1].value)
            if let remaining = countsA[bigram], remaining > 0 {
                intersection += 1
                countsA[bigram] = remaining - 1
            }
        }

        let totalBigrams = (scalarsA.count - 1) + (scalarsB.count - 1)
        return totalBigrams > 0 ? (2.0 * Double(intersection)) / Double(totalBigrams) : 0
    }
}

public enum LyricsFetchStatus: Equatable, Sendable {
    case found(LyricsDocument, fromCache: Bool)
    case notFound
    case failed(String)
}

public struct LyricsFetchResult: Equatable, Sendable {
    public let status: LyricsFetchStatus
    /// The providers could not be reached, so `status` carries cached lyrics that a lookup may still improve on.
    public let isOfflineFallback: Bool

    public var document: LyricsDocument? {
        if case let .found(doc, _) = status {
            return doc
        }
        return nil
    }

    public var fromCache: Bool {
        if case let .found(_, fromCache) = status {
            return fromCache
        }
        return false
    }

    public var errorMessage: String? {
        if case let .failed(message) = status {
            return message
        }
        return nil
    }

    public init(status: LyricsFetchStatus, isOfflineFallback: Bool = false) {
        self.status = status
        self.isOfflineFallback = isOfflineFallback
    }

    /// Backward-compatible initializer.
    public init(document: LyricsDocument?, fromCache: Bool) {
        self.init(status: document.map { .found($0, fromCache: fromCache) } ?? .notFound)
    }
}

/// Coordinates caching and concurrent multi-provider lyrics lookup.
public actor LyricsService {
    /// After this long, the best synced result already received is returned instead of waiting
    /// for slower providers.
    public static let defaultSoftDeadline: TimeInterval = 5
    /// After this long, providers that have not answered are abandoned and reported as timed out.
    public static let defaultHardDeadline: TimeInterval = 15
    /// Lyrics timed against a recording within this many seconds of the playing track count as the same edit.
    public static let durationMatchTolerance: TimeInterval = 3

    private static let logger = Logger(subsystem: "com.lyrift.app", category: "LyricsService")

    private let providers: [LyricsProviderID: any LyricsProvider]
    private let cache: LyricsCache
    private let localLyricsDirectory: URL
    private let softDeadlineNanoseconds: UInt64
    private let hardDeadlineNanoseconds: UInt64

    public init(
        providers: [any LyricsProvider] = [LRCLIBProvider(), NetEaseProvider(), KugouProvider()],
        cache: LyricsCache = LyricsCache(),
        localLyricsDirectory: URL? = nil,
        softDeadline: TimeInterval = LyricsService.defaultSoftDeadline,
        hardDeadline: TimeInterval = LyricsService.defaultHardDeadline
    ) {
        var map: [LyricsProviderID: any LyricsProvider] = [:]
        for provider in providers {
            map[provider.id] = provider
        }
        self.providers = map
        self.cache = cache
        self.localLyricsDirectory = localLyricsDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("Lyrift", isDirectory: true)
                .appendingPathComponent("LocalLyrics", isDirectory: true)
        self.softDeadlineNanoseconds = UInt64(max(0, softDeadline) * 1_000_000_000)
        self.hardDeadlineNanoseconds = UInt64(max(softDeadline, hardDeadline) * 1_000_000_000)
    }

    private struct RankedDocument {
        let orderIndex: Int
        let document: LyricsDocument
    }

    private enum ProviderEvent<Output: Sendable>: Sendable {
        case answer(index: Int, Result<Output, Error>)
        case softDeadline
        case hardDeadline
    }

    private struct ProviderAnswers<Output: Sendable> {
        var successes: [(orderIndex: Int, output: Output)] = []
        var failures: [(orderIndex: Int, error: Error)] = []
        var pending: Set<Int>
        var softDeadlinePassed = false

        var orderedFailures: [(orderIndex: Int, error: Error)] {
            failures.sorted { $0.orderIndex < $1.orderIndex }
        }

        /// Providers that may still have something to offer: abandoned, timed out or unreachable.
        var unanswered: Set<Int> {
            pending.union(failures.filter { LyricsProviderError.isTransient($0.error) }.map(\.orderIndex))
        }

        /// Providers that did not say whether they have lyrics, including those that rejected the request.
        var unsettled: Set<Int> {
            pending.union(failures.map(\.orderIndex))
        }
    }

    /// Asks all providers at once and collects answers until `isSatisfied`, every provider has answered, or the
    /// hard deadline passes. Order indices are positions in `order`.
    private func askProviders<Output: Sendable>(
        in order: [LyricsProviderID],
        _ request: @escaping @Sendable (any LyricsProvider) async throws -> Output,
        until isSatisfied: (ProviderAnswers<Output>) -> Bool
    ) async -> ProviderAnswers<Output> {
        let asked = order.enumerated().compactMap { index, id in
            providers[id].map { (index: index, id: id, provider: $0) }
        }
        var answers = ProviderAnswers<Output>(pending: Set(asked.map(\.index)))
        let softDeadline = softDeadlineNanoseconds
        let hardDeadline = hardDeadlineNanoseconds

        await withTaskGroup(of: ProviderEvent<Output>?.self) { group in
            for (index, _, provider) in asked {
                group.addTask {
                    do {
                        return .answer(index: index, .success(try await request(provider)))
                    } catch {
                        return .answer(index: index, .failure(error))
                    }
                }
            }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: softDeadline)
                } catch {
                    return nil
                }
                guard !Task.isCancelled else { return nil }
                return .softDeadline
            }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: hardDeadline)
                } catch {
                    return nil
                }
                guard !Task.isCancelled else { return nil }
                return .hardDeadline
            }

            for await event in group {
                guard let event else { continue }
                switch event {
                case let .answer(index, .success(output)):
                    answers.pending.remove(index)
                    answers.successes.append((index, output))
                case let .answer(index, .failure(error)):
                    answers.pending.remove(index)
                    answers.failures.append((index, error))
                case .softDeadline:
                    answers.softDeadlinePassed = true
                case .hardDeadline:
                    for entry in asked where answers.pending.contains(entry.index) {
                        answers.failures.append((entry.index, LyricsProviderError.timedOut(provider: entry.id)))
                    }
                    answers.pending.removeAll()
                }
                if answers.pending.isEmpty || isSatisfied(answers) {
                    break
                }
            }
            group.cancelAll()
        }
        return answers
    }

    /// - Parameter showMeanwhile: Receives cached lyrics worth showing while the providers are asked for better ones.
    public func fetchLyrics(
        for track: Track,
        preference: ProviderPreference,
        forceRefresh: Bool = false,
        showMeanwhile: (@Sendable (LyricsDocument) async -> Void)? = nil
    ) async -> LyricsFetchResult {
        // Short-circuit advertisements and podcast episodes without hitting cache or network.
        guard track.isMusicTrack else {
            return LyricsFetchResult(status: .notFound)
        }

        // A manual choice always wins, including over a forced refresh (e.g. after clearing the cache).
        if let selected = await cache.loadUserSelection(for: track) {
            return LyricsFetchResult(status: .found(selected, fromCache: true))
        }

        // Check user's local `.lrc` directory before hitting cache or network.
        if !forceRefresh, let localDoc = loadDiscoveredLocalLyrics(for: track) {
            return LyricsFetchResult(status: .found(localDoc, fromCache: true))
        }

        if !forceRefresh, let cached = await cache.loadLyrics(for: track, preference: preference) {
            if cached.isUserSelected {
                // Migrate choices made before selections had their own store.
                await cache.saveUserSelection(cached, for: track)
            }
            return LyricsFetchResult(status: .found(cached, fromCache: true))
        }

        // Cached lyrics that do not settle this lookup but may still beat what it finds.
        let cached = await cache.loadFallbackLyrics(for: track, preference: preference)
        // A forced refresh has to report its own outcome instead of quietly showing the old lyrics.
        let fallback = forceRefresh ? nil : cached
        if !forceRefresh, await cache.isNegativelyCached(for: track, preference: preference) {
            return LyricsFetchResult(document: fallback, fromCache: true)
        }
        if let fallback {
            await showMeanwhile?(fallback)
        }

        let order = preference.providerOrder
        let answers = await askProviders(in: order) { provider in
            try await provider.fetchLyrics(for: track)
        } until: { answers in
            guard let best = Self.best(of: Self.rankedDocuments(in: answers), for: track),
                  best.document.kind == .synced
            else {
                return false
            }
            return answers.softDeadlinePassed || Self.isUnbeatable(best, by: answers.pending, for: track)
        }

        let unsettled = answers.unsettled
        if let bestFound = Self.best(of: Self.rankedDocuments(in: answers), for: track) {
            var best = bestFound
            if let cached, let cachedIndex = order.firstIndex(of: cached.provider), unsettled.contains(cachedIndex) {
                // The provider of the cached lyrics did not take them back, so only better ones may replace them.
                let rankedCached = RankedDocument(orderIndex: cachedIndex, document: cached)
                best = Self.best(of: [bestFound, rankedCached], for: track) ?? bestFound
            }

            let canImprove = !Self.isUnbeatable(best, by: unsettled, for: track)
            // Skipping the track cancels the lookup, which says nothing about the providers still pending. One that
            // was cut off mid-search may even report the plain text it had so far as its answer.
            let isAbandoned = Task.isCancelled && (canImprove || best.document.kind != .synced)
            if !isAbandoned {
                let isDifferentEdit = best.document.kind == .synced && Self.durationTier(best.document, for: track) == 2
                let isWorthRechecking = isDifferentEdit
                    || best.document.kind == .instrumental
                    || !LyricsCache.isCacheCompatible(best.document, with: preference)
                await cache.saveLyrics(
                    best.document,
                    for: track,
                    resolvedPreference: preference,
                    isConclusive: !(canImprove && isWorthRechecking)
                )
            }
            return LyricsFetchResult(status: .found(best.document, fromCache: best.document != bestFound.document))
        }

        let unanswered = answers.unanswered
        if let fallback {
            if unanswered.isEmpty {
                await cache.recordNotFound(for: track, preference: preference)
            }
            return LyricsFetchResult(
                status: .found(fallback, fromCache: true),
                isOfflineFallback: !unanswered.isEmpty
            )
        }

        let failures = answers.orderedFailures
        if failures.isEmpty || (!answers.successes.isEmpty && unanswered.isEmpty) {
            // A provider that keeps rejecting requests (e.g. anti-bot API errors) must not turn every
            // lookup into a "failed" state that is retried forever; the others already said "not found".
            for failure in failures {
                Self.logger.notice("Lyrics provider rejected lookup: \(failure.error.localizedDescription, privacy: .public)")
            }
            await cache.recordNotFound(for: track, preference: preference)
            return LyricsFetchResult(status: .notFound)
        }

        // Never negatively cache transient network/server errors.
        let description = failures.map(\.error.localizedDescription).joined(separator: "; ")
        return LyricsFetchResult(status: .failed(description))
    }

    private static func rankedDocuments(in answers: ProviderAnswers<LyricsDocument?>) -> [RankedDocument] {
        answers.successes.compactMap { success in
            success.output.map { RankedDocument(orderIndex: success.orderIndex, document: $0) }
        }
    }

    private static func best(of successes: [RankedDocument], for track: Track) -> RankedDocument? {
        successes.min { lhs, rhs in
            let lhsRank = (kindPriority(lhs.document.kind), durationTier(lhs.document, for: track), lhs.orderIndex)
            let rhsRank = (kindPriority(rhs.document.kind), durationTier(rhs.document, for: track), rhs.orderIndex)
            return lhsRank < rhsRank
        }
    }

    /// Whether no provider in `others` can still outrank `best`: there is none left, or `best` is synced, timed
    /// against the same recording and from an earlier provider.
    private static func isUnbeatable(_ best: RankedDocument, by others: Set<Int>, for track: Track) -> Bool {
        if others.isEmpty {
            return true
        }
        return best.document.kind == .synced
            && durationTier(best.document, for: track) == 0
            && others.allSatisfy { $0 > best.orderIndex }
    }

    /// `0`: timed against the same recording; `1`: unknown; `2`: a different edit of the song.
    static func durationTier(_ document: LyricsDocument, for track: Track) -> Int {
        guard let mismatch = document.durationMismatch(against: track.duration) else { return 1 }
        return mismatch <= durationMatchTolerance ? 0 : 2
    }

    public func searchCandidates(
        query: String,
        for track: Track,
        preference: ProviderPreference
    ) async -> (candidates: [LyricsSearchCandidate], errorMessage: String?) {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            return ([], nil)
        }

        let answers = await askProviders(in: preference.providerOrder) { provider in
            try await provider.searchCandidates(query: trimmedQuery, for: track)
        } until: { answers in
            answers.softDeadlinePassed && answers.successes.contains { !$0.output.isEmpty }
        }
        let providerResults = answers.successes.filter { !$0.output.isEmpty }

        if !providerResults.isEmpty {
            let maxTotal = 15
            let perProviderCap = providerResults.count <= 1
                ? maxTotal
                : max(6, maxTotal / providerResults.count)

            var seenIDs: Set<String> = []
            var combined: [(orderIndex: Int, candidate: LyricsSearchCandidate)] = []

            for entry in providerResults.sorted(by: { $0.orderIndex < $1.orderIndex }) {
                let sortedProviderCandidates = entry.output.sorted { lhs, rhs in
                    let lhsRank = Self.syncedCandidatePriority(lhs.hasSyncedLyrics)
                    let rhsRank = Self.syncedCandidatePriority(rhs.hasSyncedLyrics)
                    if lhsRank != rhsRank {
                        return lhsRank < rhsRank
                    }
                    return lhs.score > rhs.score
                }
                var added = 0
                for candidate in sortedProviderCandidates {
                    guard seenIDs.insert(candidate.id).inserted else { continue }
                    combined.append((entry.orderIndex, candidate))
                    added += 1
                    if added >= perProviderCap { break }
                }
            }

            let ranked = combined.sorted { lhs, rhs in
                let lhsRank = Self.syncedCandidatePriority(lhs.candidate.hasSyncedLyrics)
                let rhsRank = Self.syncedCandidatePriority(rhs.candidate.hasSyncedLyrics)
                if lhsRank != rhsRank {
                    return lhsRank < rhsRank
                }
                if lhs.candidate.score != rhs.candidate.score {
                    return lhs.candidate.score > rhs.candidate.score
                }
                return lhs.orderIndex < rhs.orderIndex
            }
            return (Array(ranked.prefix(maxTotal).map(\.candidate)), nil)
        }

        guard !answers.failures.isEmpty else {
            return ([], nil)
        }
        return ([], answers.orderedFailures.map(\.error.localizedDescription).joined(separator: "; "))
    }

    public func selectCandidate(
        _ candidate: LyricsSearchCandidate,
        for track: Track
    ) async throws -> LyricsDocument {
        var resolved: LyricsDocument?
        if let provider = providers[candidate.provider] {
            resolved = try await provider.fetchCandidate(candidate, for: track)
        }
        if resolved == nil, case let .lrclib(record) = candidate.payload {
            resolved = LRCLIBProvider.convertRecord(record, for: track)
        }
        guard let document = resolved else {
            throw LyricsProviderError.invalidResponse(provider: candidate.provider)
        }

        let userSelected = document.markingUserSelected(true)
        await cache.saveUserSelection(userSelected, for: track)
        return userSelected
    }

    /// Forgets a manual lyrics choice so the next lookup matches automatically again.
    public func clearUserSelection(for track: Track) async {
        await cache.removeUserSelection(for: track)
        let importedURL = localLyricsDirectory.appendingPathComponent("\(track.diskCacheKey).lrc", isDirectory: false)
        if FileManager.default.fileExists(atPath: importedURL.path) {
            try? FileManager.default.removeItem(at: importedURL)
        }
    }

    /// Imports raw `.lrc` (or plain) lyrics for `track`, pinning them as a user-selected `.local` document
    /// in both the selections store and `localLyricsDirectory/{diskCacheKey}.lrc`.
    public func importLocalLRC(_ rawLRC: String, for track: Track) async throws -> LyricsDocument {
        let cleaned = rawLRC.replacingOccurrences(of: "\u{FEFF}", with: "")
        guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LyricsProviderError.invalidResponse(provider: .local)
        }

        let document = Self.buildLocalDocument(from: cleaned, for: track, isUserSelected: true)
        await cache.saveUserSelection(document, for: track)

        let fm = FileManager.default
        try fm.createDirectory(at: localLyricsDirectory, withIntermediateDirectories: true)
        let targetURL = localLyricsDirectory.appendingPathComponent("\(track.diskCacheKey).lrc", isDirectory: false)
        try Data(cleaned.utf8).write(to: targetURL, options: .atomic)
        return document
    }

    /// Exports `document` as clean standard `.lrc` text.
    public nonisolated func exportLRC(_ document: LyricsDocument) -> String {
        LRCParser.serialize(document)
    }

    private func loadDiscoveredLocalLyrics(for track: Track) -> LyricsDocument? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: localLyricsDirectory.path) else { return nil }

        let baseDirPath = localLyricsDirectory.standardizedFileURL.path
        let basePrefix = baseDirPath.hasSuffix("/") ? baseDirPath : baseDirPath + "/"

        var candidates: [String] = ["\(track.diskCacheKey).lrc"]
        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryArtist = track.primaryArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedName = track.cleanedName.trimmingCharacters(in: .whitespacesAndNewlines)

        func appendCandidate(stem rawStem: String) {
            let safe = Self.sanitizeLocalFilenameStem(rawStem)
            guard !safe.isEmpty else { return }
            let fileName = "\(safe).lrc"
            if !candidates.contains(fileName) {
                candidates.append(fileName)
            }
        }

        if !artist.isEmpty && !name.isEmpty {
            appendCandidate(stem: "\(artist) - \(name)")
        }
        if !primaryArtist.isEmpty && !cleanedName.isEmpty {
            appendCandidate(stem: "\(primaryArtist) - \(cleanedName)")
        }
        if !name.isEmpty {
            appendCandidate(stem: name)
        }
        if !cleanedName.isEmpty {
            appendCandidate(stem: cleanedName)
        }

        for fileName in candidates {
            let fileURL = localLyricsDirectory.appendingPathComponent(fileName, isDirectory: false)
            guard fileURL.standardizedFileURL.path.hasPrefix(basePrefix) else { continue }
            guard fm.fileExists(atPath: fileURL.path) else { continue }
            guard let data = try? Data(contentsOf: fileURL) else { continue }
            let rawText = LRCParser.decodeText(from: data).replacingOccurrences(of: "\u{FEFF}", with: "")
            guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            return Self.buildLocalDocument(from: rawText, for: track, isUserSelected: false)
        }

        return nil
    }

    private static func buildLocalDocument(
        from rawText: String,
        for track: Track,
        isUserSelected: Bool
    ) -> LyricsDocument {
        if LRCParser.isPureInstrumentalPlaceholder(rawText) {
            return LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .local,
                kind: .instrumental,
                lines: [],
                isUserSelected: isUserSelected
            )
        }

        let parsed = LRCParser.parse(rawText)
        if !parsed.lines.isEmpty {
            return LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .local,
                kind: .synced,
                lines: parsed.lines,
                plainText: rawText,
                lrcOffset: parsed.offset,
                isUserSelected: isUserSelected
            )
        }

        return LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .local,
            kind: .plain,
            lines: [],
            plainText: rawText,
            isUserSelected: isUserSelected
        )
    }

    private static let illegalFilenameCharacters = CharacterSet(charactersIn: "/:\\*?\"<>|\u{0000}\r\n")

    private static func sanitizeLocalFilenameStem(_ raw: String) -> String {
        let replaced = raw.unicodeScalars.map { illegalFilenameCharacters.contains($0) ? "_" : Character($0) }
        var stem = String(replaced).trimmingCharacters(in: .whitespacesAndNewlines)
        while stem.hasPrefix(".") {
            stem.removeFirst()
        }
        return stem.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func loadUserOffset(for track: Track) async -> TimeInterval {
        await cache.loadOffset(for: track)
    }

    public func saveUserOffset(_ offset: TimeInterval, for track: Track) async {
        await cache.saveOffset(offset, for: track)
    }

    public func clearCache() async {
        await cache.clearLyricsCache()
    }

    public func cachedTrackCount() async -> Int {
        await cache.cachedTrackCount()
    }

    private static func kindPriority(_ kind: LyricsKind) -> Int {
        switch kind {
        case .synced: return 0
        case .instrumental: return 1
        case .plain: return 2
        }
    }

    private static func syncedCandidatePriority(_ hasSynced: Bool?) -> Int {
        switch hasSynced {
        case .some(true): return 0
        case .none: return 1
        case .some(false): return 2
        }
    }
}
