import Foundation

public protocol LyricsProvider: Sendable {
    var id: LyricsProviderID { get }
    func fetchLyrics(for track: Track) async throws -> LyricsDocument?
}

public enum LyricsProviderError: Error, LocalizedError, Equatable, Sendable {
    case httpError(provider: LyricsProviderID, statusCode: Int)
    case apiError(provider: LyricsProviderID, code: Int, message: String?)
    case invalidResponse(provider: LyricsProviderID)

    public var errorDescription: String? {
        switch self {
        case let .httpError(provider, statusCode):
            return "\(provider.displayName) HTTP \(statusCode)"
        case let .apiError(provider, code, message):
            if let message, !message.isEmpty {
                return "\(provider.displayName) API 错误 (\(code)): \(message)"
            }
            return "\(provider.displayName) API 错误 (\(code))"
        case let .invalidResponse(provider):
            return "\(provider.displayName) 返回了无效响应"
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
        hasSyncedLyrics: Bool
    ) -> Double {
        let rawTitleScore = textSimilarity(track.name, candidateTitle)
        let cleanTitleScore = textSimilarity(track.cleanedName, candidateTitle)
        let titleScore = max(rawTitleScore, cleanTitleScore)

        let rawArtistScore = textSimilarity(track.artist, candidateArtist)
        let primaryArtistScore = textSimilarity(track.primaryArtist, candidateArtist)
        let artistScore = max(rawArtistScore, primaryArtistScore)

        // Require at least modest title overlap so unrelated songs never match.
        guard titleScore >= 0.35 else { return 0 }

        // Prevent false-positive same-title different-artist matches unless title and duration
        // match tightly (preserving cross-script matches such as "Jay Chou" vs "周杰伦").
        let hasTrackArtist = !normalize(track.artist).isEmpty
        let hasCandidateArtist = !normalize(candidateArtist).isEmpty
        if hasTrackArtist && hasCandidateArtist && artistScore < 0.25 {
            let hasTightDurationMatch: Bool
            if let candidateDuration, candidateDuration > 0, track.duration > 0 {
                hasTightDurationMatch = abs(candidateDuration - track.duration) <= 2.5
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
    private let providers: [LyricsProviderID: any LyricsProvider]
    private let cache: LyricsCache

    public init(
        providers: [any LyricsProvider] = [LRCLIBProvider(), NetEaseProvider()],
        cache: LyricsCache = LyricsCache()
    ) {
        var map: [LyricsProviderID: any LyricsProvider] = [:]
        for provider in providers {
            map[provider.id] = provider
        }
        self.providers = map
        self.cache = cache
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

        if !forceRefresh {
            if let cached = await cache.loadLyrics(for: track, preference: preference) {
                return LyricsFetchResult(status: .found(cached, fromCache: true))
            }
            if await cache.isNegativelyCached(for: track, preference: preference) {
                return LyricsFetchResult(status: .notFound)
            }
        }

        let orderedIDs = preference.providerOrder
        var successes: [(orderIndex: Int, id: LyricsProviderID, document: LyricsDocument)] = []
        var failures: [(orderIndex: Int, id: LyricsProviderID, message: String)] = []

        await withTaskGroup(of: (Int, LyricsProviderID, Result<LyricsDocument?, Error>).self) { group in
            for (index, providerID) in orderedIDs.enumerated() {
                guard let provider = providers[providerID] else { continue }
                group.addTask {
                    do {
                        let doc = try await provider.fetchLyrics(for: track)
                        return (index, providerID, .success(doc))
                    } catch {
                        return (index, providerID, .failure(error))
                    }
                }
            }

            for await (index, providerID, outcome) in group {
                switch outcome {
                case .success(let doc?):
                    successes.append((index, providerID, doc))
                case .success(nil):
                    break
                case .failure(let error):
                    failures.append((index, providerID, error.localizedDescription))
                }
            }
        }

        if let best = successes.min(by: { lhs, rhs in
            let lhsRank = Self.kindPriority(lhs.document.kind)
            let rhsRank = Self.kindPriority(rhs.document.kind)
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            return lhs.orderIndex < rhs.orderIndex
        }) {
            await cache.saveLyrics(best.document, for: track)
            return LyricsFetchResult(status: .found(best.document, fromCache: false))
        }

        if !failures.isEmpty {
            let orderedFailures = failures.sorted { $0.orderIndex < $1.orderIndex }
            let description = orderedFailures.map(\.message).joined(separator: "; ")
            // Never negatively cache transient network/server errors.
            return LyricsFetchResult(status: .failed(description))
        }

        await cache.recordNotFound(for: track, preference: preference)
        return LyricsFetchResult(status: .notFound)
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
}
