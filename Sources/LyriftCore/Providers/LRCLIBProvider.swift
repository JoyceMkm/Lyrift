import Foundation

public struct LRCLIBRecord: Decodable, Equatable, Sendable {
    public let id: Int?
    public let trackName: String?
    public let artistName: String?
    public let albumName: String?
    public let duration: Double?
    public let instrumental: Bool?
    public let plainLyrics: String?
    public let syncedLyrics: String?
}

public final class LRCLIBProvider: LyricsProvider {
    public let id: LyricsProviderID = .lrclib

    private let session: URLSession
    private let userAgent = "Lyrift/0.1.0 (macOS Floating Lyrics)"

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 8
            config.timeoutIntervalForResource = 12
            self.session = URLSession(configuration: config)
        }
    }

    public func fetchLyrics(for track: Track) async throws -> LyricsDocument? {
        // 1. Try exact endpoint `/api/get` first for fastest, highest-precision match.
        if let exact = try await fetchExact(for: track),
           let doc = Self.convertRecord(exact, for: track),
           doc.kind == .synced || doc.kind == .instrumental
        {
            return doc
        }

        // 2. Fallback to structured search `/api/search`.
        let searchCandidates = try await fetchSearchCandidates(for: track)
        if let best = Self.selectBestCandidate(searchCandidates, for: track) {
            return Self.convertRecord(best, for: track)
        }

        return nil
    }

    private func fetchExact(for track: Track) async throws -> LRCLIBRecord? {
        var components = URLComponents(string: "https://lrclib.net/api/get")!
        var items: [URLQueryItem] = [
            URLQueryItem(name: "track_name", value: track.name),
            URLQueryItem(name: "artist_name", value: track.artist)
        ]
        if !track.album.isEmpty {
            items.append(URLQueryItem(name: "album_name", value: track.album))
        }
        if track.duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(track.duration.rounded()))))
        }
        components.queryItems = items

        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            return nil
        }
        return try JSONDecoder().decode(LRCLIBRecord.self, from: data)
    }

    private func fetchSearchCandidates(for track: Track) async throws -> [LRCLIBRecord] {
        // First query using cleaned track name + primary artist.
        let cleaned = track.cleanedName.isEmpty ? track.name : track.cleanedName
        let artist = track.primaryArtist.isEmpty ? track.artist : track.primaryArtist

        let structured = try await search(queryItems: [
            URLQueryItem(name: "track_name", value: cleaned),
            URLQueryItem(name: "artist_name", value: artist)
        ])
        if !structured.isEmpty {
            return structured
        }

        // Broader keyword query fallback.
        let query = "\(cleaned) \(artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return try await search(queryItems: [URLQueryItem(name: "q", value: query)])
    }

    private func search(queryItems: [URLQueryItem]) async throws -> [LRCLIBRecord] {
        var components = URLComponents(string: "https://lrclib.net/api/search")!
        components.queryItems = queryItems
        guard let url = components.url else { return [] }

        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            return []
        }
        return (try? JSONDecoder().decode([LRCLIBRecord].self, from: data)) ?? []
    }

    public static func selectBestCandidate(_ candidates: [LRCLIBRecord], for track: Track) -> LRCLIBRecord? {
        var bestRecord: LRCLIBRecord?
        var bestScore: Double = 0.45

        for record in candidates {
            let hasSynced = !(record.syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let hasPlain = !(record.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let isInstrumental = record.instrumental == true
            guard hasSynced || hasPlain || isInstrumental else { continue }

            let score = LyricsMatcher.scoreCandidate(
                track: track,
                candidateTitle: record.trackName ?? "",
                candidateArtist: record.artistName ?? "",
                candidateDuration: record.duration,
                hasSyncedLyrics: hasSynced
            )
            if score > bestScore {
                bestScore = score
                bestRecord = record
            }
        }

        return bestRecord
    }

    public static func convertRecord(_ record: LRCLIBRecord, for track: Track) -> LyricsDocument? {
        if record.instrumental == true {
            return LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .lrclib,
                kind: .instrumental,
                lines: []
            )
        }

        if let synced = record.syncedLyrics,
           !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            let parsed = LRCParser.parse(synced)
            if !parsed.lines.isEmpty {
                return LyricsDocument(
                    trackID: track.id,
                    trackName: track.name,
                    artistName: track.artist,
                    provider: .lrclib,
                    kind: .synced,
                    lines: parsed.lines,
                    plainText: record.plainLyrics,
                    lrcOffset: parsed.offset
                )
            }
        }

        if let plain = record.plainLyrics,
           !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .lrclib,
                kind: .plain,
                lines: [],
                plainText: plain
            )
        }

        return nil
    }
}
