import Foundation

public final class NetEaseProvider: LyricsProvider {
    public let id: LyricsProviderID = .netease

    private let session: URLSession
    private let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
    private let cookieHeader = "os=pc; appver=2.9.7; channel=netease"

    private static let formAllowedCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~"
    )

    public init(session: URLSession? = nil) {
        self.session = session ?? LyricsURLSessionFactory.shared
    }

    public func fetchLyrics(for track: Track) async throws -> LyricsDocument? {
        let queries = Self.buildSearchQueries(for: track, maxCount: 4)
        guard !queries.isEmpty else { return nil }

        var ranked: [NetEaseSong] = []
        for query in queries {
            let songs = try await searchSongs(query: query)
            let qualifying = Self.rankSongs(songs, for: track)
            if !qualifying.isEmpty {
                ranked = qualifying
                break
            }
        }

        guard !ranked.isEmpty else { return nil }

        var instrumentalFallback: LyricsDocument?
        var plainFallback: LyricsDocument?

        // Inspect up to top 4 matching songs in concurrent batches of 2 so synced hits finish fast.
        let candidates = Array(ranked.prefix(4))
        var batchStart = 0
        while batchStart < candidates.count {
            let batchEnd = min(batchStart + 2, candidates.count)
            let batch = Array(candidates[batchStart..<batchEnd])
            batchStart = batchEnd

            let outcomes = await fetchLyricBatch(batch, for: track)
            var firstError: Error?

            for outcome in outcomes {
                switch outcome {
                case let .success(doc):
                    guard let doc else { continue }
                    switch doc.kind {
                    case .synced:
                        return doc
                    case .instrumental:
                        if instrumentalFallback == nil {
                            instrumentalFallback = doc
                        }
                    case .plain:
                        if plainFallback == nil {
                            plainFallback = doc
                        }
                    }
                case let .failure(error):
                    if firstError == nil {
                        firstError = error
                    }
                }
            }

            if let error = firstError, instrumentalFallback == nil && plainFallback == nil {
                throw error
            }
        }

        return instrumentalFallback ?? plainFallback
    }

    private func fetchLyricBatch(_ songs: [NetEaseSong], for track: Track) async -> [Result<LyricsDocument?, Error>] {
        if songs.count == 1, let song = songs.first {
            do {
                let doc = try await fetchAndConvertSong(song, for: track)
                return [.success(doc)]
            } catch {
                return [.failure(error)]
            }
        }

        return await withTaskGroup(of: (Int, Result<LyricsDocument?, Error>).self) { group in
            for (index, song) in songs.enumerated() {
                group.addTask {
                    do {
                        let doc = try await self.fetchAndConvertSong(song, for: track)
                        return (index, .success(doc))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }

            var results = Array<Result<LyricsDocument?, Error>>(repeating: .success(nil), count: songs.count)
            for await (index, outcome) in group {
                results[index] = outcome
            }
            return results
        }
    }

    private func fetchAndConvertSong(_ song: NetEaseSong, for track: Track) async throws -> LyricsDocument? {
        guard let lyricResponse = try await fetchSongLyric(songID: song.id) else { return nil }
        return Self.convertLyricResponse(lyricResponse, for: track)?
            .withSourceDuration(song.duration.flatMap { $0 > 0 ? Double($0) / 1000.0 : nil })
    }

    public func searchCandidates(query: String, for track: Track) async throws -> [LyricsSearchCandidate] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let songs = try await searchSongs(query: trimmed)
        var seenIDs: Set<String> = []
        var candidates: [LyricsSearchCandidate] = []
        candidates.reserveCapacity(songs.count)

        for song in songs {
            let candidateID = "netease:\(song.id)"
            guard seenIDs.insert(candidateID).inserted else { continue }

            let metadata = Self.extractCandidateMetadata(from: song)
            let score = LyricsMatcher.scoreManualCandidate(
                query: trimmed,
                track: track,
                candidateTitle: song.name,
                candidateArtist: metadata.artistNames,
                candidateDuration: metadata.durationSec,
                hasSyncedLyrics: false,
                candidateTitleAliases: metadata.titleAliases,
                candidateArtistAliases: metadata.artistAliases
            )

            let albumName = song.album?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            candidates.append(
                LyricsSearchCandidate(
                    id: candidateID,
                    provider: .netease,
                    title: song.name,
                    artist: metadata.artistNames,
                    album: (albumName?.isEmpty == false) ? albumName : nil,
                    duration: metadata.durationSec,
                    hasSyncedLyrics: nil,
                    score: score,
                    payload: .netease(songID: song.id)
                )
            )
        }

        return candidates.sorted { $0.score > $1.score }
    }

    public func fetchCandidate(_ candidate: LyricsSearchCandidate, for track: Track) async throws -> LyricsDocument? {
        guard case let .netease(songID) = candidate.payload else {
            return nil
        }
        guard let response = try await fetchSongLyric(songID: songID) else {
            return nil
        }
        return Self.convertLyricResponse(response, for: track)?.withSourceDuration(candidate.duration)
    }

    private func searchSongs(query: String) async throws -> [NetEaseSong] {
        guard let url = URL(string: "https://music.163.com/api/search/get/web") else { return [] }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")

        request.httpBody = Self.encodeFormBody([
            ("s", query),
            ("type", "1"),
            ("offset", "0"),
            ("total", "true"),
            ("limit", "15")
        ])

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LyricsProviderError.invalidResponse(provider: .netease)
        }
        if http.statusCode == 429 || (500...599).contains(http.statusCode) {
            throw LyricsProviderError.httpError(provider: .netease, statusCode: http.statusCode)
        }
        guard http.statusCode == 200 else {
            return []
        }

        let decoded = try JSONDecoder().decode(NetEaseSearchResponse.self, from: data)
        if let code = decoded.code, code != 200 {
            throw LyricsProviderError.apiError(provider: .netease, code: code, message: decoded.msg ?? decoded.message)
        }
        return decoded.result?.songs ?? []
    }

    private func fetchSongLyric(songID: Int) async throws -> NetEaseLyricResponse? {
        var components = URLComponents(string: "https://music.163.com/api/song/lyric")!
        components.queryItems = [
            URLQueryItem(name: "id", value: String(songID)),
            URLQueryItem(name: "lv", value: "-1"),
            URLQueryItem(name: "tv", value: "-1"),
            URLQueryItem(name: "rv", value: "-1"),
            URLQueryItem(name: "yv", value: "-1")
        ]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LyricsProviderError.invalidResponse(provider: .netease)
        }
        if http.statusCode == 429 || (500...599).contains(http.statusCode) {
            throw LyricsProviderError.httpError(provider: .netease, statusCode: http.statusCode)
        }
        guard http.statusCode == 200 else {
            return nil
        }

        let decoded = try JSONDecoder().decode(NetEaseLyricResponse.self, from: data)
        if let code = decoded.code, code != 200 {
            throw LyricsProviderError.apiError(provider: .netease, code: code, message: decoded.msg ?? decoded.message)
        }
        return decoded
    }

    internal static func encodeFormBody(_ parameters: [(String, String)]) -> Data {
        let encoded = parameters.map { key, value in
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: formAllowedCharacters) ?? key
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: formAllowedCharacters) ?? value
            return "\(encodedKey)=\(encodedValue)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    internal static func buildSearchQueries(for track: Track, maxCount: Int) -> [String] {
        let titleVariants = resolvedTitleVariants(for: track)
        guard let primary = titleVariants.first else { return [] }
        let broadest = titleVariants.last ?? primary
        let artist = (track.primaryArtist.isEmpty ? track.artist : track.primaryArtist)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var queries: [String] = []
        var seen: Set<String> = []
        func appendQuery(_ raw: String) {
            guard queries.count < maxCount else { return }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                queries.append(trimmed)
            }
        }

        if !artist.isEmpty {
            appendQuery("\(primary) \(artist)")
            if broadest != primary {
                appendQuery("\(broadest) \(artist)")
            }
            // Title-only search with broadest (stripped/simplified) variant unlocks cross-script artist matching.
            appendQuery(broadest)
            for variant in titleVariants where variant != broadest {
                appendQuery(variant)
            }
        } else {
            appendQuery(primary)
            if broadest != primary {
                appendQuery(broadest)
            }
            for variant in titleVariants {
                appendQuery(variant)
            }
        }

        return queries
    }

    public static func rankSongs(_ songs: [NetEaseSong], for track: Track) -> [NetEaseSong] {
        songs
            .map { song -> (song: NetEaseSong, score: Double) in
                let metadata = extractCandidateMetadata(from: song)
                let score = LyricsMatcher.scoreCandidate(
                    track: track,
                    candidateTitle: song.name,
                    candidateArtist: metadata.artistNames,
                    candidateDuration: metadata.durationSec,
                    hasSyncedLyrics: false,
                    candidateTitleAliases: metadata.titleAliases,
                    candidateArtistAliases: metadata.artistAliases
                )
                return (song, score)
            }
            .filter { $0.score >= 0.45 }
            .sorted { $0.score > $1.score }
            .map(\.song)
    }

    private static func extractCandidateMetadata(
        from song: NetEaseSong
    ) -> (artistNames: String, durationSec: TimeInterval?, titleAliases: [String], artistAliases: [String]) {
        let artists = song.artists ?? []
        let artistNames = artists.map(\.name).joined(separator: ", ")
        let durationSec = song.duration.flatMap { $0 > 0 ? Double($0) / 1000.0 : nil }

        var titleAliases: [String] = []
        if let alias = song.alias { titleAliases.append(contentsOf: alias) }
        if let tns = song.tns { titleAliases.append(contentsOf: tns) }

        var artistAliases: [String] = []
        for artist in artists {
            artistAliases.append(artist.name)
            if let alias = artist.alias { artistAliases.append(contentsOf: alias) }
            if let tns = artist.tns { artistAliases.append(contentsOf: tns) }
        }

        return (artistNames, durationSec, titleAliases, artistAliases)
    }

    private static func resolvedTitleVariants(for track: Track) -> [String] {
        let variants = track.searchTitleVariants
        if !variants.isEmpty {
            return variants
        }
        let raw = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? [] : [raw]
    }

    public static func convertLyricResponse(_ response: NetEaseLyricResponse, for track: Track) -> LyricsDocument? {
        if response.nolyric == true {
            return LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .netease,
                kind: .instrumental,
                lines: []
            )
        }

        let translationLRC = response.tlyric?.lyric
        let romanizationLRC = response.romalrc?.lyric
        let rawLRC = response.lrc?.lyric

        // Prefer word-timed YRC when available and valid, merged with translation + romanization.
        if let rawYRC = response.yrc?.lyric,
           !rawYRC.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let parsedYRC = KRCParser.parseNetEaseYRC(
               rawYRC,
               translationLRC: translationLRC,
               romanizationLRC: romanizationLRC
           )
        {
            let plainFallback = (rawLRC?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? rawLRC
                : parsedYRC.lines.map(\.text).joined(separator: "\n")
            return LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .netease,
                kind: .synced,
                lines: parsedYRC.lines,
                plainText: plainFallback,
                lrcOffset: parsedYRC.offset
            )
        }

        guard let rawLRC,
              !rawLRC.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }

        if LRCParser.isPureInstrumentalPlaceholder(rawLRC) {
            return LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .netease,
                kind: .instrumental,
                lines: []
            )
        }

        let parsed = LRCParser.parse(
            primaryLRC: rawLRC,
            translationLRC: translationLRC,
            romanizationLRC: romanizationLRC
        )
        if !parsed.lines.isEmpty {
            return LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .netease,
                kind: .synced,
                lines: parsed.lines,
                plainText: rawLRC,
                lrcOffset: parsed.offset
            )
        }

        // If rawLRC contained timestamps that all resolved to stripped credit metadata, do not expose raw LRC as plain text.
        if LRCParser.containsTimestamp(rawLRC) {
            return nil
        }

        return LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .netease,
            kind: .plain,
            lines: [],
            plainText: rawLRC
        )
    }
}

// MARK: - NetEase JSON DTOs

public struct NetEaseSearchResponse: Decodable, Sendable {
    public let code: Int?
    public let msg: String?
    public let message: String?
    public let result: NetEaseSearchResult?

    public init(
        code: Int? = nil,
        msg: String? = nil,
        message: String? = nil,
        result: NetEaseSearchResult? = nil
    ) {
        self.code = code
        self.msg = msg
        self.message = message
        self.result = result
    }
}

public struct NetEaseSearchResult: Decodable, Sendable {
    public let songs: [NetEaseSong]?
}

public struct NetEaseAlbum: Decodable, Equatable, Sendable {
    public let name: String?

    public init(name: String? = nil) {
        self.name = name
    }
}

public struct NetEaseSong: Decodable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let duration: Int?
    public let artists: [NetEaseArtist]?
    public let alias: [String]?
    public let tns: [String]?
    public let album: NetEaseAlbum?

    public init(
        id: Int,
        name: String,
        duration: Int?,
        artists: [NetEaseArtist]?,
        alias: [String]? = nil,
        tns: [String]? = nil,
        album: NetEaseAlbum? = nil
    ) {
        self.id = id
        self.name = name
        self.duration = duration
        self.artists = artists
        self.alias = alias
        self.tns = tns
        self.album = album
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case duration
        case artists
        case alias
        case tns
        case transNames
        case album
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(Int.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.duration = try c.decodeIfPresent(Int.self, forKey: .duration)
        self.artists = try c.decodeIfPresent([NetEaseArtist].self, forKey: .artists)
        self.alias = try c.decodeIfPresent([String].self, forKey: .alias)
        let primaryTns = try c.decodeIfPresent([String].self, forKey: .tns)
        let altTns = try c.decodeIfPresent([String].self, forKey: .transNames)
        self.tns = primaryTns ?? altTns
        self.album = try c.decodeIfPresent(NetEaseAlbum.self, forKey: .album)
    }
}

public struct NetEaseArtist: Decodable, Equatable, Sendable {
    public let name: String
    public let alias: [String]?
    public let tns: [String]?

    public init(
        name: String,
        alias: [String]? = nil,
        tns: [String]? = nil
    ) {
        self.name = name
        self.alias = alias
        self.tns = tns
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case alias
        case tns
        case transNames
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try c.decode(String.self, forKey: .name)
        self.alias = try c.decodeIfPresent([String].self, forKey: .alias)
        let primaryTns = try c.decodeIfPresent([String].self, forKey: .tns)
        let altTns = try c.decodeIfPresent([String].self, forKey: .transNames)
        self.tns = primaryTns ?? altTns
    }
}

public struct NetEaseLyricResponse: Decodable, Sendable {
    public let code: Int?
    public let msg: String?
    public let message: String?
    public let nolyric: Bool?
    public let uncollected: Bool?
    public let lrc: NetEaseLyricPayload?
    public let tlyric: NetEaseLyricPayload?
    public let romalrc: NetEaseLyricPayload?
    public let yrc: NetEaseLyricPayload?

    public init(
        code: Int? = nil,
        msg: String? = nil,
        message: String? = nil,
        nolyric: Bool? = nil,
        uncollected: Bool? = nil,
        lrc: NetEaseLyricPayload? = nil,
        tlyric: NetEaseLyricPayload? = nil,
        romalrc: NetEaseLyricPayload? = nil,
        yrc: NetEaseLyricPayload? = nil
    ) {
        self.code = code
        self.msg = msg
        self.message = message
        self.nolyric = nolyric
        self.uncollected = uncollected
        self.lrc = lrc
        self.tlyric = tlyric
        self.romalrc = romalrc
        self.yrc = yrc
    }
}

public struct NetEaseLyricPayload: Decodable, Sendable {
    public let lyric: String?

    public init(lyric: String?) {
        self.lyric = lyric
    }
}
