import Foundation

public final class NetEaseProvider: LyricsProvider {
    public let id: LyricsProviderID = .netease

    private let session: URLSession
    private let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    public init(session: URLSession? = nil) {
        self.session = session ?? LyricsURLSessionFactory.shared
    }

    public func fetchLyrics(for track: Track) async throws -> LyricsDocument? {
        let title = (track.cleanedName.isEmpty ? track.name : track.cleanedName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = (track.primaryArtist.isEmpty ? track.artist : track.primaryArtist)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let combinedQuery = "\(title) \(artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !combinedQuery.isEmpty else { return nil }

        let songs = try await searchSongs(query: combinedQuery)
        var ranked = Self.rankSongs(songs, for: track)

        // Fallback to title-only search when combined query yields no qualifying candidate
        // (e.g. cross-script artist names like "Jay Chou" vs "周杰伦"), protected by LyricsMatcher's strict rules.
        if ranked.isEmpty, !title.isEmpty, title.caseInsensitiveCompare(combinedQuery) != .orderedSame {
            let titleOnlySongs = try await searchSongs(query: title)
            ranked = Self.rankSongs(titleOnlySongs, for: track)
        }

        guard !ranked.isEmpty else { return nil }

        var instrumentalFallback: LyricsDocument?
        var plainFallback: LyricsDocument?

        // Inspect up to top 2 matching songs in case the first lacks synced lyrics.
        for song in ranked.prefix(2) {
            do {
                guard let lyricResponse = try await fetchSongLyric(songID: song.id) else { continue }
                guard let doc = Self.convertLyricResponse(lyricResponse, for: track) else { continue }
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
            } catch {
                if let fallback = instrumentalFallback ?? plainFallback {
                    return fallback
                }
                throw error
            }
        }

        return instrumentalFallback ?? plainFallback
    }

    private func searchSongs(query: String) async throws -> [NetEaseSong] {
        guard let url = URL(string: "https://music.163.com/api/search/get/web") else { return [] }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")

        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "s", value: query),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "offset", value: "0"),
            URLQueryItem(name: "total", value: "true"),
            URLQueryItem(name: "limit", value: "8")
        ]
        request.httpBody = form.percentEncodedQuery?.data(using: .utf8)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LyricsProviderError.invalidResponse(provider: .netease)
        }
        guard http.statusCode == 200 else {
            throw LyricsProviderError.httpError(provider: .netease, statusCode: http.statusCode)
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
            URLQueryItem(name: "lv", value: "1"),
            URLQueryItem(name: "tv", value: "1")
        ]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LyricsProviderError.invalidResponse(provider: .netease)
        }
        guard http.statusCode == 200 else {
            throw LyricsProviderError.httpError(provider: .netease, statusCode: http.statusCode)
        }

        let decoded = try JSONDecoder().decode(NetEaseLyricResponse.self, from: data)
        if let code = decoded.code, code != 200 {
            throw LyricsProviderError.apiError(provider: .netease, code: code, message: decoded.msg ?? decoded.message)
        }
        return decoded
    }

    public static func rankSongs(_ songs: [NetEaseSong], for track: Track) -> [NetEaseSong] {
        songs
            .map { song -> (song: NetEaseSong, score: Double) in
                let artistNames = (song.artists ?? []).map(\.name).joined(separator: ", ")
                let durationSec = song.duration.map { Double($0) / 1000.0 }
                let score = LyricsMatcher.scoreCandidate(
                    track: track,
                    candidateTitle: song.name,
                    candidateArtist: artistNames,
                    candidateDuration: durationSec,
                    hasSyncedLyrics: false
                )
                return (song, score)
            }
            .filter { $0.score >= 0.45 }
            .sorted { $0.score > $1.score }
            .map(\.song)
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

        guard let rawLRC = response.lrc?.lyric,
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

        let parsed = LRCParser.parse(primaryLRC: rawLRC, translationLRC: response.tlyric?.lyric)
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

public struct NetEaseSong: Decodable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let duration: Int?
    public let artists: [NetEaseArtist]?

    public init(id: Int, name: String, duration: Int?, artists: [NetEaseArtist]?) {
        self.id = id
        self.name = name
        self.duration = duration
        self.artists = artists
    }
}

public struct NetEaseArtist: Decodable, Equatable, Sendable {
    public let name: String

    public init(name: String) {
        self.name = name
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

    public init(
        code: Int? = nil,
        msg: String? = nil,
        message: String? = nil,
        nolyric: Bool? = nil,
        uncollected: Bool? = nil,
        lrc: NetEaseLyricPayload? = nil,
        tlyric: NetEaseLyricPayload? = nil
    ) {
        self.code = code
        self.msg = msg
        self.message = message
        self.nolyric = nolyric
        self.uncollected = uncollected
        self.lrc = lrc
        self.tlyric = tlyric
    }
}

public struct NetEaseLyricPayload: Decodable, Sendable {
    public let lyric: String?

    public init(lyric: String?) {
        self.lyric = lyric
    }
}
