import Foundation

public final class KugouProvider: LyricsProvider {
    public let id: LyricsProviderID = .kugou

    private let session: URLSession
    private let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    public init(session: URLSession? = nil) {
        self.session = session ?? LyricsURLSessionFactory.shared
    }

    public func fetchLyrics(for track: Track) async throws -> LyricsDocument? {
        let duration: TimeInterval? = track.duration > 0 ? track.duration : nil
        let queries = Self.buildSearchQueries(for: track, maxCount: 4)
        guard !queries.isEmpty else { return nil }

        var ranked: [KugouLyricCandidate] = []
        for query in queries {
            let candidates = try await searchLyricCandidates(keyword: query, duration: duration)
            let qualifying = Self.rankCandidates(candidates, for: track)
            if !qualifying.isEmpty {
                ranked = qualifying
                break
            }
        }

        guard !ranked.isEmpty else { return nil }

        var instrumentalFallback: LyricsDocument?
        var plainFallback: LyricsDocument?

        // Inspect up to top 3 qualifying candidates until synced lyrics are obtained.
        for candidate in ranked.prefix(3) {
            do {
                guard let doc = try await downloadBestLyric(
                    id: candidate.id,
                    accesskey: candidate.accesskey,
                    for: track
                )?.withSourceDuration(candidate.duration.flatMap { $0 > 0 ? Double($0) / 1000.0 : nil })
                else {
                    continue
                }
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

    public func searchCandidates(query: String, for track: Track) async throws -> [LyricsSearchCandidate] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Omit track.duration during manual search so all edits/versions remain discoverable.
        let rawCandidates = try await searchLyricCandidates(keyword: trimmed, duration: nil)

        var seenIDs: Set<String> = []
        var results: [LyricsSearchCandidate] = []
        results.reserveCapacity(rawCandidates.count)

        for candidate in rawCandidates {
            let lyricID = candidate.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let accesskey = candidate.accesskey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lyricID.isEmpty, !accesskey.isEmpty else { continue }

            let candidateID = "kugou:\(lyricID):\(accesskey)"
            guard seenIDs.insert(candidateID).inserted else { continue }

            let title = candidate.song?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = (title?.isEmpty == false) ? title! : track.name
            let artist = candidate.singer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let durationSec = candidate.duration.flatMap { $0 > 0 ? Double($0) / 1000.0 : nil }

            let score = LyricsMatcher.scoreManualCandidate(
                query: trimmed,
                track: track,
                candidateTitle: resolvedTitle,
                candidateArtist: artist,
                candidateDuration: durationSec,
                hasSyncedLyrics: true
            )

            results.append(
                LyricsSearchCandidate(
                    id: candidateID,
                    provider: .kugou,
                    title: resolvedTitle,
                    artist: artist,
                    album: nil,
                    duration: durationSec,
                    hasSyncedLyrics: true,
                    score: score,
                    payload: .kugou(id: lyricID, accesskey: accesskey)
                )
            )
        }

        return results.sorted { $0.score > $1.score }
    }

    public func fetchCandidate(_ candidate: LyricsSearchCandidate, for track: Track) async throws -> LyricsDocument? {
        guard case let .kugou(lyricID, accesskey) = candidate.payload else {
            return nil
        }
        return try await downloadBestLyric(id: lyricID, accesskey: accesskey, for: track)?
            .withSourceDuration(candidate.duration)
    }

    // MARK: - Networking

    /// Requests `fmt=krc` first (unlocking word timings, translations, and romanizations),
    /// falling back seamlessly to `fmt=lrc` when KRC is unavailable or invalid.
    private func downloadBestLyric(
        id lyricID: String,
        accesskey: String,
        for track: Track
    ) async throws -> LyricsDocument? {
        var krcError: Error?
        do {
            if let krcResponse = try await downloadLyric(id: lyricID, accesskey: accesskey, format: "krc"),
               let doc = Self.convertDownloadResponse(krcResponse, for: track)
            {
                return doc
            }
        } catch let error as LyricsProviderError {
            if case .httpError = error {
                throw error
            }
            krcError = error
        } catch {
            throw error
        }

        do {
            if let lrcResponse = try await downloadLyric(id: lyricID, accesskey: accesskey, format: "lrc"),
               let doc = Self.convertDownloadResponse(lrcResponse, for: track)
            {
                return doc
            }
        } catch {
            throw error
        }

        if let krcError {
            throw krcError
        }
        return nil
    }

    private func searchLyricCandidates(keyword: String, duration: TimeInterval?) async throws -> [KugouLyricCandidate] {
        var components = URLComponents(string: "https://lyrics.kugou.com/search")!
        var items: [URLQueryItem] = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "man", value: "yes"),
            URLQueryItem(name: "client", value: "pc"),
            URLQueryItem(name: "keyword", value: keyword)
        ]
        if let duration, duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int((duration * 1000).rounded()))))
        }
        components.queryItems = items

        guard let url = components.url else { return [] }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LyricsProviderError.invalidResponse(provider: .kugou)
        }
        if http.statusCode == 429 || (500...599).contains(http.statusCode) {
            throw LyricsProviderError.httpError(provider: .kugou, statusCode: http.statusCode)
        }
        guard http.statusCode == 200 else {
            return []
        }

        let decoded: KugouSearchResponse
        do {
            decoded = try JSONDecoder().decode(KugouSearchResponse.self, from: data)
        } catch {
            throw LyricsProviderError.invalidResponse(provider: .kugou)
        }
        try Self.validateAPIStatus(
            status: decoded.status,
            errcode: decoded.errcode,
            message: decoded.errmsg ?? decoded.info
        )
        return decoded.candidates ?? []
    }

    private func downloadLyric(
        id lyricID: String,
        accesskey: String,
        format: String = "lrc"
    ) async throws -> KugouDownloadResponse? {
        var components = URLComponents(string: "https://lyrics.kugou.com/download")!
        components.queryItems = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "client", value: "pc"),
            URLQueryItem(name: "id", value: lyricID),
            URLQueryItem(name: "accesskey", value: accesskey),
            URLQueryItem(name: "fmt", value: format),
            URLQueryItem(name: "charset", value: "utf8")
        ]

        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LyricsProviderError.invalidResponse(provider: .kugou)
        }
        if http.statusCode == 429 || (500...599).contains(http.statusCode) {
            throw LyricsProviderError.httpError(provider: .kugou, statusCode: http.statusCode)
        }
        guard http.statusCode == 200 else {
            return nil
        }

        let decoded: KugouDownloadResponse
        do {
            decoded = try JSONDecoder().decode(KugouDownloadResponse.self, from: data)
        } catch {
            throw LyricsProviderError.invalidResponse(provider: .kugou)
        }
        try Self.validateAPIStatus(
            status: decoded.status,
            errcode: decoded.errcode,
            message: decoded.errmsg ?? decoded.info
        )
        return decoded
    }

    private static func validateAPIStatus(status: Int?, errcode: Int?, message: String?) throws {
        if let errcode, errcode != 0, errcode != 200 {
            throw LyricsProviderError.apiError(provider: .kugou, code: errcode, message: message)
        }
        if let status, status != 200 {
            throw LyricsProviderError.apiError(provider: .kugou, code: status, message: message)
        }
    }

    // MARK: - Ranking & Parsing

    public static func rankCandidates(
        _ candidates: [KugouLyricCandidate],
        for track: Track
    ) -> [KugouLyricCandidate] {
        candidates
            .filter {
                !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !$0.accesskey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            .map { candidate -> (candidate: KugouLyricCandidate, score: Double) in
                let durationSec = candidate.duration.flatMap { $0 > 0 ? Double($0) / 1000.0 : nil }
                let score = LyricsMatcher.scoreCandidate(
                    track: track,
                    candidateTitle: candidate.song ?? "",
                    candidateArtist: candidate.singer ?? "",
                    candidateDuration: durationSec,
                    hasSyncedLyrics: true
                )
                return (candidate, score)
            }
            .filter { $0.score >= 0.45 }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score {
                    return lhs.score > rhs.score
                }
                return (lhs.candidate.score ?? 0) > (rhs.candidate.score ?? 0)
            }
            .map(\.candidate)
    }

    public static func convertDownloadResponse(
        _ response: KugouDownloadResponse,
        for track: Track
    ) -> LyricsDocument? {
        guard let encodedContent = response.content?.trimmingCharacters(in: .whitespacesAndNewlines),
              !encodedContent.isEmpty,
              let decodedData = Data(base64Encoded: encodedContent, options: .ignoreUnknownCharacters)
        else {
            return nil
        }

        // Decode Kugou KRC (XOR + zlib + word timings + [language] translations/romanizations) when present.
        if KRCParser.hasKRCHeader(decodedData) {
            guard let krcText = KRCParser.decodeKugouKRCText(base64OrRaw: decodedData) else {
                return nil
            }
            if KRCParser.isPureInstrumentalKRC(krcText) {
                return LyricsDocument(
                    trackID: track.id,
                    trackName: track.name,
                    artistName: track.artist,
                    provider: .kugou,
                    kind: .instrumental,
                    lines: []
                )
            }
            guard let parsed = KRCParser.parseKugouKRCText(krcText) else {
                return nil
            }
            return LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .kugou,
                kind: .synced,
                lines: parsed.lines,
                plainText: parsed.lines.map(\.text).joined(separator: "\n"),
                lrcOffset: parsed.offset
            )
        }

        // If the response explicitly claims KRC format without a valid krc1 header, let caller fall back to LRC.
        if response.fmt?.lowercased() == "krc" {
            return nil
        }

        let rawLRC = LRCParser.decodeText(from: decodedData)
        let cleanedLRC = rawLRC.replacingOccurrences(of: "\u{FEFF}", with: "")
        guard !cleanedLRC.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        if LRCParser.isPureInstrumentalPlaceholder(cleanedLRC) {
            return LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .kugou,
                kind: .instrumental,
                lines: []
            )
        }

        let parsed = LRCParser.parse(cleanedLRC)
        if !parsed.lines.isEmpty {
            return LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .kugou,
                kind: .synced,
                lines: parsed.lines,
                plainText: cleanedLRC,
                lrcOffset: parsed.offset
            )
        }

        if LRCParser.containsTimestamp(cleanedLRC) {
            return nil
        }

        return LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .kugou,
            kind: .plain,
            lines: [],
            plainText: cleanedLRC
        )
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

    private static func resolvedTitleVariants(for track: Track) -> [String] {
        let variants = track.searchTitleVariants
        if !variants.isEmpty {
            return variants
        }
        let raw = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? [] : [raw]
    }
}

// MARK: - Kugou JSON DTOs

public struct KugouSearchResponse: Decodable, Sendable {
    public let status: Int?
    public let errcode: Int?
    public let info: String?
    public let errmsg: String?
    public let candidates: [KugouLyricCandidate]?

    public init(
        status: Int? = nil,
        errcode: Int? = nil,
        info: String? = nil,
        errmsg: String? = nil,
        candidates: [KugouLyricCandidate]? = nil
    ) {
        self.status = status
        self.errcode = errcode
        self.info = info
        self.errmsg = errmsg
        self.candidates = candidates
    }
}

public struct KugouLyricCandidate: Decodable, Equatable, Sendable {
    public let id: String
    public let accesskey: String
    public let song: String?
    public let singer: String?
    public let duration: Int?
    public let score: Int?

    public init(
        id: String,
        accesskey: String,
        song: String? = nil,
        singer: String? = nil,
        duration: Int? = nil,
        score: Int? = nil
    ) {
        self.id = id
        self.accesskey = accesskey
        self.song = song
        self.singer = singer
        self.duration = duration
        self.score = score
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case accesskey
        case song
        case singer
        case duration
        case score
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let stringID = try? c.decode(String.self, forKey: .id) {
            self.id = stringID
        } else if let intID = try? c.decode(Int.self, forKey: .id) {
            self.id = String(intID)
        } else {
            self.id = try c.decode(String.self, forKey: .id)
        }
        self.accesskey = try c.decode(String.self, forKey: .accesskey)
        self.song = try c.decodeIfPresent(String.self, forKey: .song)
        self.singer = try c.decodeIfPresent(String.self, forKey: .singer)
        if let intDuration = try? c.decodeIfPresent(Int.self, forKey: .duration) {
            self.duration = intDuration
        } else if let doubleDuration = try? c.decodeIfPresent(Double.self, forKey: .duration) {
            self.duration = Int(doubleDuration.rounded())
        } else {
            self.duration = nil
        }
        if let intScore = try? c.decodeIfPresent(Int.self, forKey: .score) {
            self.score = intScore
        } else if let doubleScore = try? c.decodeIfPresent(Double.self, forKey: .score) {
            self.score = Int(doubleScore.rounded())
        } else {
            self.score = nil
        }
    }
}

public struct KugouDownloadResponse: Decodable, Sendable {
    public let status: Int?
    public let errcode: Int?
    public let info: String?
    public let errmsg: String?
    public let content: String?
    public let fmt: String?
    public let charset: String?

    public init(
        status: Int? = nil,
        errcode: Int? = nil,
        info: String? = nil,
        errmsg: String? = nil,
        content: String? = nil,
        fmt: String? = nil,
        charset: String? = nil
    ) {
        self.status = status
        self.errcode = errcode
        self.info = info
        self.errmsg = errmsg
        self.content = content
        self.fmt = fmt
        self.charset = charset
    }
}
