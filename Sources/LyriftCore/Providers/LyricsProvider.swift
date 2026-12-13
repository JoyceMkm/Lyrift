import Foundation

public protocol LyricsProvider: Sendable {
    var id: LyricsProviderID { get }
    func fetchLyrics(for track: Track) async throws -> LyricsDocument?
}

/// Shared fuzzy matching utility used by lyrics providers to score search candidates
/// by track title, artist, duration proximity, and synced-lyrics availability.
public enum LyricsMatcher {
    public static func normalize(_ input: String) -> String {
        let folded = input
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: .current)
        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        let stripped = folded.unicodeScalars.map { allowed.contains($0) ? Character($0) : " " }
        let collapsed = String(stripped)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Computes a `[0, 1]` similarity score between two normalized strings.
    public static func textSimilarity(_ lhs: String, _ rhs: String) -> Double {
        let a = normalize(lhs)
        let b = normalize(rhs)
        if a.isEmpty || b.isEmpty { return 0 }
        if a == b { return 1.0 }
        if a.contains(b) || b.contains(a) {
            let ratio = Double(min(a.count, b.count)) / Double(max(a.count, b.count))
            return 0.72 + 0.23 * ratio
        }

        let tokensA = Set(a.split(separator: " ").map(String.init))
        let tokensB = Set(b.split(separator: " ").map(String.init))
        guard !tokensA.isEmpty, !tokensB.isEmpty else { return 0 }
        let intersection = tokensA.intersection(tokensB).count
        let union = tokensA.union(tokensB).count
        return union > 0 ? Double(intersection) / Double(union) : 0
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

        var score = titleScore * 0.55 + artistScore * 0.30

        if let candidateDuration, candidateDuration > 0, track.duration > 0 {
            let delta = abs(candidateDuration - track.duration)
            if delta <= 2.5 {
                score += 0.20
            } else if delta <= 6.0 {
                score += 0.12
            } else if delta <= 12.0 {
                score += 0.04
            } else if delta > 25.0 {
                score -= 0.25
            }
        }

        if hasSyncedLyrics {
            score += 0.15
        }

        return score
    }
}

public struct LyricsFetchResult: Equatable, Sendable {
    public let document: LyricsDocument?
    public let fromCache: Bool

    public init(document: LyricsDocument?, fromCache: Bool) {
        self.document = document
        self.fromCache = fromCache
    }
}

/// Coordinates disk caching and ordered multi-provider lyrics lookup.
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
        if !forceRefresh, let cached = await cache.loadLyrics(for: track) {
            return LyricsFetchResult(document: cached, fromCache: true)
        }

        var fallbackNonSynced: LyricsDocument?

        for providerID in preference.providerOrder {
            guard let provider = providers[providerID] else { continue }
            do {
                guard let document = try await provider.fetchLyrics(for: track) else {
                    continue
                }
                if document.kind == .synced {
                    await cache.saveLyrics(document, for: track)
                    return LyricsFetchResult(document: document, fromCache: false)
                }
                if fallbackNonSynced == nil {
                    fallbackNonSynced = document
                }
            } catch {
                // Keep pipeline resilient: continue to the next fallback provider.
                continue
            }
        }

        if let fallbackNonSynced {
            await cache.saveLyrics(fallbackNonSynced, for: track)
            return LyricsFetchResult(document: fallbackNonSynced, fromCache: false)
        }

        return LyricsFetchResult(document: nil, fromCache: false)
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
}
