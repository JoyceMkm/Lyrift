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

    public static func normalize(_ input: String) -> String {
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

        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        let stripped = folded.unicodeScalars.map { allowed.contains($0) ? Character($0) : " " }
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
        let a = normalize(lhs)
        let b = normalize(rhs)
        if a.isEmpty || b.isEmpty { return 0 }
        if a == b { return 1.0 }

        if min(a.count, b.count) >= 2 && (a.contains(b) || b.contains(a)) {
            let ratio = Double(min(a.count, b.count)) / Double(max(a.count, b.count))
            return 0.72 + 0.23 * ratio
        }

        let tokensA = Set(a.split(separator: " ").map(String.init))
        let tokensB = Set(b.split(separator: " ").map(String.init))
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
        let trackTitles = deduplicatedNonEmpty([track.name, track.cleanedName, track.strippedSubtitleName])
        let candidateTitles = deduplicatedNonEmpty([candidateTitle] + candidateTitleAliases)

        var titleScore: Double = 0
        for trackTitle in trackTitles {
            for candidate in candidateTitles {
                titleScore = max(titleScore, textSimilarity(trackTitle, candidate))
                if titleScore >= 1.0 { break }
            }
            if titleScore >= 1.0 { break }
        }

        let trackArtists = deduplicatedNonEmpty([track.artist, track.primaryArtist])
        let candidateArtists = deduplicatedNonEmpty([candidateArtist] + candidateArtistAliases)

        var artistScore: Double = 0
        for trackArtist in trackArtists {
            let trackIsCJK = containsCJK(trackArtist)
            for candidate in candidateArtists {
                artistScore = max(artistScore, textSimilarity(trackArtist, candidate))
                if trackIsCJK != containsCJK(candidate) {
                    artistScore = max(artistScore, romanizedArtistSimilarity(trackArtist, candidate))
                }
                if artistScore >= 1.0 { break }
            }
            if artistScore >= 1.0 { break }
        }

        // Require at least modest title overlap so unrelated songs never match.
        guard titleScore >= 0.35 else { return 0 }

        // Prevent false-positive same-title different-artist matches unless title and duration
        // match tightly (preserving cross-script aliases with 3-5s master silence differences).
        let hasTrackArtist = trackArtists.contains { !normalize($0).isEmpty }
        let hasCandidateArtist = candidateArtists.contains { !normalize($0).isEmpty }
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

        let combined = [candidateTitle, candidateArtist]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        var querySim = max(
            textSimilarity(query, candidateTitle),
            textSimilarity(query, combined)
        )
        for alias in candidateTitleAliases {
            querySim = max(querySim, textSimilarity(query, alias))
        }
        for alias in candidateArtistAliases {
            querySim = max(querySim, textSimilarity(query, alias) * 0.85)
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
        let charsA = Array(a)
        let charsB = Array(b)
        guard charsA.count >= 2, charsB.count >= 2 else { return 0 }

        var countsA: [String: Int] = [:]
        countsA.reserveCapacity(charsA.count - 1)
        for i in 0..<(charsA.count - 1) {
            let bigram = String([charsA[i], charsA[i + 1]])
            countsA[bigram, default: 0] += 1
        }

        var intersection = 0
        for i in 0..<(charsB.count - 1) {
            let bigram = String([charsB[i], charsB[i + 1]])
            if let remaining = countsA[bigram], remaining > 0 {
                intersection += 1
                countsA[bigram] = remaining - 1
            }
        }

        let totalBigrams = (charsA.count - 1) + (charsB.count - 1)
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

    public init(status: LyricsFetchStatus) {
        self.status = status
    }

    /// Backward-compatible initializer.
    public init(document: LyricsDocument?, fromCache: Bool) {
        if let document {
            self.status = .found(document, fromCache: fromCache)
        } else {
            self.status = .notFound
        }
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
    private let softDeadlineNanoseconds: UInt64
    private let hardDeadlineNanoseconds: UInt64

    public init(
        providers: [any LyricsProvider] = [LRCLIBProvider(), NetEaseProvider(), KugouProvider()],
        cache: LyricsCache = LyricsCache(),
        softDeadline: TimeInterval = LyricsService.defaultSoftDeadline,
        hardDeadline: TimeInterval = LyricsService.defaultHardDeadline
    ) {
        var map: [LyricsProviderID: any LyricsProvider] = [:]
        for provider in providers {
            map[provider.id] = provider
        }
        self.providers = map
        self.cache = cache
        self.softDeadlineNanoseconds = UInt64(max(0, softDeadline) * 1_000_000_000)
        self.hardDeadlineNanoseconds = UInt64(max(softDeadline, hardDeadline) * 1_000_000_000)
    }

    private struct RankedDocument {
        let orderIndex: Int
        let document: LyricsDocument
    }

    private enum FetchEvent: Sendable {
        case provider(index: Int, id: LyricsProviderID, outcome: Result<LyricsDocument?, Error>)
        case softDeadline
        case hardDeadline
    }

    public func fetchLyrics(
        for track: Track,
        preference: ProviderPreference,
        forceRefresh: Bool = false
    ) async -> LyricsFetchResult {
        // Short-circuit advertisements and podcast episodes without hitting cache or network.
        guard track.isMusicTrack else {
            return LyricsFetchResult(status: .notFound)
        }

        // A manual choice always wins, including over a forced refresh (e.g. after clearing the cache).
        if let selected = await cache.loadUserSelection(for: track) {
            return LyricsFetchResult(status: .found(selected, fromCache: true))
        }

        if !forceRefresh {
            if let cached = await cache.loadLyrics(for: track, preference: preference) {
                if cached.isUserSelected {
                    // Migrate choices made before selections had their own store.
                    await cache.saveUserSelection(cached, for: track)
                }
                return LyricsFetchResult(status: .found(cached, fromCache: true))
            }
            if await cache.isNegativelyCached(for: track, preference: preference) {
                return LyricsFetchResult(status: .notFound)
            }
        }

        let ordered: [(index: Int, id: LyricsProviderID, provider: any LyricsProvider)] =
            preference.providerOrder.enumerated().compactMap { index, id in
                providers[id].map { (index, id, $0) }
            }
        var successes: [RankedDocument] = []
        var notFoundCount = 0
        var failures: [(orderIndex: Int, error: Error)] = []
        var pending = Set(ordered.map(\.index))
        var softDeadlinePassed = false
        let softDeadline = softDeadlineNanoseconds
        let hardDeadline = hardDeadlineNanoseconds

        await withTaskGroup(of: FetchEvent.self) { group in
            for entry in ordered {
                group.addTask {
                    do {
                        let document = try await entry.provider.fetchLyrics(for: track)
                        return .provider(index: entry.index, id: entry.id, outcome: .success(document))
                    } catch {
                        return .provider(index: entry.index, id: entry.id, outcome: .failure(error))
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: softDeadline)
                return .softDeadline
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: hardDeadline)
                return .hardDeadline
            }

            eventLoop: for await event in group {
                switch event {
                case let .provider(index, _, outcome):
                    pending.remove(index)
                    switch outcome {
                    case .success(let document?):
                        successes.append(RankedDocument(orderIndex: index, document: document))
                    case .success(nil):
                        notFoundCount += 1
                    case .failure(let error):
                        failures.append((index, error))
                    }
                case .softDeadline:
                    softDeadlinePassed = true
                case .hardDeadline:
                    for entry in ordered where pending.contains(entry.index) {
                        failures.append((entry.index, LyricsProviderError.timedOut(provider: entry.id)))
                    }
                    pending.removeAll()
                }

                if pending.isEmpty {
                    break eventLoop
                }
                if let best = Self.best(of: successes, for: track), best.document.kind == .synced {
                    // Nothing still pending can outrank a duration-matched synced result from an earlier provider.
                    let isUnbeatable = Self.durationTier(best.document, for: track) == 0
                        && pending.allSatisfy { $0 > best.orderIndex }
                    if isUnbeatable || softDeadlinePassed {
                        break eventLoop
                    }
                }
            }
            group.cancelAll()
        }

        if let best = Self.best(of: successes, for: track) {
            await cache.saveLyrics(best.document, for: track)
            return LyricsFetchResult(status: .found(best.document, fromCache: false))
        }

        let orderedFailures = failures.sorted { $0.orderIndex < $1.orderIndex }
        let hasTransientFailure = orderedFailures.contains { LyricsProviderError.isTransient($0.error) }
        if orderedFailures.isEmpty || (notFoundCount > 0 && !hasTransientFailure) {
            // A provider that keeps rejecting requests (e.g. anti-bot API errors) must not turn every
            // lookup into a "failed" state that is retried forever; the others already said "not found".
            for failure in orderedFailures {
                Self.logger.notice("Lyrics provider rejected lookup: \(failure.error.localizedDescription, privacy: .public)")
            }
            await cache.recordNotFound(for: track, preference: preference)
            return LyricsFetchResult(status: .notFound)
        }

        // Never negatively cache transient network/server errors.
        let description = orderedFailures.map(\.error.localizedDescription).joined(separator: "; ")
        return LyricsFetchResult(status: .failed(description))
    }

    private static func best(of successes: [RankedDocument], for track: Track) -> RankedDocument? {
        successes.min { lhs, rhs in
            let lhsRank = (kindPriority(lhs.document.kind), durationTier(lhs.document, for: track), lhs.orderIndex)
            let rhsRank = (kindPriority(rhs.document.kind), durationTier(rhs.document, for: track), rhs.orderIndex)
            return lhsRank < rhsRank
        }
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

        let orderedIDs = preference.providerOrder
        var providerResults: [(orderIndex: Int, candidates: [LyricsSearchCandidate])] = []
        var failures: [(orderIndex: Int, message: String)] = []

        await withTaskGroup(of: (Int, Result<[LyricsSearchCandidate], Error>).self) { group in
            for (index, providerID) in orderedIDs.enumerated() {
                guard let provider = providers[providerID] else { continue }
                group.addTask {
                    do {
                        let results = try await provider.searchCandidates(query: trimmedQuery, for: track)
                        return (index, .success(results))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }

            for await (index, outcome) in group {
                switch outcome {
                case let .success(items):
                    if !items.isEmpty {
                        providerResults.append((index, items))
                    }
                case let .failure(error):
                    failures.append((index, error.localizedDescription))
                }
            }
        }

        if !providerResults.isEmpty {
            let maxTotal = 15
            let perProviderCap = providerResults.count <= 1
                ? maxTotal
                : max(6, maxTotal / providerResults.count)

            var seenIDs: Set<String> = []
            var combined: [(orderIndex: Int, candidate: LyricsSearchCandidate)] = []

            for entry in providerResults.sorted(by: { $0.orderIndex < $1.orderIndex }) {
                let sortedProviderCandidates = entry.candidates.sorted { lhs, rhs in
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

        if !failures.isEmpty {
            let message = failures
                .sorted { $0.orderIndex < $1.orderIndex }
                .map(\.message)
                .joined(separator: "; ")
            return ([], message)
        }

        return ([], nil)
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
