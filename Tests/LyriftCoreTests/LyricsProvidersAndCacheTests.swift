import Foundation
import os
import XCTest
import zlib
@testable import LyriftCore

// MARK: - Test Helpers

private final class StubLyricsProvider: LyricsProvider {
    let id: LyricsProviderID
    private let callCountLock = OSAllocatedUnfairLock(initialState: 0)
    private let handler: @Sendable (Track) async throws -> LyricsDocument?
    private let searchHandler: (@Sendable (String, Track) async throws -> [LyricsSearchCandidate])?
    private let candidateFetchHandler: (@Sendable (LyricsSearchCandidate, Track) async throws -> LyricsDocument?)?

    var callCount: Int {
        callCountLock.withLock { $0 }
    }

    init(
        id: LyricsProviderID,
        handler: @escaping @Sendable (Track) async throws -> LyricsDocument?,
        searchHandler: (@Sendable (String, Track) async throws -> [LyricsSearchCandidate])? = nil,
        candidateFetchHandler: (@Sendable (LyricsSearchCandidate, Track) async throws -> LyricsDocument?)? = nil
    ) {
        self.id = id
        self.handler = handler
        self.searchHandler = searchHandler
        self.candidateFetchHandler = candidateFetchHandler
    }

    func fetchLyrics(for track: Track) async throws -> LyricsDocument? {
        callCountLock.withLock { $0 += 1 }
        return try await handler(track)
    }

    func searchCandidates(query: String, for track: Track) async throws -> [LyricsSearchCandidate] {
        if let searchHandler {
            return try await searchHandler(query, track)
        }
        return []
    }

    func fetchCandidate(_ candidate: LyricsSearchCandidate, for track: Track) async throws -> LyricsDocument? {
        if let candidateFetchHandler {
            return try await candidateFetchHandler(candidate, track)
        }
        return nil
    }
}

private final class TestClock: Sendable {
    private let state: OSAllocatedUnfairLock<Date>

    init(_ start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.state = OSAllocatedUnfairLock(initialState: start)
    }

    func now() -> Date {
        state.withLock { $0 }
    }

    func advance(by seconds: TimeInterval) {
        state.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let handlers = OSAllocatedUnfairLock<[String: @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)]>(initialState: [:])

    static func register(
        token: String,
        handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    ) {
        handlers.withLock { $0[token] = handler }
    }

    static func unregister(token: String) {
        _ = handlers.withLock { $0.removeValue(forKey: token) }
    }

    static func makeSession(token: String) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        config.httpAdditionalHeaders = ["X-Test-Token": token]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let token = request.value(forHTTPHeaderField: "X-Test-Token") ?? ""
        let handler = Self.handlers.withLock { $0[token] }

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

// MARK: - Tests

final class LyricsProvidersAndCacheTests: XCTestCase {
    // MARK: - Track Cleaning, Primary Artist, isMusicTrack, Disk Cache Key

    func testTrackCleaningHandlesBracketsYearsSoundtracksAndPreservesWithoutYou() {
        let t1 = Track(id: "1", name: "Bohemian Rhapsody - Remastered 2011", artist: "Queen")
        XCTAssertEqual(t1.cleanedName, "Bohemian Rhapsody")

        let t2 = Track(id: "2", name: "Starboy (feat. Daft Punk)", artist: "The Weeknd, Daft Punk")
        XCTAssertEqual(t2.cleanedName, "Starboy")
        XCTAssertEqual(t2.primaryArtist, "The Weeknd")

        // Word-boundary protection: "(Without You)" must NOT be stripped by `with`.
        let t3 = Track(id: "3", name: "Love (Without You)", artist: "Artist")
        XCTAssertEqual(t3.cleanedName, "Love (Without You)")

        // "(with Guest)" SHOULD be stripped.
        let t4 = Track(id: "4", name: "Fortnight (with Post Malone)", artist: "Taylor Swift")
        XCTAssertEqual(t4.cleanedName, "Fortnight")

        // Remaster, TV Size, Original Soundtrack, From ..., and full-width brackets.
        XCTAssertEqual(Track(id: "5", name: "Come Together (2011 Remaster)", artist: "The Beatles").cleanedName, "Come Together")
        XCTAssertEqual(Track(id: "6", name: "Let It Be (Remastered 2011)", artist: "The Beatles").cleanedName, "Let It Be")
        XCTAssertEqual(Track(id: "7", name: "Unravel (TV Size)", artist: "TK").cleanedName, "Unravel")
        XCTAssertEqual(Track(id: "8", name: "Unravel（TV Size）", artist: "TK").cleanedName, "Unravel")
        XCTAssertEqual(Track(id: "9", name: "晴天【Live】", artist: "周杰伦").cleanedName, "晴天")
        XCTAssertEqual(Track(id: "10", name: "Time (Original Soundtrack)", artist: "Hans Zimmer").cleanedName, "Time")
        XCTAssertEqual(
            Track(id: "11", name: "What Was I Made For? (From The Motion Picture \"Barbie\")", artist: "Billie Eilish").cleanedName,
            "What Was I Made For?"
        )
    }

    func testPrimaryArtistPreservesAmpersandDuosAndSplitsCollaborators() {
        XCTAssertEqual(Track(id: "1", name: "Sound of Silence", artist: "Simon & Garfunkel").primaryArtist, "Simon & Garfunkel")
        XCTAssertEqual(Track(id: "2", name: "Maneater", artist: "Hall & Oates").primaryArtist, "Hall & Oates")
        XCTAssertEqual(Track(id: "3", name: "Sun & Moon", artist: "Above & Beyond").primaryArtist, "Above & Beyond")
        XCTAssertEqual(Track(id: "4", name: "Sun & Moon", artist: "Above & Beyond, Richard Bedford").primaryArtist, "Above & Beyond")
        XCTAssertEqual(Track(id: "5", name: "Song", artist: "Artist A; Artist B").primaryArtist, "Artist A")
        XCTAssertEqual(Track(id: "6", name: "Song", artist: "Artist A feat. Artist B").primaryArtist, "Artist A")
        XCTAssertEqual(Track(id: "7", name: "Song", artist: "Artist A ft. Artist B").primaryArtist, "Artist A")
        XCTAssertEqual(Track(id: "8", name: "Song", artist: "Artist A x Artist B").primaryArtist, "Artist A")
        XCTAssertEqual(Track(id: "9", name: "Song", artist: "Artist A / Artist B").primaryArtist, "Artist A")
    }

    func testIsMusicTrackFiltersSpotifyAdsAndPodcastEpisodes() {
        XCTAssertTrue(Track(id: "spotify:track:4uLU6hMCjMI75M1A2tKUQC", name: "Song", artist: "Artist").isMusicTrack)
        XCTAssertTrue(Track(id: "", name: "Local File", artist: "Artist").isMusicTrack)
        XCTAssertFalse(Track(id: "spotify:ad:12345", name: "Advertisement", artist: "").isMusicTrack)
        XCTAssertFalse(Track(id: "SPOTIFY:AD:UPPER", name: "Ad", artist: "").isMusicTrack)
        XCTAssertFalse(Track(id: "spotify:episode:67890", name: "Podcast Ep 1", artist: "Host").isMusicTrack)
        XCTAssertFalse(Track(id: "Spotify:Episode:MixedCase", name: "Podcast Ep 2", artist: "Host").isMusicTrack)
    }

    func testTrackDistinguishesAdvertisementsFromPodcastEpisodes() {
        let ad = Track(id: "  SPOTIFY:AD:12345 ", name: "Advertisement", artist: "")
        XCTAssertTrue(ad.isAdvertisement)
        XCTAssertFalse(ad.isPodcastEpisode)

        let episode = Track(id: "Spotify:Episode:67890", name: "Podcast Ep 1", artist: "Host")
        XCTAssertTrue(episode.isPodcastEpisode)
        XCTAssertFalse(episode.isAdvertisement)

        let song = Track(id: "spotify:track:4uLU6hMCjMI75M1A2tKUQC", name: "Song", artist: "Artist")
        XCTAssertFalse(song.isAdvertisement)
        XCTAssertFalse(song.isPodcastEpisode)
    }

    func testDiskCacheKeyIsFixedLengthAndCaseSensitive() {
        let upper = Track(id: "spotify:track:AbCdEf", name: "A", artist: "B")
        let lower = Track(id: "spotify:track:abcdef", name: "A", artist: "B")
        XCTAssertEqual(upper.diskCacheKey.count, 64)
        XCTAssertEqual(lower.diskCacheKey.count, 64)
        XCTAssertNotEqual(upper.diskCacheKey, lower.diskCacheKey)

        let hugeID = Track(id: String(repeating: "x", count: 400), name: "Long", artist: "Artist")
        XCTAssertEqual(hugeID.diskCacheKey.count, 64)
    }

    // MARK: - Matcher: False-Positive Rejection, CJK & Punctuation, Duration Penalties

    func testMatcherRejectsSameTitleDifferentArtistCounterexamples() {
        // Adele "Hello" (295s) must NOT match Lionel Richie "Hello" (251s)
        let adele = Track(id: "t1", name: "Hello", artist: "Adele", duration: 295)
        let lionelScore = LyricsMatcher.scoreCandidate(
            track: adele,
            candidateTitle: "Hello",
            candidateArtist: "Lionel Richie",
            candidateDuration: 251,
            hasSyncedLyrics: true
        )
        XCTAssertEqual(lionelScore, 0)

        // Same title, different artist, missing duration -> rejected
        let missingDurationScore = LyricsMatcher.scoreCandidate(
            track: Track(id: "t2", name: "Home", artist: "Edward Sharpe", duration: 306),
            candidateTitle: "Home",
            candidateArtist: "Michael Buble",
            candidateDuration: nil,
            hasSyncedLyrics: true
        )
        XCTAssertEqual(missingDurationScore, 0)

        // Same title, different artist, 8s duration mismatch (> 2.5s) -> rejected
        let closeDurationWrongArtist = LyricsMatcher.scoreCandidate(
            track: Track(id: "t3", name: "Stay", artist: "Rihanna", duration: 240),
            candidateTitle: "Stay",
            candidateArtist: "Zedd",
            candidateDuration: 248,
            hasSyncedLyrics: true
        )
        XCTAssertEqual(closeDurationWrongArtist, 0)
    }

    func testMatcherAllowsCrossScriptArtistWhenTitleAndDurationMatchTightly() {
        let track = Track(id: "t-jay", name: "晴天", artist: "Jay Chou", duration: 269)
        let score = LyricsMatcher.scoreCandidate(
            track: track,
            candidateTitle: "晴天",
            candidateArtist: "周杰伦",
            candidateDuration: 269.8,
            hasSyncedLyrics: false
        )
        XCTAssertGreaterThanOrEqual(score, 0.70)
    }

    func testMatcherNormalizesTraditionalSimplifiedChineseApostrophesAndBigrams() {
        XCTAssertEqual(LyricsMatcher.normalize("Don't Stop Believin'"), "dont stop believin")
        XCTAssertEqual(LyricsMatcher.normalize("Don’t Stop"), "dont stop")
        XCTAssertEqual(LyricsMatcher.normalize("聽媽媽的話"), LyricsMatcher.normalize("听妈妈的话"))
        XCTAssertEqual(LyricsMatcher.textSimilarity("聽媽媽的話", "听妈妈的话"), 1.0, accuracy: 0.001)
        XCTAssertEqual(LyricsMatcher.textSimilarity("周杰倫", "周杰伦"), 1.0, accuracy: 0.001)

        // Non-substring CJK titles benefit from character bigram Dice similarity.
        let cjkDice = LyricsMatcher.textSimilarity("听妈妈的话", "听妈妈说的话")
        XCTAssertGreaterThan(cjkDice, 0.6)
    }

    func testMatcherAppliesGraduatedDurationPenalties() {
        let track = Track(id: "d1", name: "Yellow", artist: "Coldplay", duration: 200)
        let scoreWithin12 = LyricsMatcher.scoreCandidate(
            track: track,
            candidateTitle: "Yellow",
            candidateArtist: "Coldplay",
            candidateDuration: 210,
            hasSyncedLyrics: true
        )
        let scoreAt18 = LyricsMatcher.scoreCandidate(
            track: track,
            candidateTitle: "Yellow",
            candidateArtist: "Coldplay",
            candidateDuration: 218,
            hasSyncedLyrics: true
        )
        let scoreAt24 = LyricsMatcher.scoreCandidate(
            track: track,
            candidateTitle: "Yellow",
            candidateArtist: "Coldplay",
            candidateDuration: 224,
            hasSyncedLyrics: true
        )
        let scoreOver25 = LyricsMatcher.scoreCandidate(
            track: track,
            candidateTitle: "Yellow",
            candidateArtist: "Coldplay",
            candidateDuration: 240,
            hasSyncedLyrics: true
        )
        XCTAssertGreaterThan(scoreWithin12, scoreAt18)
        XCTAssertGreaterThan(scoreAt18, scoreAt24)
        XCTAssertGreaterThan(scoreAt24, scoreOver25)
    }

    // MARK: - LRCLIB & NetEase Conversion & Networking

    func testLRCLIBCandidateSelectionPrefersSyncedAndMatchingDuration() {
        let track = Track(id: "sp1", name: "Yellow", artist: "Coldplay", duration: 266)
        let wrongLive = LRCLIBRecord(
            id: 1,
            trackName: "Yellow (Live in Buenos Aires)",
            artistName: "Coldplay",
            albumName: "Live",
            duration: 330,
            instrumental: false,
            plainLyrics: "Look at the stars",
            syncedLyrics: "[00:10.00]Look at the stars"
        )
        let studioSynced = LRCLIBRecord(
            id: 2,
            trackName: "Yellow",
            artistName: "Coldplay",
            albumName: "Parachutes",
            duration: 267,
            instrumental: false,
            plainLyrics: "Look at the stars",
            syncedLyrics: "[00:35.00]Look at the stars"
        )
        let studioPlain = LRCLIBRecord(
            id: 3,
            trackName: "Yellow",
            artistName: "Coldplay",
            albumName: "Parachutes",
            duration: 266,
            instrumental: false,
            plainLyrics: "Look at the stars",
            syncedLyrics: nil
        )

        let selected = LRCLIBProvider.selectBestCandidate([wrongLive, studioPlain, studioSynced], for: track)
        XCTAssertEqual(selected?.id, 2)
    }

    func testLRCLIBRetainsExactPlainFallbackWhenSearchFindsNoSynced() async throws {
        let token = UUID().uuidString
        defer { MockURLProtocol.unregister(token: token) }

        MockURLProtocol.register(token: token) { request in
            let url = request.url!
            if url.path == "/api/get" {
                let json = """
                {"id": 10, "trackName": "Test", "artistName": "Artist", "duration": 200, "instrumental": false, "plainLyrics": "Plain fallback text", "syncedLyrics": null}
                """
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(json.utf8))
            } else {
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data("[]".utf8))
            }
        }

        let provider = LRCLIBProvider(session: MockURLProtocol.makeSession(token: token))
        XCTAssertTrue(provider.userAgent.hasPrefix("Lyrift/"))

        let doc = try await provider.fetchLyrics(for: Track(id: "t1", name: "Test", artist: "Artist", duration: 200))
        XCTAssertEqual(doc?.kind, .plain)
        XCTAssertEqual(doc?.plainText, "Plain fallback text")
    }

    func testLRCLIBThrowsOnServerErrorsAndRateLimits() async {
        let token = UUID().uuidString
        defer { MockURLProtocol.unregister(token: token) }

        MockURLProtocol.register(token: token) { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!
            return (resp, Data())
        }

        let provider = LRCLIBProvider(session: MockURLProtocol.makeSession(token: token))
        do {
            _ = try await provider.fetchLyrics(for: Track(id: "t1", name: "Test", artist: "Artist", duration: 200))
            XCTFail("Expected HTTP 429 to throw")
        } catch let error as LyricsProviderError {
            XCTAssertEqual(error, .httpError(provider: .lrclib, statusCode: 429))
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testNetEaseLyricConversionMergesTranslationsAndDetectsInstrumentalPlaceholder() {
        let track = Track(id: "sp2", name: "Lemon", artist: "Kenshi Yonezu", duration: 255)
        let response = NetEaseLyricResponse(
            nolyric: false,
            uncollected: false,
            lrc: NetEaseLyricPayload(lyric: "[00:01.00]夢ならばどれほどよかったでしょう"),
            tlyric: NetEaseLyricPayload(lyric: "[00:01.00]如果这一切都是梦境该有多好")
        )

        let doc = NetEaseProvider.convertLyricResponse(response, for: track)
        XCTAssertEqual(doc?.provider, .netease)
        XCTAssertEqual(doc?.kind, .synced)
        XCTAssertEqual(doc?.hasTranslation, true)
        XCTAssertEqual(doc?.lines.first?.translation, "如果这一切都是梦境该有多好")

        let instrumentalResp = NetEaseLyricResponse(
            nolyric: false,
            lrc: NetEaseLyricPayload(lyric: "[00:00.00]作曲 : 久石让\n[99:00.00]纯音乐，请欣赏")
        )
        let instrumentalDoc = NetEaseProvider.convertLyricResponse(instrumentalResp, for: track)
        XCTAssertEqual(instrumentalDoc?.kind, .instrumental)
        XCTAssertEqual(instrumentalDoc?.lines, [])
    }

    func testNetEaseThrowsOnNon200APICodeAndFallsBackToTitleOnlyWithoutKVParam() async throws {
        let token = UUID().uuidString
        defer { MockURLProtocol.unregister(token: token) }

        // 1. Verify code -460 throws apiError.
        MockURLProtocol.register(token: token) { request in
            let json = #"{"code": -460, "msg": "Cheating"}"#
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(json.utf8))
        }
        let provider = NetEaseProvider(session: MockURLProtocol.makeSession(token: token))
        do {
            _ = try await provider.fetchLyrics(for: Track(id: "t", name: "晴天", artist: "Jay Chou", duration: 269))
            XCTFail("Expected NetEase code -460 to throw")
        } catch let error as LyricsProviderError {
            XCTAssertEqual(error, .apiError(provider: .netease, code: -460, message: "Cheating"))
        }

        // 2. Verify title-only fallback for cross-script artist and absence of `kv=1`.
        let searchState = OSAllocatedUnfairLock(initialState: (searchCount: 0, sawKVParam: false))
        MockURLProtocol.register(token: token) { request in
            let url = request.url!
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path.contains("/api/search/get/web") {
                let current = searchState.withLock { state -> Int in
                    state.searchCount += 1
                    return state.searchCount
                }
                if current == 1 {
                    // First search (`晴天 Jay Chou`) yields no matches.
                    return (resp, Data(#"{"code": 200, "result": {"songs": []}}"#.utf8))
                } else {
                    // Title-only search (`晴天`) finds 周杰伦 with matching 269s duration.
                    let json = #"{"code": 200, "result": {"songs": [{"id": 186016, "name": "晴天", "duration": 269000, "artists": [{"name": "周杰伦"}]}]}}"#
                    return (resp, Data(json.utf8))
                }
            } else {
                if let query = url.query, query.contains("kv=") {
                    searchState.withLock { $0.sawKVParam = true }
                }
                let json = #"{"code": 200, "lrc": {"lyric": "[00:28.00]故事的小黄花"}}"#
                return (resp, Data(json.utf8))
            }
        }

        let found = try await provider.fetchLyrics(for: Track(id: "t-jay", name: "晴天", artist: "Jay Chou", duration: 269))
        XCTAssertEqual(found?.kind, .synced)
        XCTAssertEqual(found?.lines.first?.text, "故事的小黄花")
        let finalState = searchState.withLock { $0 }
        XCTAssertEqual(finalState.searchCount, 2)
        XCTAssertFalse(finalState.sawKVParam)
    }

    // MARK: - LyricsService: Concurrency, Priority, .failed vs .notFound, Negative Cache, Preference Bypass, Non-Music

    func testLyricsServicePrefersSyncedAndRespectsProviderOrderConcurrently() async {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let track = Track(id: "sp:track:conc", name: "Song", artist: "Artist", duration: 180)
        let lrclibPlain = LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .lrclib,
            kind: .plain,
            lines: [],
            plainText: "Plain only"
        )
        let neteaseSynced = LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .netease,
            kind: .synced,
            lines: [LyricLine(time: 1.0, text: "Synced line", translation: "同步歌词")]
        )

        let lrclib = StubLyricsProvider(id: .lrclib) { _ in
            try await Task.sleep(nanoseconds: 30_000_000)
            return lrclibPlain
        }
        let netease = StubLyricsProvider(id: .netease) { _ in
            try await Task.sleep(nanoseconds: 30_000_000)
            return neteaseSynced
        }

        let cache = LyricsCache(
            baseCacheDirectory: tempDir.appendingPathComponent("cache"),
            baseSupportDirectory: tempDir.appendingPathComponent("support")
        )
        let service = LyricsService(providers: [lrclib, netease], cache: cache)

        let result = await service.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(result.status, .found(neteaseSynced, fromCache: false))
        XCTAssertEqual(result.document?.provider, .netease)
        XCTAssertFalse(result.fromCache)
        XCTAssertEqual(lrclib.callCount, 1)
        XCTAssertEqual(netease.callCount, 1)
    }

    func testLyricsServiceDistinguishesFailedFromNotFoundAndNeverNegativelyCachesFailures() async {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let clock = TestClock()
        let cache = LyricsCache(
            baseCacheDirectory: tempDir.appendingPathComponent("cache"),
            baseSupportDirectory: tempDir.appendingPathComponent("support"),
            now: { clock.now() }
        )

        let track = Track(id: "sp:track:err", name: "ErrSong", artist: "Artist", duration: 200)
        let failFlag = OSAllocatedUnfairLock(initialState: true)

        let lrclib = StubLyricsProvider(id: .lrclib) { _ in
            if failFlag.withLock({ $0 }) {
                throw LyricsProviderError.httpError(provider: .lrclib, statusCode: 503)
            }
            return nil
        }
        let netease = StubLyricsProvider(id: .netease) { _ in nil }
        let service = LyricsService(providers: [lrclib, netease], cache: cache)

        // 1. One provider throws, other returns nil -> .failed (NOT .notFound)
        let first = await service.fetchLyrics(for: track, preference: .auto)
        if case let .failed(msg) = first.status {
            XCTAssertTrue(msg.contains("503"))
        } else {
            XCTFail("Expected .failed status, got \(first.status)")
        }
        XCTAssertNil(first.document)

        // 2. Subsequent attempt MUST hit providers again (failures are never negatively cached).
        failFlag.withLock { $0 = false }
        let second = await service.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(second.status, .notFound)
        XCTAssertEqual(lrclib.callCount, 2)

        // 3. Genuine .notFound IS negatively cached for 10 minutes -> third call skips network.
        let third = await service.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(third.status, .notFound)
        XCTAssertEqual(lrclib.callCount, 2)

        // 4. After 10 minutes negative cache expires -> hits providers again.
        clock.advance(by: LyricsCache.negativeCacheTTL + 1)
        let fourth = await service.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(fourth.status, .notFound)
        XCTAssertEqual(lrclib.callCount, 3)
    }

    func testLyricsServiceReChecksExpiredPlainLyricsAndRespectsConcurrentOrder() async {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clock = TestClock()
        let cache = LyricsCache(
            baseCacheDirectory: tempDir.appendingPathComponent("cache"),
            baseSupportDirectory: tempDir.appendingPathComponent("support"),
            now: { clock.now() }
        )

        let track = Track(id: "sp:track:upgrade", name: "Upgrade", artist: "Artist", duration: 210)
        let syncedAvailable = OSAllocatedUnfairLock(initialState: false)

        let lrclib = StubLyricsProvider(id: .lrclib) { _ in
            if syncedAvailable.withLock({ $0 }) {
                return LyricsDocument(
                    trackID: track.id,
                    trackName: track.name,
                    artistName: track.artist,
                    provider: .lrclib,
                    kind: .synced,
                    lines: [LyricLine(time: 1.0, text: "LRCLIB synced")],
                    fetchedAt: clock.now()
                )
            }
            return LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .lrclib,
                kind: .plain,
                lines: [],
                plainText: "Initial plain",
                fetchedAt: clock.now()
            )
        }
        let netease = StubLyricsProvider(id: .netease) { _ in
            if syncedAvailable.withLock({ $0 }) {
                return LyricsDocument(
                    trackID: track.id,
                    trackName: track.name,
                    artistName: track.artist,
                    provider: .netease,
                    kind: .synced,
                    lines: [LyricLine(time: 1.0, text: "NetEase synced")],
                    fetchedAt: clock.now()
                )
            }
            return nil
        }

        let service = LyricsService(providers: [lrclib, netease], cache: cache)

        // Initial fetch caches .plain from LRCLIB.
        let initial = await service.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(initial.document?.kind, .plain)
        XCTAssertFalse(initial.fromCache)

        // Within 24h TTL, serves cached .plain without hitting providers.
        clock.advance(by: 12 * 3600)
        let cachedPlain = await service.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(cachedPlain.document?.kind, .plain)
        XCTAssertTrue(cachedPlain.fromCache)
        XCTAssertEqual(lrclib.callCount, 1)

        // After 24h TTL expires, re-fetches concurrently and picks LRCLIB synced per `.auto` order.
        syncedAvailable.withLock { $0 = true }
        clock.advance(by: 13 * 3600)
        let upgraded = await service.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(upgraded.document?.kind, .synced)
        XCTAssertEqual(upgraded.document?.provider, .lrclib)
        XCTAssertFalse(upgraded.fromCache)

        // With forceRefresh and `.neteaseFirst`, prefers NetEase synced when both return synced.
        let neteasePreferred = await service.fetchLyrics(for: track, preference: .neteaseFirst, forceRefresh: true)
        XCTAssertEqual(neteasePreferred.document?.kind, .synced)
        XCTAssertEqual(neteasePreferred.document?.provider, .netease)
    }

    func testLyricsServiceShortCircuitsNonMusicTracks() async {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let cache = LyricsCache(
            baseCacheDirectory: tempDir.appendingPathComponent("cache"),
            baseSupportDirectory: tempDir.appendingPathComponent("support")
        )
        let lrclib = StubLyricsProvider(id: .lrclib) { _ in nil }
        let service = LyricsService(providers: [lrclib], cache: cache)

        let ad = Track(id: "spotify:ad:promo1", name: "Sponsor", artist: "")
        let episode = Track(id: "spotify:episode:ep42", name: "Podcast", artist: "Show")

        let adResult = await service.fetchLyrics(for: ad, preference: .auto)
        let epResult = await service.fetchLyrics(for: episode, preference: .auto)

        XCTAssertEqual(adResult.status, .notFound)
        XCTAssertEqual(epResult.status, .notFound)
        XCTAssertEqual(lrclib.callCount, 0)
    }

    func testLyricsServiceProviderPreferenceBypassesIncompatibleCache() async {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let cache = LyricsCache(
            baseCacheDirectory: tempDir.appendingPathComponent("cache"),
            baseSupportDirectory: tempDir.appendingPathComponent("support")
        )

        let track = Track(id: "sp:track:pref", name: "Song", artist: "Artist", duration: 200)
        let lrclibDoc = LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .lrclib,
            kind: .synced,
            lines: [LyricLine(time: 1.0, text: "English only")]
        )
        let neteaseDoc = LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .netease,
            kind: .synced,
            lines: [LyricLine(time: 1.0, text: "English only", translation: "中文字幕")]
        )

        let lrclib = StubLyricsProvider(id: .lrclib) { _ in lrclibDoc }
        let netease = StubLyricsProvider(id: .netease) { _ in neteaseDoc }
        let service = LyricsService(providers: [lrclib, netease], cache: cache)

        // Populate cache with LRCLIB-only (no translation).
        let r1 = await service.fetchLyrics(for: track, preference: .lrclibOnly)
        XCTAssertEqual(r1.document?.provider, .lrclib)
        XCTAssertFalse(r1.fromCache)

        // Switching to .neteaseFirst must bypass untranslated .lrclib cache and re-fetch NetEase!
        let r2 = await service.fetchLyrics(for: track, preference: .neteaseFirst)
        XCTAssertEqual(r2.document?.provider, .netease)
        XCTAssertFalse(r2.fromCache)

        // Now cache holds .netease -> switching to .lrclibOnly must bypass .netease cache and re-fetch LRCLIB!
        let r3 = await service.fetchLyrics(for: track, preference: .lrclibOnly)
        XCTAssertEqual(r3.document?.provider, .lrclib)
        XCTAssertFalse(r3.fromCache)
    }

    // MARK: - LyricsCache: TTL, Legacy Fallback, Disk Eviction, In-Memory LRU

    func testLyricsCachePersistsDocumentsAndOffsetsSeparatelyAndReadsLegacyFiles() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cacheRoot = tempDir.appendingPathComponent("cache")
        let supportRoot = tempDir.appendingPathComponent("support")
        let cache = LyricsCache(baseCacheDirectory: cacheRoot, baseSupportDirectory: supportRoot)

        let track = Track(id: "spotify:track:abc123", name: "晴天", artist: "周杰伦", duration: 269)
        let doc = LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .netease,
            kind: .synced,
            lines: [LyricLine(time: 28.0, text: "故事的小黄花")]
        )

        await cache.saveLyrics(doc, for: track)
        await cache.saveOffset(0.5, for: track)

        let loaded = await cache.loadLyrics(for: track)
        XCTAssertEqual(loaded?.lines.first?.text, "故事的小黄花")
        let loadedOffset = await cache.loadOffset(for: track)
        XCTAssertEqual(loadedOffset, 0.5, accuracy: 0.001)

        // Clearing lyrics cache must keep per-track user offsets intact.
        await cache.clearLyricsCache()
        let afterClear = await cache.loadLyrics(for: track)
        XCTAssertNil(afterClear)
        let countAfterClear = await cache.cachedTrackCount()
        XCTAssertEqual(countAfterClear, 0)
        let offsetAfterClear = await cache.loadOffset(for: track)
        XCTAssertEqual(offsetAfterClear, 0.5, accuracy: 0.001)

        // Verify legacy cacheKey fallback read for both lyrics and offsets.
        let legacyTrack = Track(id: "spotify:track:legacy999", name: "Legacy", artist: "Artist")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let legacyDoc = LyricsDocument(
            trackID: legacyTrack.id,
            trackName: legacyTrack.name,
            artistName: legacyTrack.artist,
            provider: .lrclib,
            kind: .synced,
            lines: [LyricLine(time: 5.0, text: "Legacy lyric")]
        )
        let legacyLyricsURL = cacheRoot
            .appendingPathComponent("lyrics", isDirectory: true)
            .appendingPathComponent("\(legacyTrack.cacheKey).json")
        try encoder.encode(legacyDoc).write(to: legacyLyricsURL)

        let legacyOffsetsURL = supportRoot.appendingPathComponent("offsets.json")
        try encoder.encode([legacyTrack.cacheKey: 1.25]).write(to: legacyOffsetsURL)

        let freshCache = LyricsCache(baseCacheDirectory: cacheRoot, baseSupportDirectory: supportRoot)
        let loadedLegacyDoc = await freshCache.loadLyrics(for: legacyTrack)
        XCTAssertEqual(loadedLegacyDoc?.lines.first?.text, "Legacy lyric")
        let loadedLegacyOffset = await freshCache.loadOffset(for: legacyTrack)
        XCTAssertEqual(loadedLegacyOffset, 1.25, accuracy: 0.001)

        // Resetting offset to 0 must remove legacy entry too so it does not resurface.
        await freshCache.saveOffset(0, for: legacyTrack)
        let resetOffset = await freshCache.loadOffset(for: legacyTrack)
        XCTAssertEqual(resetOffset, 0, accuracy: 0.001)
    }

    func testLyricsCacheEnforcesPlainAndSyncedTTLs() async {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clock = TestClock()
        let cache = LyricsCache(
            baseCacheDirectory: tempDir.appendingPathComponent("cache"),
            baseSupportDirectory: tempDir.appendingPathComponent("support"),
            now: { clock.now() }
        )

        let plainTrack = Track(id: "t-plain", name: "Plain", artist: "Artist")
        let syncedTrack = Track(id: "t-synced", name: "Synced", artist: "Artist")

        let plainDoc = LyricsDocument(
            trackID: plainTrack.id,
            trackName: plainTrack.name,
            artistName: plainTrack.artist,
            provider: .lrclib,
            kind: .plain,
            lines: [],
            plainText: "Unsynced text",
            fetchedAt: clock.now()
        )
        let syncedDoc = LyricsDocument(
            trackID: syncedTrack.id,
            trackName: syncedTrack.name,
            artistName: syncedTrack.artist,
            provider: .lrclib,
            kind: .synced,
            lines: [LyricLine(time: 1.0, text: "Synced text")],
            fetchedAt: clock.now()
        )

        await cache.saveLyrics(plainDoc, for: plainTrack)
        await cache.saveLyrics(syncedDoc, for: syncedTrack)

        // After 25 hours: plain expires (24h TTL), synced remains valid (30d TTL).
        clock.advance(by: 25 * 3600)
        let loadedPlain = await cache.loadLyrics(for: plainTrack)
        let loadedSynced = await cache.loadLyrics(for: syncedTrack)
        XCTAssertNil(loadedPlain)
        XCTAssertNotNil(loadedSynced)

        // After 30 days total: synced also expires.
        clock.advance(by: 30 * 24 * 3600)
        let expiredSynced = await cache.loadLyrics(for: syncedTrack)
        XCTAssertNil(expiredSynced)
    }

    func testLyricsCacheEnforcesDiskCacheCapByEvictingOldestFiles() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cacheRoot = tempDir.appendingPathComponent("cache")
        let lyricsDir = cacheRoot.appendingPathComponent("lyrics", isDirectory: true)
        let cache = LyricsCache(
            baseCacheDirectory: cacheRoot,
            baseSupportDirectory: tempDir.appendingPathComponent("support"),
            maxMemoryEntries: 10,
            maxDiskEntries: 3
        )

        let tracks = (1...5).map { Track(id: "disk-\($0)", name: "Song \($0)", artist: "Artist") }
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        for (index, track) in tracks.enumerated() {
            let doc = LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .lrclib,
                kind: .synced,
                lines: [LyricLine(time: 1.0, text: track.name)]
            )
            await cache.saveLyrics(doc, for: track)
            // Assign strictly increasing modification dates so eviction order is 100% deterministic.
            let url = lyricsDir.appendingPathComponent("\(track.diskCacheKey).json")
            try FileManager.default.setAttributes(
                [.modificationDate: baseDate.addingTimeInterval(Double(index) * 10)],
                ofItemAtPath: url.path
            )
        }

        let diskCount = await cache.cachedTrackCount()
        XCTAssertEqual(diskCount, 3)

        // Oldest two (tracks[0], tracks[1]) must be evicted; newest three (tracks[2], tracks[3], tracks[4]) retained.
        let t0 = await cache.loadLyrics(for: tracks[0])
        let t1 = await cache.loadLyrics(for: tracks[1])
        let t2 = await cache.loadLyrics(for: tracks[2])
        let t3 = await cache.loadLyrics(for: tracks[3])
        let t4 = await cache.loadLyrics(for: tracks[4])
        XCTAssertNil(t0)
        XCTAssertNil(t1)
        XCTAssertEqual(t2?.trackName, "Song 3")
        XCTAssertEqual(t3?.trackName, "Song 4")
        XCTAssertEqual(t4?.trackName, "Song 5")
    }

    func testLyricsCacheEnforcesInMemoryLRUBoundWhileKeepingDiskCache() async {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cache = LyricsCache(
            baseCacheDirectory: tempDir.appendingPathComponent("cache"),
            baseSupportDirectory: tempDir.appendingPathComponent("support"),
            maxMemoryEntries: 2
        )

        let tracks = (1...3).map { Track(id: "t\($0)", name: "Song \($0)", artist: "Artist") }
        for track in tracks {
            let doc = LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .lrclib,
                kind: .synced,
                lines: [LyricLine(time: 1.0, text: track.name)]
            )
            await cache.saveLyrics(doc, for: track)
        }

        let inMemory = await cache.inMemoryEntryCount
        let onDisk = await cache.cachedTrackCount()
        XCTAssertEqual(inMemory, 2)
        XCTAssertEqual(onDisk, 3)

        // Evicted first track still loads cleanly from disk.
        let reloaded = await cache.loadLyrics(for: tracks[0])
        XCTAssertEqual(reloaded?.trackName, "Song 1")
    }

    // MARK: - Settings & Model Invariants

    func testSpotifyDurationNormalization() {
        // Normal Spotify ms value (3m 45s = 225000 ms)
        XCTAssertEqual(AppleEventSpotifyBridge.normalizeDuration(225_000, position: 40), 225.0, accuracy: 0.01)
        // Defensive fallback if a future client ever reports seconds directly
        XCTAssertEqual(AppleEventSpotifyBridge.normalizeDuration(225, position: 40), 225.0, accuracy: 0.01)
    }

    func testAppSettingsClampsBackdropOpacityAndOverlayWidth() throws {
        let low = AppSettings(backdropOpacity: -1.0, maxOverlayWidth: 100)
        XCTAssertEqual(low.backdropOpacity, 0.2, accuracy: 0.001)
        XCTAssertEqual(low.maxOverlayWidth, 420, accuracy: 0.001)

        let high = AppSettings(backdropOpacity: 5.0, maxOverlayWidth: 5000)
        XCTAssertEqual(high.backdropOpacity, 0.95, accuracy: 0.001)
        XCTAssertEqual(high.maxOverlayWidth, 1400, accuracy: 0.001)

        let outOfRangeJSON = """
        {
            "backdropOpacity": 0.01,
            "maxOverlayWidth": 9999
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(AppSettings.self, from: outOfRangeJSON)
        XCTAssertEqual(decoded.backdropOpacity, 0.2, accuracy: 0.001)
        XCTAssertEqual(decoded.maxOverlayWidth, 1400, accuracy: 0.001)

        XCTAssertEqual(LyricsProviderID.allCases, [.lrclib, .netease, .kugou, .local])
        XCTAssertEqual(ProviderPreference.allCases, [.auto, .neteaseFirst, .kugouFirst, .lrclibOnly])
        XCTAssertEqual(ProviderPreference.auto.providerOrder, [.lrclib, .netease, .kugou])
        XCTAssertEqual(ProviderPreference.neteaseFirst.providerOrder, [.netease, .kugou, .lrclib])
        XCTAssertEqual(ProviderPreference.kugouFirst.providerOrder, [.kugou, .netease, .lrclib])
        XCTAssertEqual(ProviderPreference.lrclibOnly.providerOrder, [.lrclib])
    }

    func testAppSettingsMigratesLegacyV01AccentColorSafely() throws {
        let legacyJSON = """
        {
            "isOverlayVisible": true,
            "isClickThroughLocked": false,
            "hideWhenPaused": false,
            "showOverFullscreen": true,
            "displayMode": "dualLine",
            "backdropStyle": "frostedPill",
            "showTranslation": true,
            "fontSize": 32,
            "backdropOpacity": 0.65,
            "maxOverlayWidth": 820,
            "accentColor": "mintGreen",
            "providerPreference": "auto"
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
        XCTAssertEqual(decoded.fontSize, 32)
        XCTAssertEqual(decoded.primaryColor, AccentColorPreset.mintGreen.rgba)
        XCTAssertEqual(decoded.fontFamily, .rounded)
        XCTAssertEqual(decoded.fontWeight, .semibold)
        XCTAssertEqual(decoded.secondaryColor, .softSecondary)
    }

    func testLyricsStylePresetsApplyMatchToleranceRestoreDefaultsAndCodableCompatibility() throws {
        XCTAssertEqual(
            LyricsStylePreset.allCases,
            [.frostedGlass, .cinemaSubtitle, .minimalFloat, .warmVinyl, .coolMist, .lightFrosted]
        )

        // Default AppSettings matches `.frostedGlass` optical glass out of the box.
        let fresh = AppSettings()
        XCTAssertEqual(fresh.matchingStylePreset, .frostedGlass)
        XCTAssertEqual(fresh.backdropOpacity, 0.68, accuracy: 0.001)
        XCTAssertEqual(fresh.secondaryColor, RGBAColor(red: 1, green: 1, blue: 1, alpha: 0.76))

        // Verify calibrated visual specs for all 5 presets, apply/match round-trip, and non-visual preservation.
        for preset in LyricsStylePreset.allCases {
            var settings = AppSettings(
                isOverlayVisible: false,
                isClickThroughLocked: false,
                hideWhenPaused: true,
                showOverFullscreen: false,
                displayMode: .singleLine,
                showTranslation: false,
                maxOverlayWidth: 960,
                providerPreference: .neteaseFirst,
                autoCheckUpdates: false
            )
            settings.apply(preset: preset)

            XCTAssertEqual(settings.backdropStyle, preset.backdropStyle)
            XCTAssertEqual(settings.textEffect, preset.textEffect)
            XCTAssertEqual(settings.fontFamily, preset.fontFamily)
            XCTAssertEqual(settings.fontWeight, preset.fontWeight)
            XCTAssertEqual(settings.fontSize, preset.fontSize, accuracy: 0.001)
            XCTAssertEqual(settings.backdropOpacity, preset.backdropOpacity, accuracy: 0.001)
            XCTAssertEqual(settings.primaryColor, preset.primaryColor)
            XCTAssertEqual(settings.secondaryColor, preset.secondaryColor)
            XCTAssertEqual(settings.matchingStylePreset, preset)

            // Non-visual settings must be preserved across apply(preset:).
            XCTAssertFalse(settings.isOverlayVisible)
            XCTAssertFalse(settings.isClickThroughLocked)
            XCTAssertTrue(settings.hideWhenPaused)
            XCTAssertFalse(settings.showOverFullscreen)
            XCTAssertEqual(settings.displayMode, .singleLine)
            XCTAssertFalse(settings.showTranslation)
            XCTAssertEqual(settings.maxOverlayWidth, 960)
            XCTAssertEqual(settings.providerPreference, .neteaseFirst)
            XCTAssertFalse(settings.autoCheckUpdates)

            // Float tolerance (<= 0.01) on opacity and color channels still matches preset.
            var slightlyJittered = settings
            slightlyJittered.backdropOpacity = preset.backdropOpacity + 0.005
            slightlyJittered.primaryColor = RGBAColor(
                red: max(0, preset.primaryColor.red - 0.005),
                green: preset.primaryColor.green,
                blue: preset.primaryColor.blue,
                alpha: preset.primaryColor.alpha
            )
            slightlyJittered.secondaryColor = RGBAColor(
                red: preset.secondaryColor.red,
                green: preset.secondaryColor.green,
                blue: preset.secondaryColor.blue,
                alpha: min(1, preset.secondaryColor.alpha + 0.005)
            )
            XCTAssertEqual(slightlyJittered.matchingStylePreset, preset)

            // Larger visual change breaks preset match.
            var modifiedOpacity = settings
            modifiedOpacity.backdropOpacity = preset.backdropOpacity > 0.5 ? 0.25 : 0.90
            XCTAssertNil(modifiedOpacity.matchingStylePreset)

            var modifiedSize = settings
            modifiedSize.fontSize = preset.fontSize + 4
            XCTAssertNil(modifiedSize.matchingStylePreset)

            var modifiedColor = settings
            modifiedColor.primaryColor = RGBAColor(red: 0.1, green: 0.2, blue: 0.3, alpha: 1.0)
            XCTAssertNil(modifiedColor.matchingStylePreset)
        }

        // Spot-check key visual specs of individual presets.
        XCTAssertEqual(LyricsStylePreset.cinemaSubtitle.backdropStyle, .shadowTextOnly)
        XCTAssertEqual(LyricsStylePreset.cinemaSubtitle.textEffect, .crispOutline)
        XCTAssertEqual(LyricsStylePreset.cinemaSubtitle.fontSize, 26)
        XCTAssertEqual(LyricsStylePreset.minimalFloat.fontFamily, .pingFang)
        XCTAssertEqual(LyricsStylePreset.minimalFloat.fontSize, 23)
        XCTAssertEqual(LyricsStylePreset.warmVinyl.fontFamily, .serif)
        XCTAssertEqual(LyricsStylePreset.warmVinyl.backdropOpacity, 0.76, accuracy: 0.001)
        XCTAssertEqual(LyricsStylePreset.coolMist.backdropOpacity, 0.60, accuracy: 0.001)

        // restoreDefaultAppearance resets visual/layout defaults without clobbering behavior/system preferences.
        var customized = AppSettings(
            isOverlayVisible: true,
            isClickThroughLocked: false,
            hideWhenPaused: true,
            showOverFullscreen: false,
            displayMode: .singleLine,
            showTranslation: false,
            maxOverlayWidth: 1120,
            providerPreference: .lrclibOnly,
            autoCheckUpdates: false
        )
        customized.apply(preset: .warmVinyl)
        XCTAssertEqual(customized.matchingStylePreset, .warmVinyl)

        customized.restoreDefaultAppearance()
        XCTAssertEqual(customized.matchingStylePreset, .frostedGlass)
        XCTAssertEqual(customized.displayMode, .dualLine)
        XCTAssertTrue(customized.showTranslation)
        XCTAssertEqual(customized.maxOverlayWidth, AppSettings.defaultOverlayWidth)
        XCTAssertFalse(customized.isClickThroughLocked)
        XCTAssertTrue(customized.hideWhenPaused)
        XCTAssertFalse(customized.showOverFullscreen)
        XCTAssertEqual(customized.providerPreference, .lrclibOnly)
        XCTAssertFalse(customized.autoCheckUpdates)

        // UserDefaults Codable round-trip compatibility for saved preset settings + legacy v0.2 JSON.
        let suiteName = "com.lyrift.coretests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var saved = AppSettings()
        saved.apply(preset: .coolMist)
        saved.save(to: defaults)

        let reloaded = AppSettings.load(from: defaults)
        XCTAssertEqual(reloaded, saved)
        XCTAssertEqual(reloaded.matchingStylePreset, .coolMist)

        // Existing v0.2 UserDefaults JSON decodes cleanly and retains saved values.
        let v02JSON = """
        {
            "isOverlayVisible": true,
            "isClickThroughLocked": true,
            "hideWhenPaused": false,
            "showOverFullscreen": true,
            "displayMode": "dualLine",
            "backdropStyle": "frostedPill",
            "textEffect": "softShadow",
            "showTranslation": true,
            "fontFamily": "rounded",
            "fontWeight": "semibold",
            "fontSize": 24,
            "backdropOpacity": 0.72,
            "maxOverlayWidth": 780,
            "primaryColor": {"red": 1, "green": 1, "blue": 1, "alpha": 1},
            "secondaryColor": {"red": 1, "green": 1, "blue": 1, "alpha": 0.74},
            "providerPreference": "auto",
            "autoCheckUpdates": true
        }
        """.data(using: .utf8)!
        let decodedV02 = try JSONDecoder().decode(AppSettings.self, from: v02JSON)
        XCTAssertEqual(decodedV02.backdropOpacity, 0.72, accuracy: 0.001)
        XCTAssertEqual(decodedV02.secondaryColor.alpha, 0.74, accuracy: 0.001)
        XCTAssertNil(decodedV02.matchingStylePreset)
    }

    // MARK: - Track Subtitle Stripping & Search Title Variants

    func testTrackStrippedSubtitleNameAndSearchTitleVariants() {
        let sunny = Track(id: "s1", name: "晴天 (Sunny Day)", artist: "Jay Chou")
        XCTAssertEqual(sunny.cleanedName, "晴天 (Sunny Day)")
        XCTAssertEqual(sunny.strippedSubtitleName, "晴天")
        XCTAssertEqual(sunny.searchTitleVariants, ["晴天 (Sunny Day)", "晴天"])

        let arcane = Track(
            id: "s2",
            name: "孤勇者 (《英雄联盟：双城之战》动画剧集中文主题曲)",
            artist: "Eason Chan"
        )
        XCTAssertEqual(arcane.strippedSubtitleName, "孤勇者")
        XCTAssertEqual(
            arcane.searchTitleVariants,
            ["孤勇者 (《英雄联盟：双城之战》动画剧集中文主题曲)", "孤勇者"]
        )

        let fullWidthOST = Track(
            id: "s2b",
            name: "孤勇者（《英雄联盟：双城之战》动画剧集中文主题曲）",
            artist: "陈奕迅"
        )
        XCTAssertEqual(fullWidthOST.strippedSubtitleName, "孤勇者")

        let squareChinese = Track(id: "s2c", name: "晴天【影视原声】", artist: "周杰伦")
        XCTAssertEqual(squareChinese.strippedSubtitleName, "晴天")

        let yoasobi = Track(id: "s3", name: "夜に駆ける - Racing into the Night", artist: "YOASOBI")
        XCTAssertEqual(yoasobi.strippedSubtitleName, "夜に駆ける")
        XCTAssertEqual(yoasobi.searchTitleVariants, ["夜に駆ける - Racing into the Night", "夜に駆ける"])

        let enDash = Track(id: "s3b", name: "夜に駆ける – Racing into the Night", artist: "YOASOBI")
        XCTAssertEqual(enDash.strippedSubtitleName, "夜に駆ける")

        let traditional = Track(id: "s4", name: "說好不哭", artist: "周杰倫")
        XCTAssertEqual(traditional.strippedSubtitleName, "說好不哭")
        XCTAssertEqual(traditional.searchTitleVariants, ["說好不哭", "说好不哭"])

        let traditionalWithSubtitle = Track(id: "s4b", name: "說好不哭 (Won't Cry)", artist: "Jay Chou")
        XCTAssertEqual(traditionalWithSubtitle.strippedSubtitleName, "說好不哭")
        XCTAssertEqual(
            traditionalWithSubtitle.searchTitleVariants,
            ["說好不哭 (Won't Cry)", "說好不哭", "说好不哭 (Won't Cry)", "说好不哭"]
        )

        // cleanedName MUST still preserve "(Without You)", while strippedSubtitleName strips it as a fallback variant.
        let withoutYou = Track(id: "s5", name: "Love (Without You)", artist: "Artist")
        XCTAssertEqual(withoutYou.cleanedName, "Love (Without You)")
        XCTAssertEqual(withoutYou.strippedSubtitleName, "Love")
        XCTAssertEqual(withoutYou.searchTitleVariants, ["Love (Without You)", "Love"])

        // Guardrail: never strip when fewer than 2 non-whitespace characters would remain.
        let singleCharCJK = Track(id: "s6", name: "我 (电影版)", artist: "Artist")
        XCTAssertEqual(singleCharCJK.strippedSubtitleName, "我 (电影版)")

        let singleCharDash = Track(id: "s7", name: "A - Extended Version", artist: "Artist")
        XCTAssertEqual(singleCharDash.strippedSubtitleName, "A - Extended Version")
    }

    // MARK: - Matcher: Romanization, Aliases & 5.5s Cross-Script Tolerance

    func testMatcherRomanizationMatchesChineseAndJapaneseArtists() {
        XCTAssertEqual(LyricsMatcher.romanize("毛不易"), "mao bu yi")
        XCTAssertEqual(LyricsMatcher.romanize("周杰伦"), "zhou jie lun")
        XCTAssertEqual(LyricsMatcher.romanize("米津玄師"), "mi jin xuan shi")
        XCTAssertEqual(LyricsMatcher.romanize("宇多田ヒカル"), "yu duo tian hikaru")

        // Mao Buyi vs 毛不易 matches strongly even without duration.
        let maoTrack = Track(id: "r1", name: "消愁", artist: "Mao Buyi", duration: 0)
        let maoScore = LyricsMatcher.scoreCandidate(
            track: maoTrack,
            candidateTitle: "消愁",
            candidateArtist: "毛不易",
            candidateDuration: nil,
            hasSyncedLyrics: true
        )
        XCTAssertGreaterThanOrEqual(maoScore, 0.90)

        // Hikaru Utada vs 宇多田ヒカル matches strongly even without duration.
        let utadaTrack = Track(id: "r2", name: "First Love", artist: "Hikaru Utada", duration: 0)
        let utadaScore = LyricsMatcher.scoreCandidate(
            track: utadaTrack,
            candidateTitle: "First Love",
            candidateArtist: "宇多田ヒカル",
            candidateDuration: nil,
            hasSyncedLyrics: true
        )
        XCTAssertGreaterThanOrEqual(utadaScore, 0.80)
    }

    func testMatcherSupportsCandidateAliasesAndWidenedCrossScriptDurationGuardrail() {
        // NetEase title alias ("Racing Into the Night") matches English Spotify title.
        let racingTrack = Track(id: "a1", name: "Racing into the Night", artist: "YOASOBI", duration: 261)
        let aliasTitleScore = LyricsMatcher.scoreCandidate(
            track: racingTrack,
            candidateTitle: "夜に駆ける",
            candidateArtist: "YOASOBI",
            candidateDuration: 261,
            hasSyncedLyrics: true,
            candidateTitleAliases: ["Racing Into the Night"]
        )
        XCTAssertGreaterThanOrEqual(aliasTitleScore, 1.0)

        // NetEase artist alias ("Jay Chou") matches even if duration is missing or off by > 5.5s.
        let jayAliasTrack = Track(id: "a2", name: "晴天", artist: "Jay Chou", duration: 269)
        let aliasArtistScore = LyricsMatcher.scoreCandidate(
            track: jayAliasTrack,
            candidateTitle: "晴天",
            candidateArtist: "周杰伦",
            candidateDuration: 280,
            hasSyncedLyrics: true,
            candidateArtistAliases: ["Jay Chou"]
        )
        XCTAssertGreaterThanOrEqual(aliasArtistScore, 0.90)

        // Cross-script artist without alias ("Jay Chou" vs "周杰伦") passes at Δ = 4.0s (<= 5.5s).
        let delta4sScore = LyricsMatcher.scoreCandidate(
            track: Track(id: "a3", name: "晴天 (Sunny Day)", artist: "Jay Chou", duration: 269),
            candidateTitle: "晴天",
            candidateArtist: "周杰伦",
            candidateDuration: 273,
            hasSyncedLyrics: true
        )
        XCTAssertGreaterThanOrEqual(delta4sScore, 0.70)

        // Same-title different-artist STILL rejected when Δ > 5.5s (e.g. 6.0s) or duration missing.
        let delta6sRejected = LyricsMatcher.scoreCandidate(
            track: Track(id: "a4", name: "Stay", artist: "Rihanna", duration: 240),
            candidateTitle: "Stay",
            candidateArtist: "Zedd",
            candidateDuration: 246,
            hasSyncedLyrics: true
        )
        XCTAssertEqual(delta6sRejected, 0)

        let missingDurationCrossScriptRejected = LyricsMatcher.scoreCandidate(
            track: Track(id: "a5", name: "晴天", artist: "Jay Chou", duration: 269),
            candidateTitle: "晴天",
            candidateArtist: "周杰伦",
            candidateDuration: nil,
            hasSyncedLyrics: true
        )
        XCTAssertEqual(missingDurationCrossScriptRejected, 0)
    }

    // MARK: - KugouProvider Tests

    func testKugouProviderSearchDownloadBOMInstrumentalFallbackAndErrors() async throws {
        let token = UUID().uuidString
        defer { MockURLProtocol.unregister(token: token) }

        // 1. Search with durationMs, Base64 LRC download with UTF-8 BOM stripping.
        let bomLRC = "\u{FEFF}[00:28.50]故事的小黄花\n[00:32.00]从出生那年就飘着"
        let bomBase64 = Data(bomLRC.utf8).base64EncodedString()
        let captured = OSAllocatedUnfairLock(initialState: (searchURLs: [URL](), downloadURLs: [URL]()))

        MockURLProtocol.register(token: token) { request in
            let url = request.url!
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/search" {
                captured.withLock { $0.searchURLs.append(url) }
                let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
                let keyword = components?.queryItems?.first(where: { $0.name == "keyword" })?.value ?? ""
                // Only match title-only fallback ("晴天") after combined queries return empty.
                if keyword == "晴天" {
                    let json = """
                    {"status": 200, "errcode": 200, "candidates": [
                        {"id": "1001", "accesskey": "KEY_EMPTY", "song": "晴天", "singer": "周杰伦", "duration": 269000, "score": 60},
                        {"id": "1002", "accesskey": "KEY_OK", "song": "晴天", "singer": "周杰伦", "duration": 273000, "score": 55}
                    ]}
                    """
                    return (resp, Data(json.utf8))
                }
                return (resp, Data(#"{"status": 200, "candidates": []}"#.utf8))
            } else if url.path == "/download" {
                captured.withLock { $0.downloadURLs.append(url) }
                let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
                let id = components?.queryItems?.first(where: { $0.name == "id" })?.value ?? ""
                if id == "1001" {
                    // Top candidate has empty content -> must inspect next candidate (up to top 3).
                    return (resp, Data(#"{"status": 200, "content": ""}"#.utf8))
                }
                let json = #"{"status": 200, "content": "\#(bomBase64)", "fmt": "lrc", "charset": "utf8"}"#
                return (resp, Data(json.utf8))
            }
            return (resp, Data())
        }

        let provider = KugouProvider(session: MockURLProtocol.makeSession(token: token))
        let track = Track(id: "kg1", name: "晴天 (Sunny Day)", artist: "Jay Chou", duration: 269)
        let doc = try await provider.fetchLyrics(for: track)

        XCTAssertEqual(doc?.provider, .kugou)
        XCTAssertEqual(doc?.kind, .synced)
        XCTAssertEqual(doc?.lines.count, 2)
        XCTAssertEqual(doc?.lines.first?.text, "故事的小黄花")
        XCTAssertFalse(doc?.plainText?.contains("\u{FEFF}") ?? true)

        let reqSnapshot = captured.withLock { $0 }
        // Verify duration=269000 was sent on search requests and title-only fallback occurred.
        XCTAssertGreaterThanOrEqual(reqSnapshot.searchURLs.count, 3)
        for url in reqSnapshot.searchURLs {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.first(where: { $0.name == "ver" })?.value, "1")
            XCTAssertEqual(items.first(where: { $0.name == "man" })?.value, "yes")
            XCTAssertEqual(items.first(where: { $0.name == "client" })?.value, "pc")
            XCTAssertEqual(items.first(where: { $0.name == "duration" })?.value, "269000")
        }
        // Candidate 1001 tries fmt=krc then falls back to fmt=lrc (both empty), then candidate 1002 succeeds.
        XCTAssertEqual(reqSnapshot.downloadURLs.count, 3)

        // 2. Omit duration when track.duration <= 0 and detect pure instrumental placeholder.
        let instBase64 = Data("[00:00.00]纯音乐，请欣赏".utf8).base64EncodedString()
        let sawDurationParam = OSAllocatedUnfairLock(initialState: false)
        MockURLProtocol.register(token: token) { request in
            let url = request.url!
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/search" {
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                if items.contains(where: { $0.name == "duration" }) {
                    sawDurationParam.withLock { $0 = true }
                }
                let json = #"{"status": 200, "candidates": [{"id": "2001", "accesskey": "INST", "song": "Summer", "singer": "Joe Hisaishi", "duration": 180000, "score": 60}]}"#
                return (resp, Data(json.utf8))
            }
            let json = #"{"status": 200, "content": "\#(instBase64)"}"#
            return (resp, Data(json.utf8))
        }

        let instDoc = try await provider.fetchLyrics(for: Track(id: "kg2", name: "Summer", artist: "Joe Hisaishi", duration: 0))
        XCTAssertEqual(instDoc?.provider, .kugou)
        XCTAssertEqual(instDoc?.kind, .instrumental)
        XCTAssertEqual(instDoc?.lines, [])
        XCTAssertFalse(sawDurationParam.withLock { $0 })

        // 3. Throw LyricsProviderError on HTTP 500.
        MockURLProtocol.register(token: token) { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (resp, Data())
        }
        do {
            _ = try await provider.fetchLyrics(for: track)
            XCTFail("Expected Kugou HTTP 500 to throw")
        } catch let error as LyricsProviderError {
            XCTAssertEqual(error, .httpError(provider: .kugou, statusCode: 500))
        }
    }

    // MARK: - Upgraded NetEase & LRCLIB Tests

    func testNetEaseSendsCookieLimit15DecodesAliasesAndChecksTop4Candidates() async throws {
        let token = UUID().uuidString
        defer { MockURLProtocol.unregister(token: token) }

        let state = OSAllocatedUnfairLock(initialState: (sawCookie: false, sawLimit15: false, lyricIDs: [String]()))
        MockURLProtocol.register(token: token) { request in
            let url = request.url!
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if request.value(forHTTPHeaderField: "Cookie") == "os=pc; appver=2.9.7; channel=netease" {
                state.withLock { $0.sawCookie = true }
            }
            if url.path.contains("/api/search/get/web") {
                let bodyData: Data?
                if let direct = request.httpBody {
                    bodyData = direct
                } else if let stream = request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    var collected = Data()
                    var buffer = [UInt8](repeating: 0, count: 1024)
                    while stream.hasBytesAvailable {
                        let read = stream.read(&buffer, maxLength: buffer.count)
                        if read <= 0 { break }
                        collected.append(buffer, count: read)
                    }
                    bodyData = collected
                } else {
                    bodyData = nil
                }
                if let body = bodyData, let bodyStr = String(data: body, encoding: .utf8),
                   bodyStr.contains("limit=15")
                {
                    state.withLock { $0.sawLimit15 = true }
                }
                // Return 4 matching songs using alias/tns; only the 4th has synced lyrics.
                let json = """
                {"code": 200, "result": {"songs": [
                    {"id": 101, "name": "夜に駆ける", "duration": 261000, "alias": ["Racing Into the Night"], "artists": [{"name": "YOASOBI"}], "album": {"name": "THE BOOK"}},
                    {"id": 102, "name": "夜に駆ける", "duration": 261500, "tns": ["Racing Into the Night"], "artists": [{"name": "YOASOBI"}]},
                    {"id": 103, "name": "夜に駆ける", "duration": 262000, "alias": ["Racing Into the Night"], "artists": [{"name": "YOASOBI"}]},
                    {"id": 104, "name": "夜に駆ける", "duration": 262500, "alias": ["Racing Into the Night"], "artists": [{"name": "YOASOBI"}]}
                ]}}
                """
                return (resp, Data(json.utf8))
            } else {
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let id = items.first(where: { $0.name == "id" })?.value ?? ""
                state.withLock { $0.lyricIDs.append(id) }
                if id == "104" {
                    let json = #"{"code": 200, "lrc": {"lyric": "[00:05.00]沈むように溶けてゆくように"}}"#
                    return (resp, Data(json.utf8))
                }
                let json = #"{"code": 200, "lrc": {"lyric": ""}}"#
                return (resp, Data(json.utf8))
            }
        }

        let provider = NetEaseProvider(session: MockURLProtocol.makeSession(token: token))
        let track = Track(id: "ne1", name: "Racing into the Night", artist: "YOASOBI", duration: 261)
        let doc = try await provider.fetchLyrics(for: track)

        XCTAssertEqual(doc?.provider, .netease)
        XCTAssertEqual(doc?.kind, .synced)
        XCTAssertEqual(doc?.lines.first?.text, "沈むように溶けてゆくように")

        let snapshot = state.withLock { $0 }
        XCTAssertTrue(snapshot.sawCookie)
        XCTAssertTrue(snapshot.sawLimit15)
        XCTAssertEqual(snapshot.lyricIDs.count, 4)
        XCTAssertEqual(Set(snapshot.lyricIDs), Set(["101", "102", "103", "104"]))

        // Verify artist.alias ("Jay Chou") ranks 周杰伦 without needing tight duration.
        let jaySongJSON = """
        {"id": 186016, "name": "晴天", "duration": 280000, "artists": [{"name": "周杰伦", "alias": ["Jay Chou"]}]}
        """
        let jaySong = try JSONDecoder().decode(NetEaseSong.self, from: Data(jaySongJSON.utf8))
        let ranked = NetEaseProvider.rankSongs(
            [jaySong],
            for: Track(id: "ne-jay", name: "晴天", artist: "Jay Chou", duration: 269)
        )
        XCTAssertEqual(ranked.map(\.id), [186016])
    }

    func testLRCLIBFallsBackThroughTitleVariantsAndTitleOnlyWithGuardrails() async throws {
        let token = UUID().uuidString
        defer { MockURLProtocol.unregister(token: token) }

        let queries = OSAllocatedUnfairLock(initialState: [String]())
        MockURLProtocol.register(token: token) { request in
            let url = request.url!
            if url.path == "/api/get" {
                let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
                return (resp, Data())
            }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let trackName = items.first(where: { $0.name == "track_name" })?.value
            let artistName = items.first(where: { $0.name == "artist_name" })?.value
            let q = items.first(where: { $0.name == "q" })?.value
            queries.withLock { $0.append("\(trackName ?? "")|\(artistName ?? "")|\(q ?? "")") }

            // Return synced record only on simplified title-only fallback `track_name=说好不哭`.
            if trackName == "说好不哭" && artistName == nil {
                let json = """
                [{"id": 9001, "trackName": "说好不哭", "artistName": "周杰伦", "duration": 225, "instrumental": false, "syncedLyrics": "[00:10.00]没有了联络 后来的生活"}]
                """
                return (resp, Data(json.utf8))
            }
            return (resp, Data("[]".utf8))
        }

        let provider = LRCLIBProvider(session: MockURLProtocol.makeSession(token: token))
        let track = Track(id: "lrc-trad", name: "說好不哭 (Won't Cry)", artist: "Jay Chou", duration: 222)
        let doc = try await provider.fetchLyrics(for: track)

        XCTAssertEqual(doc?.provider, .lrclib)
        XCTAssertEqual(doc?.kind, .synced)
        XCTAssertEqual(doc?.lines.first?.text, "没有了联络 后来的生活")
        XCTAssertTrue(queries.withLock { $0.contains("说好不哭||") })
    }

    // MARK: - LyricsService 3-Provider Lookup, Manual Candidate Search & Selection

    func testLyricsServiceThreeProviderLookupFallsBackToKugou() async {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let track = Track(id: "sp:track:jay-kugou", name: "晴天", artist: "Jay Chou", duration: 269)
        let kugouDoc = LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .kugou,
            kind: .synced,
            lines: [LyricLine(time: 28.0, text: "故事的小黄花")]
        )

        let lrclib = StubLyricsProvider(id: .lrclib) { _ in nil }
        let netease = StubLyricsProvider(id: .netease) { _ in nil }
        let kugou = StubLyricsProvider(id: .kugou) { _ in kugouDoc }

        let cache = LyricsCache(
            baseCacheDirectory: tempDir.appendingPathComponent("cache"),
            baseSupportDirectory: tempDir.appendingPathComponent("support")
        )
        let service = LyricsService(providers: [lrclib, netease, kugou], cache: cache)

        let result = await service.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(result.status, .found(kugouDoc, fromCache: false))
        XCTAssertEqual(result.document?.provider, .kugou)
        XCTAssertEqual(lrclib.callCount, 1)
        XCTAssertEqual(netease.callCount, 1)
        XCTAssertEqual(kugou.callCount, 1)
    }

    func testLyricsServiceSearchCandidatesAggregatesSortsAndSelectCandidatePersistsUserSelection() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clock = TestClock()
        let cache = LyricsCache(
            baseCacheDirectory: tempDir.appendingPathComponent("cache"),
            baseSupportDirectory: tempDir.appendingPathComponent("support"),
            now: { clock.now() }
        )

        let track = Track(id: "sp:track:picker", name: "晴天", artist: "Jay Chou", duration: 269)

        let lrcPlainRecord = LRCLIBRecord(
            id: 50,
            trackName: "晴天",
            artistName: "周杰伦",
            albumName: "叶惠美",
            duration: 269,
            instrumental: false,
            plainLyrics: "故事的小黄花",
            syncedLyrics: nil
        )
        let lrcSyncedRecord = LRCLIBRecord(
            id: 51,
            trackName: "晴天",
            artistName: "周杰伦",
            albumName: "叶惠美",
            duration: 269,
            instrumental: false,
            plainLyrics: nil,
            syncedLyrics: "[00:28.00]故事的小黄花"
        )

        let kugouCandidate = LyricsSearchCandidate(
            id: "kugou:99:KEY",
            provider: .kugou,
            title: "晴天",
            artist: "周杰伦",
            album: nil,
            duration: 269,
            hasSyncedLyrics: true,
            score: 1.15,
            payload: .kugou(id: "99", accesskey: "KEY")
        )
        let neteaseCandidate = LyricsSearchCandidate(
            id: "netease:186016",
            provider: .netease,
            title: "晴天",
            artist: "周杰伦",
            album: "叶惠美",
            duration: 269,
            hasSyncedLyrics: nil,
            score: 1.20,
            payload: .netease(songID: 186016)
        )

        let lrclib = StubLyricsProvider(
            id: .lrclib,
            handler: { _ in nil },
            searchHandler: { _, _ in
                [
                    LyricsSearchCandidate(
                        id: "lrclib:50",
                        provider: .lrclib,
                        title: "晴天",
                        artist: "周杰伦",
                        album: "叶惠美",
                        duration: 269,
                        hasSyncedLyrics: false,
                        score: 0.90,
                        payload: .lrclib(lrcPlainRecord)
                    ),
                    LyricsSearchCandidate(
                        id: "lrclib:51",
                        provider: .lrclib,
                        title: "晴天",
                        artist: "周杰伦",
                        album: "叶惠美",
                        duration: 269,
                        hasSyncedLyrics: true,
                        score: 1.05,
                        payload: .lrclib(lrcSyncedRecord)
                    )
                ]
            }
        )
        let netease = StubLyricsProvider(
            id: .netease,
            handler: { _ in nil },
            searchHandler: { _, _ in [neteaseCandidate] },
            candidateFetchHandler: { _, tr in
                LyricsDocument(
                    trackID: tr.id,
                    trackName: tr.name,
                    artistName: tr.artist,
                    provider: .netease,
                    kind: .synced,
                    lines: [LyricLine(time: 28.0, text: "故事的小黄花", translation: "Yellow flower")],
                    fetchedAt: clock.now()
                )
            }
        )
        let kugou = StubLyricsProvider(
            id: .kugou,
            handler: { _ in nil },
            searchHandler: { _, _ in [kugouCandidate] },
            candidateFetchHandler: { _, tr in
                LyricsDocument(
                    trackID: tr.id,
                    trackName: tr.name,
                    artistName: tr.artist,
                    provider: .kugou,
                    kind: .plain,
                    lines: [],
                    plainText: "User selected Kugou plain lyrics",
                    fetchedAt: clock.now()
                )
            }
        )

        let service = LyricsService(providers: [lrclib, netease, kugou], cache: cache)

        // First record a negative cache entry to ensure selectCandidate clears it.
        let notFound = await service.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(notFound.status, .notFound)

        // Aggregate manual search candidates concurrently across all 3 providers.
        let searchResult = await service.searchCandidates(query: "晴天 周杰伦", for: track, preference: .auto)
        XCTAssertNil(searchResult.errorMessage)
        // Sorted synced-first (true -> nil -> false), then score descending:
        // kugou (true, 1.15) -> lrclib:51 (true, 1.05) -> netease (nil, 1.20) -> lrclib:50 (false, 0.90)
        XCTAssertEqual(
            searchResult.candidates.map(\.id),
            ["kugou:99:KEY", "lrclib:51", "netease:186016", "lrclib:50"]
        )

        // Select the Kugou plain candidate -> persists isUserSelected == true, clears negative cache,
        // stays compatible with EVERY ProviderPreference, and retains syncedTTL (30 days) even for plain lyrics!
        let selected = try await service.selectCandidate(kugouCandidate, for: track)
        XCTAssertTrue(selected.isUserSelected)
        XCTAssertEqual(selected.provider, .kugou)

        // Advance past plainTTL (24h) — user-selected plain doc MUST NOT expire!
        clock.advance(by: 48 * 3600)

        for preference in ProviderPreference.allCases {
            let loaded = await service.fetchLyrics(for: track, preference: preference)
            XCTAssertEqual(loaded.document, selected, "Expected user-selected doc to survive preference \(preference)")
            XCTAssertTrue(loaded.fromCache)
        }
        // Providers were NOT called again after initial notFound fetch.
        XCTAssertEqual(lrclib.callCount, 1)
        XCTAssertEqual(netease.callCount, 1)
        XCTAssertEqual(kugou.callCount, 1)
    }

    func testLyricsDocumentBackwardCompatibleDecodeAndKugouLocalization() throws {
        // Legacy cached JSON without `isUserSelected` must decode with `isUserSelected == false`.
        let legacyJSON = """
        {
            "trackID": "sp:1",
            "trackName": "Song",
            "artistName": "Artist",
            "provider": "lrclib",
            "kind": "synced",
            "lines": [{"time": 1.0, "text": "Hello"}],
            "lrcOffset": 0,
            "fetchedAt": "2025-01-01T00:00:00Z"
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(LyricsDocument.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decoded.isUserSelected)

        // Verify ProviderPreference `.kugouFirst` Codable round-trip.
        let settings = AppSettings(providerPreference: .kugouFirst)
        let encodedSettings = try JSONEncoder().encode(settings)
        let decodedSettings = try JSONDecoder().decode(AppSettings.self, from: encodedSettings)
        XCTAssertEqual(decodedSettings.providerPreference, .kugouFirst)

        // Verify bilingual localization for new provider, preference, and manual picker keys.
        func collectNewStrings() -> [String] {
            [
                L10n.Providers.kugou,
                L10n.Settings.providerAuto,
                L10n.Settings.providerKugouFirst,
                L10n.LyricsPicker.buttonHelp,
                L10n.LyricsPicker.title,
                L10n.LyricsPicker.searchPlaceholder,
                L10n.LyricsPicker.searchButton,
                L10n.LyricsPicker.searching,
                L10n.LyricsPicker.noResults,
                L10n.LyricsPicker.syncedBadge,
                L10n.LyricsPicker.plainBadge,
                L10n.LyricsPicker.instrumentalBadge,
                L10n.LyricsPicker.close,
                L10n.LyricsPicker.applyError
            ]
        }

        let en = L10n.withLanguage(.english) { collectNewStrings() }
        let zh = L10n.withLanguage(.simplifiedChinese) { collectNewStrings() }
        XCTAssertEqual(en.count, zh.count)
        for (enStr, zhStr) in zip(en, zh) {
            XCTAssertFalse(enStr.isEmpty)
            XCTAssertFalse(zhStr.isEmpty)
            XCTAssertNotEqual(enStr, zhStr)
            XCTAssertFalse(enStr.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }, "Unexpected CJK in EN: \(enStr)")
            XCTAssertTrue(zhStr.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }, "Expected CJK in ZH: \(zhStr)")
        }
    }

    func testConcreteProvidersSearchCandidatesAndSelectCandidateEndToEnd() async throws {
        let token = UUID().uuidString
        defer { MockURLProtocol.unregister(token: token) }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let kugouBase64 = Data("[00:12.00]Kugou synced line".utf8).base64EncodedString()
        MockURLProtocol.register(token: token) { request in
            let url = request.url!
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.host {
            case "lrclib.net":
                let json = """
                [{"id": 77, "trackName": "Lemon", "artistName": "Kenshi Yonezu", "albumName": "STRAY SHEEP", "duration": 255, "instrumental": false, "syncedLyrics": "[00:01.00]LRCLIB Lemon"}]
                """
                return (resp, Data(json.utf8))
            case "music.163.com":
                if url.path.contains("/api/search/get/web") {
                    let json = """
                    {"code": 200, "result": {"songs": [{"id": 536622304, "name": "Lemon", "duration": 255000, "artists": [{"name": "米津玄師", "alias": ["Kenshi Yonezu"]}], "album": {"name": "Lemon"}}]}}
                    """
                    return (resp, Data(json.utf8))
                } else {
                    let json = #"{"code": 200, "lrc": {"lyric": "[00:01.00]NetEase Lemon"}, "tlyric": {"lyric": "[00:01.00]网易云翻译"}}"#
                    return (resp, Data(json.utf8))
                }
            case "lyrics.kugou.com":
                if url.path == "/search" {
                    let json = """
                    {"status": 200, "candidates": [{"id": "88", "accesskey": "KGKEY", "song": "Lemon", "singer": "米津玄師", "duration": 255000, "score": 60}]}
                    """
                    return (resp, Data(json.utf8))
                } else {
                    let json = #"{"status": 200, "content": "\#(kugouBase64)"}"#
                    return (resp, Data(json.utf8))
                }
            default:
                return (resp, Data())
            }
        }

        let session = MockURLProtocol.makeSession(token: token)
        let cache = LyricsCache(
            baseCacheDirectory: tempDir.appendingPathComponent("cache"),
            baseSupportDirectory: tempDir.appendingPathComponent("support")
        )
        let service = LyricsService(
            providers: [
                LRCLIBProvider(session: session),
                NetEaseProvider(session: session),
                KugouProvider(session: session)
            ],
            cache: cache
        )

        let track = Track(id: "sp:e2e", name: "Lemon", artist: "Kenshi Yonezu", duration: 255)
        let (candidates, errorMessage) = await service.searchCandidates(query: "Lemon", for: track, preference: .auto)
        XCTAssertNil(errorMessage)
        XCTAssertEqual(candidates.count, 3)

        // Select each provider's candidate through `LyricsService.selectCandidate`.
        let lrcCandidate = try XCTUnwrap(candidates.first(where: { $0.provider == .lrclib }))
        let lrcDoc = try await service.selectCandidate(lrcCandidate, for: track)
        XCTAssertEqual(lrcDoc.provider, .lrclib)
        XCTAssertEqual(lrcDoc.lines.first?.text, "LRCLIB Lemon")
        XCTAssertTrue(lrcDoc.isUserSelected)

        let neCandidate = try XCTUnwrap(candidates.first(where: { $0.provider == .netease }))
        XCTAssertEqual(neCandidate.album, "Lemon")
        let neDoc = try await service.selectCandidate(neCandidate, for: track)
        XCTAssertEqual(neDoc.provider, .netease)
        XCTAssertEqual(neDoc.lines.first?.translation, "网易云翻译")
        XCTAssertTrue(neDoc.isUserSelected)

        let kgCandidate = try XCTUnwrap(candidates.first(where: { $0.provider == .kugou }))
        let kgDoc = try await service.selectCandidate(kgCandidate, for: track)
        XCTAssertEqual(kgDoc.provider, .kugou)
        XCTAssertEqual(kgDoc.lines.first?.text, "Kugou synced line")
        XCTAssertTrue(kgDoc.isUserSelected)

        // Verify LyricsCache compatibility for non-user-selected docs with `.kugouFirst` and `.neteaseFirst`.
        let autoKugou = LyricsDocument(
            trackID: "c1",
            trackName: "S",
            artistName: "A",
            provider: .kugou,
            kind: .synced,
            lines: [LyricLine(time: 1.0, text: "Line")],
            isUserSelected: false
        )
        XCTAssertTrue(LyricsCache.isCacheCompatible(autoKugou, with: .auto))
        XCTAssertTrue(LyricsCache.isCacheCompatible(autoKugou, with: .kugouFirst))
        XCTAssertFalse(LyricsCache.isCacheCompatible(autoKugou, with: .lrclibOnly))
        XCTAssertFalse(LyricsCache.isCacheCompatible(autoKugou, with: .neteaseFirst))

        let autoNetEase = LyricsDocument(
            trackID: "c2",
            trackName: "S",
            artistName: "A",
            provider: .netease,
            kind: .synced,
            lines: [LyricLine(time: 1.0, text: "Line")],
            isUserSelected: false
        )
        XCTAssertFalse(LyricsCache.isCacheCompatible(autoNetEase, with: .kugouFirst))
        XCTAssertTrue(LyricsCache.isCacheCompatible(autoNetEase, with: .neteaseFirst))
    }

    // MARK: - Lookup Completion, Deadlines and Ranking

    private func makeServiceCache(now: @escaping @Sendable () -> Date = Date.init) -> (LyricsCache, URL) {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        return (reopenServiceCache(in: tempDir, now: now), tempDir)
    }

    /// A new cache over the same files, as after relaunching the app.
    private func reopenServiceCache(in tempDir: URL, now: @escaping @Sendable () -> Date = Date.init) -> LyricsCache {
        LyricsCache(
            baseCacheDirectory: tempDir.appendingPathComponent("cache"),
            baseSupportDirectory: tempDir.appendingPathComponent("support"),
            now: now
        )
    }

    private func syncedDocument(for track: Track, provider: LyricsProviderID, sourceDuration: TimeInterval?) -> LyricsDocument {
        LyricsDocument(
            trackID: track.id, trackName: track.name, artistName: track.artist,
            provider: provider, kind: .synced, lines: [LyricLine(time: 1, text: "\(provider.rawValue) line")],
            sourceDuration: sourceDuration
        )
    }

    func testLookupReturnsAsSoonAsTopProviderHasDurationMatchedSyncedLyrics() async {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:early", name: "Early", artist: "Artist", duration: 200)
        let lrclibDoc = syncedDocument(for: track, provider: .lrclib, sourceDuration: 201)
        let lrclib = StubLyricsProvider(id: .lrclib) { _ in lrclibDoc }
        let slow = StubLyricsProvider(id: .netease) { _ in
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return nil
        }
        let service = LyricsService(providers: [lrclib, slow], cache: cache)

        let started = Date()
        let result = await service.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(result.document?.provider, .lrclib)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "Slower providers must be cancelled, not awaited")
    }

    func testLookupPrefersLyricsTimedAgainstTheSameRecording() async {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:edit", name: "Edit", artist: "Artist", duration: 200)
        let differentEdit = syncedDocument(for: track, provider: .lrclib, sourceDuration: 212)
        let sameEdit = syncedDocument(for: track, provider: .netease, sourceDuration: 201)
        let service = LyricsService(
            providers: [
                StubLyricsProvider(id: .lrclib) { _ in differentEdit },
                StubLyricsProvider(id: .netease) { _ in sameEdit }
            ],
            cache: cache
        )

        let result = await service.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(result.document?.provider, .netease, "A 12s longer edit drifts; the matching recording must win")
        XCTAssertEqual(LyricsService.durationTier(differentEdit, for: track), 2)
        XCTAssertEqual(LyricsService.durationTier(sameEdit, for: track), 0)
    }

    func testLookupDeadlinesReturnAvailableSyncedLyricsAndTimeOutHungProviders() async {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:deadline", name: "Deadline", artist: "Artist", duration: 200)
        let hung: @Sendable (Track) async throws -> LyricsDocument? = { _ in
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return nil
        }

        // Top provider hangs; a lower provider has synced lyrics of unknown duration -> soft deadline returns it.
        let unknownDuration = syncedDocument(for: track, provider: .netease, sourceDuration: nil)
        let softService = LyricsService(
            providers: [StubLyricsProvider(id: .lrclib, handler: hung), StubLyricsProvider(id: .netease) { _ in unknownDuration }],
            cache: cache,
            softDeadline: 0.15,
            hardDeadline: 3
        )
        var started = Date()
        let softResult = await softService.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(softResult.document?.provider, .netease)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)

        // Every provider hangs -> hard deadline reports a transient timeout that is never negatively cached.
        let hardService = LyricsService(
            providers: [StubLyricsProvider(id: .lrclib, handler: hung), StubLyricsProvider(id: .netease, handler: hung)],
            cache: cache,
            softDeadline: 0.1,
            hardDeadline: 0.3
        )
        let otherTrack = Track(id: "sp:track:deadline2", name: "Hung", artist: "Artist", duration: 200)
        started = Date()
        let hardResult = await hardService.fetchLyrics(for: otherTrack, preference: .auto)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        guard case let .failed(message) = hardResult.status else {
            return XCTFail("Expected .failed after the hard deadline, got \(hardResult.status)")
        }
        XCTAssertTrue(message.contains(LyricsProviderError.timedOut(provider: .lrclib).localizedDescription))
        let negativelyCached = await cache.isNegativelyCached(for: otherTrack, preference: .auto)
        XCTAssertFalse(negativelyCached)
    }

    func testPermanentProviderRejectionCombinedWithNotFoundIsCachedAsNotFound() async {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:reject", name: "Reject", artist: "Artist", duration: 200)

        let rejecting = LyricsService(
            providers: [
                StubLyricsProvider(id: .lrclib) { _ in nil },
                StubLyricsProvider(id: .netease) { _ in
                    throw LyricsProviderError.apiError(provider: .netease, code: -460, message: "Cheating")
                }
            ],
            cache: cache
        )
        let rejected = await rejecting.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(rejected.status, .notFound)
        let cachedNotFound = await cache.isNegativelyCached(for: track, preference: .auto)
        XCTAssertTrue(cachedNotFound)

        // A connectivity error alongside "not found" stays a retryable failure.
        let offline = LyricsService(
            providers: [
                StubLyricsProvider(id: .lrclib) { _ in nil },
                StubLyricsProvider(id: .netease) { _ in throw URLError(.notConnectedToInternet) }
            ],
            cache: cache
        )
        let otherTrack = Track(id: "sp:track:offline", name: "Offline", artist: "Artist", duration: 200)
        let offlineResult = await offline.fetchLyrics(for: otherTrack, preference: .auto)
        guard case .failed = offlineResult.status else {
            return XCTFail("Connectivity errors must surface as .failed, got \(offlineResult.status)")
        }
    }

    func testManualSelectionSurvivesCacheClearAndForcedRefreshUntilCleared() async throws {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:keep", name: "Keep", artist: "Artist", duration: 200)
        let automatic = syncedDocument(for: track, provider: .lrclib, sourceDuration: 200)
        let picked = syncedDocument(for: track, provider: .kugou, sourceDuration: 200)
        let candidate = LyricsSearchCandidate(
            id: "kugou:9:k", provider: .kugou, title: track.name, artist: track.artist,
            duration: 200, hasSyncedLyrics: true, score: 0.9, payload: .kugou(id: "9", accesskey: "k")
        )
        let service = LyricsService(
            providers: [
                StubLyricsProvider(id: .lrclib) { _ in automatic },
                StubLyricsProvider(id: .kugou, handler: { _ in nil }, candidateFetchHandler: { _, _ in picked })
            ],
            cache: cache
        )

        _ = try await service.selectCandidate(candidate, for: track)
        await service.clearCache()
        let afterClear = await service.fetchLyrics(for: track, preference: .auto, forceRefresh: true)
        XCTAssertEqual(afterClear.document?.provider, .kugou)
        XCTAssertEqual(afterClear.document?.isUserSelected, true)

        // A fresh cache instance (app relaunch) still finds the choice on disk.
        let relaunched = LyricsService(
            providers: [StubLyricsProvider(id: .lrclib) { _ in automatic }],
            cache: LyricsCache(
                baseCacheDirectory: tempDir.appendingPathComponent("cache"),
                baseSupportDirectory: tempDir.appendingPathComponent("support")
            )
        )
        let afterRelaunch = await relaunched.fetchLyrics(for: track, preference: .lrclibOnly)
        XCTAssertEqual(afterRelaunch.document?.provider, .kugou)

        await relaunched.clearUserSelection(for: track)
        let rematched = await relaunched.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(rematched.document?.provider, .lrclib)
        XCTAssertEqual(rematched.document?.isUserSelected, false)
    }

    // MARK: - Cache Reuse Across Provider Preferences and Partial Lookups

    private func offlineProviders() -> [StubLyricsProvider] {
        LyricsProviderID.allCases.map { id in
            StubLyricsProvider(id: id) { _ in throw URLError(.notConnectedToInternet) }
        }
    }

    func testFallbackProviderLyricsAreServedFromCacheForEveryPreferenceOrder() async {
        for preference in [ProviderPreference.auto, .neteaseFirst, .kugouFirst] {
            let (cache, tempDir) = makeServiceCache()
            defer { try? FileManager.default.removeItem(at: tempDir) }
            let track = Track(id: "sp:track:only-lrclib", name: "Only", artist: "Artist", duration: 200)
            let lrclibDoc = syncedDocument(for: track, provider: .lrclib, sourceDuration: 200)
            let providers = [
                StubLyricsProvider(id: .lrclib) { _ in lrclibDoc },
                StubLyricsProvider(id: .netease) { _ in nil },
                StubLyricsProvider(id: .kugou) { _ in nil }
            ]
            let service = LyricsService(providers: providers, cache: cache)

            _ = await service.fetchLyrics(for: track, preference: preference)
            let second = await service.fetchLyrics(for: track, preference: preference)
            XCTAssertTrue(second.fromCache, "\(preference) must reuse the answer its own lookup settled on")
            XCTAssertEqual(second.document?.provider, .lrclib)
            XCTAssertEqual(providers.map(\.callCount), [1, 1, 1], "\(preference)")

            let relaunchedOffline = LyricsService(providers: offlineProviders(), cache: reopenServiceCache(in: tempDir))
            let offline = await relaunchedOffline.fetchLyrics(for: track, preference: preference)
            XCTAssertTrue(offline.fromCache, "\(preference) must work offline, got \(offline.status)")
            XCTAssertEqual(offline.document?.provider, .lrclib)
        }
    }

    func testCachedFilesStayReadableByVersionsThatOnlyKnowTheDocument() async throws {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:downgrade", name: "Downgrade", artist: "Artist", duration: 200)
        let document = syncedDocument(for: track, provider: .lrclib, sourceDuration: 200)
        await cache.saveLyrics(document, for: track, resolvedPreference: .kugouFirst, isConclusive: false)

        let file = tempDir.appendingPathComponent("cache/lyrics/\(track.diskCacheKey).json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(LyricsDocument.self, from: Data(contentsOf: file))
        XCTAssertEqual(decoded.lines, document.lines)
        XCTAssertEqual(decoded.provider, .lrclib)
    }

    func testChangingPreferenceLooksUpAgainButKeepsCachedLyricsWhenNothingElseIsAvailable() async {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:switch", name: "Switch", artist: "Artist", duration: 200)
        let lrclibDoc = syncedDocument(for: track, provider: .lrclib, sourceDuration: 200)
        let kugouDoc = syncedDocument(for: track, provider: .kugou, sourceDuration: 200)
        _ = await LyricsService(providers: [StubLyricsProvider(id: .lrclib) { _ in lrclibDoc }], cache: cache)
            .fetchLyrics(for: track, preference: .auto)

        // Offline: lyrics from a less preferred provider beat an error.
        let offline = await LyricsService(providers: offlineProviders(), cache: cache)
            .fetchLyrics(for: track, preference: .kugouFirst)
        XCTAssertEqual(offline.status, .found(lrclibDoc, fromCache: true))

        // Every provider rejects or has nothing: the cached lyrics stay, and the answer is remembered for a while.
        let emptyProviders = [
            StubLyricsProvider(id: .kugou) { _ in nil },
            StubLyricsProvider(id: .netease) { _ in
                throw LyricsProviderError.apiError(provider: .netease, code: -460, message: "Cheating")
            },
            StubLyricsProvider(id: .lrclib) { _ in nil }
        ]
        let emptyService = LyricsService(providers: emptyProviders, cache: cache)
        for _ in 0..<2 {
            let empty = await emptyService.fetchLyrics(for: track, preference: .neteaseFirst)
            XCTAssertEqual(empty.status, .found(lrclibDoc, fromCache: true))
        }
        XCTAssertEqual(emptyProviders.map(\.callCount), [1, 1, 1])

        // Back online: the preferred provider is asked again and wins.
        let online = await LyricsService(
            providers: [StubLyricsProvider(id: .lrclib) { _ in lrclibDoc }, StubLyricsProvider(id: .kugou) { _ in kugouDoc }],
            cache: cache
        ).fetchLyrics(for: track, preference: .kugouFirst)
        XCTAssertEqual(online.status, .found(kugouDoc, fromCache: false))

        // "LRCLIB only" never shows another provider's lyrics, not even offline.
        let strict = await LyricsService(providers: offlineProviders(), cache: cache)
            .fetchLyrics(for: track, preference: .lrclibOnly)
        guard case .failed = strict.status else {
            return XCTFail("Expected .failed, got \(strict.status)")
        }
    }

    func testPreferredProviderOutageDoesNotPinAnotherProvidersLyrics() async {
        let clock = TestClock(Date())
        let (cache, tempDir) = makeServiceCache(now: { clock.now() })
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:outage", name: "Outage", artist: "Artist", duration: 200)
        let lrclibDoc = syncedDocument(for: track, provider: .lrclib, sourceDuration: 200)
        let kugouDoc = syncedDocument(for: track, provider: .kugou, sourceDuration: 200)
        let kugouIsUp = OSAllocatedUnfairLock(initialState: false)
        let kugou = StubLyricsProvider(id: .kugou) { _ in
            guard kugouIsUp.withLock({ $0 }) else { throw URLError(.timedOut) }
            return kugouDoc
        }
        let service = LyricsService(providers: [StubLyricsProvider(id: .lrclib) { _ in lrclibDoc }, kugou], cache: cache)

        let first = await service.fetchLyrics(for: track, preference: .kugouFirst)
        XCTAssertEqual(first.status, .found(lrclibDoc, fromCache: false))
        kugouIsUp.withLock { $0 = true }

        let soonAfter = await service.fetchLyrics(for: track, preference: .kugouFirst)
        XCTAssertTrue(soonAfter.fromCache, "An outage must not cause a lookup on every play")
        XCTAssertEqual(kugou.callCount, 1)

        clock.advance(by: LyricsCache.negativeCacheTTL + 1)
        let later = await service.fetchLyrics(for: track, preference: .kugouFirst)
        XCTAssertEqual(later.status, .found(kugouDoc, fromCache: false))
    }

    func testRejectedPreferredProviderIsAskedAgainLater() async {
        let clock = TestClock(Date())
        let (cache, tempDir) = makeServiceCache(now: { clock.now() })
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:rejected", name: "Rejected", artist: "Artist", duration: 200)
        let lrclibDoc = syncedDocument(for: track, provider: .lrclib, sourceDuration: 200)
        let neteaseDoc = syncedDocument(for: track, provider: .netease, sourceDuration: 200)
        let isRejecting = OSAllocatedUnfairLock(initialState: true)
        let netease = StubLyricsProvider(id: .netease) { _ in
            if isRejecting.withLock({ $0 }) {
                throw LyricsProviderError.apiError(provider: .netease, code: -460, message: "Cheating")
            }
            return neteaseDoc
        }
        let service = LyricsService(providers: [StubLyricsProvider(id: .lrclib) { _ in lrclibDoc }, netease], cache: cache)

        _ = await service.fetchLyrics(for: track, preference: .neteaseFirst)
        isRejecting.withLock { $0 = false }
        let soonAfter = await service.fetchLyrics(for: track, preference: .neteaseFirst)
        XCTAssertEqual(soonAfter.status, .found(lrclibDoc, fromCache: true))
        clock.advance(by: LyricsCache.inconclusiveRecheckInterval + 1)
        let later = await service.fetchLyrics(for: track, preference: .neteaseFirst)
        XCTAssertEqual(later.status, .found(neteaseDoc, fromCache: false))
    }

    func testInstrumentalFromPartialLookupIsRechecked() async {
        let clock = TestClock(Date())
        let (cache, tempDir) = makeServiceCache(now: { clock.now() })
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:instrumental", name: "Not Instrumental", artist: "Artist", duration: 200)
        let instrumental = LyricsDocument(
            trackID: track.id, trackName: track.name, artistName: track.artist,
            provider: .netease, kind: .instrumental, lines: []
        )
        let synced = syncedDocument(for: track, provider: .lrclib, sourceDuration: 200)
        let lrclibIsUp = OSAllocatedUnfairLock(initialState: false)
        let service = LyricsService(
            providers: [
                StubLyricsProvider(id: .lrclib) { _ in
                    guard lrclibIsUp.withLock({ $0 }) else { throw URLError(.timedOut) }
                    return synced
                },
                StubLyricsProvider(id: .netease) { _ in instrumental }
            ],
            cache: cache
        )
        _ = await service.fetchLyrics(for: track, preference: .auto)
        lrclibIsUp.withLock { $0 = true }
        clock.advance(by: LyricsCache.inconclusiveRecheckInterval + 1)
        let later = await service.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(later.status, .found(synced, fromCache: false))
    }

    func testForcedRefreshDropsLyricsTheirProviderNoLongerHas() async {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:withdrawn", name: "Withdrawn", artist: "Artist", duration: 200)
        let neteaseDoc = syncedDocument(for: track, provider: .netease, sourceDuration: 200)
        await cache.saveLyrics(syncedDocument(for: track, provider: .lrclib, sourceDuration: 200), for: track)

        let refreshed = await LyricsService(
            providers: [
                StubLyricsProvider(id: .lrclib) { _ in nil },
                StubLyricsProvider(id: .netease) { _ in neteaseDoc },
                StubLyricsProvider(id: .kugou) { _ in throw URLError(.timedOut) }
            ],
            cache: cache
        ).fetchLyrics(for: track, preference: .auto, forceRefresh: true)
        XCTAssertEqual(refreshed.status, .found(neteaseDoc, fromCache: false))
    }

    func testDifferentEditFromPartialLookupIsReplacedOnceTheSlowProviderAnswers() async {
        let clock = TestClock(Date())
        let (cache, tempDir) = makeServiceCache(now: { clock.now() })
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:slow-edit", name: "Slow", artist: "Artist", duration: 200)
        let differentEdit = syncedDocument(for: track, provider: .kugou, sourceDuration: 215)
        let sameEdit = syncedDocument(for: track, provider: .lrclib, sourceDuration: 200)

        let slowNetwork = LyricsService(
            providers: [
                StubLyricsProvider(id: .lrclib) { _ in
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                    return sameEdit
                },
                StubLyricsProvider(id: .kugou) { _ in differentEdit }
            ],
            cache: cache,
            softDeadline: 0.1,
            hardDeadline: 3
        )
        let partial = await slowNetwork.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(partial.status, .found(differentEdit, fromCache: false))

        // The mark has to survive a relaunch.
        clock.advance(by: LyricsCache.negativeCacheTTL + 1)
        let recovered = LyricsService(
            providers: [StubLyricsProvider(id: .lrclib) { _ in sameEdit }, StubLyricsProvider(id: .kugou) { _ in differentEdit }],
            cache: reopenServiceCache(in: tempDir, now: { clock.now() })
        )
        let afterRecovery = await recovered.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(afterRecovery.status, .found(sameEdit, fromCache: false))
    }

    func testDifferentEditStaysCachedWhenEveryProviderAnswered() async {
        let clock = TestClock(Date())
        let (cache, tempDir) = makeServiceCache(now: { clock.now() })
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:only-edit", name: "Only Edit", artist: "Artist", duration: 200)
        let differentEdit = syncedDocument(for: track, provider: .kugou, sourceDuration: 215)
        let lrclib = StubLyricsProvider(id: .lrclib) { _ in nil }
        let service = LyricsService(providers: [lrclib, StubLyricsProvider(id: .kugou) { _ in differentEdit }], cache: cache)

        _ = await service.fetchLyrics(for: track, preference: .auto)
        clock.advance(by: 24 * 3600)
        let nextDay = await service.fetchLyrics(for: track, preference: .auto)
        XCTAssertTrue(nextDay.fromCache, "Nothing better exists, so asking again is pointless")
        XCTAssertEqual(lrclib.callCount, 1)
    }

    func testPlainLyricsKeepTheirTTLWhenAnotherProviderFails() async {
        let clock = TestClock(Date())
        let (cache, tempDir) = makeServiceCache(now: { clock.now() })
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:plain", name: "Plain", artist: "Artist", duration: 200)
        let plain = LyricsDocument(
            trackID: track.id, trackName: track.name, artistName: track.artist,
            provider: .lrclib, kind: .plain, lines: [], plainText: "Plain", sourceDuration: 215
        )
        let kugou = StubLyricsProvider(id: .kugou) { _ in throw URLError(.timedOut) }
        let service = LyricsService(providers: [StubLyricsProvider(id: .lrclib) { _ in plain }, kugou], cache: cache)

        _ = await service.fetchLyrics(for: track, preference: .auto)
        clock.advance(by: 12 * 3600)
        let sameDay = await service.fetchLyrics(for: track, preference: .auto)
        XCTAssertTrue(sameDay.fromCache, "Plain text has no timing to correct; a blocked provider must not slow every play")
        XCTAssertEqual(kugou.callCount, 1)
    }

    func testPartialRecheckNeverDowngradesOrDelaysCachedLyrics() async {
        let clock = TestClock(Date())
        let (cache, tempDir) = makeServiceCache(now: { clock.now() })
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:recheck", name: "Recheck", artist: "Artist", duration: 200)
        let differentEdit = syncedDocument(for: track, provider: .kugou, sourceDuration: 215)
        let plain = LyricsDocument(
            trackID: track.id, trackName: track.name, artistName: track.artist,
            provider: .lrclib, kind: .plain, lines: [], plainText: "Plain"
        )
        _ = await LyricsService(
            providers: [
                StubLyricsProvider(id: .lrclib) { _ in throw URLError(.timedOut) },
                StubLyricsProvider(id: .kugou) { _ in differentEdit }
            ],
            cache: cache
        ).fetchLyrics(for: track, preference: .auto)
        clock.advance(by: LyricsCache.negativeCacheTTL + 1)

        // Kugou hangs and only plain text arrives: the cached synced lyrics are shown at once and stay.
        let kugou = StubLyricsProvider(id: .kugou) { _ in
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return nil
        }
        let service = LyricsService(
            providers: [StubLyricsProvider(id: .lrclib) { _ in plain }, kugou],
            cache: cache,
            softDeadline: 0.1,
            hardDeadline: 0.3
        )
        let shown = OSAllocatedUnfairLock<[LyricsDocument]>(initialState: [])
        let callsWhenShown = OSAllocatedUnfairLock(initialState: -1)
        let rechecked = await service.fetchLyrics(for: track, preference: .auto) { cached in
            shown.withLock { $0.append(cached) }
            callsWhenShown.withLock { $0 = kugou.callCount }
        }
        XCTAssertEqual(rechecked.status, .found(differentEdit, fromCache: true))
        XCTAssertEqual(shown.withLock { $0 }, [differentEdit])
        XCTAssertEqual(callsWhenShown.withLock { $0 }, 0, "Cached lyrics must not wait for any provider")

        let again = await service.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(again.status, .found(differentEdit, fromCache: true))
        XCTAssertEqual(kugou.callCount, 1, "An inconclusive recheck must not repeat on every play")
    }

    func testLookupAbandonedBySkippingTheTrackIsNotCached() async {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:skipped", name: "Skipped", artist: "Artist", duration: 200)
        let differentEdit = syncedDocument(for: track, provider: .kugou, sourceDuration: 215)
        let sameEdit = syncedDocument(for: track, provider: .lrclib, sourceDuration: 200)
        let kugou = StubLyricsProvider(id: .kugou) { _ in differentEdit }
        let slow = LyricsService(
            providers: [
                StubLyricsProvider(id: .lrclib) { _ in
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                    return sameEdit
                },
                kugou
            ],
            cache: cache
        )

        let lookup = Task { await slow.fetchLyrics(for: track, preference: .auto) }
        while kugou.callCount == 0 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 100_000_000)
        lookup.cancel()
        _ = await lookup.value

        let replayed = await LyricsService(
            providers: [StubLyricsProvider(id: .lrclib) { _ in sameEdit }, StubLyricsProvider(id: .kugou) { _ in differentEdit }],
            cache: cache
        ).fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(replayed.status, .found(sameEdit, fromCache: false))
    }

    func testPlainTextFromAProviderCutOffMidSearchIsNotCached() async {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Cancellation also ends the deadline timers, so which event arrives first varies; repeat to cover both orders.
        for round in 0..<50 {
            let track = Track(id: "sp:track:cut-off-\(round)", name: "Cut Off \(round)", artist: "Artist", duration: 200)
            let plain = LyricsDocument(
                trackID: track.id, trackName: track.name, artistName: track.artist,
                provider: .lrclib, kind: .plain, lines: [], plainText: "Plain"
            )
            // Like LRCLIBProvider: an interrupted search falls back to the plain text found so far.
            let interrupted = StubLyricsProvider(id: .lrclib) { _ in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                return plain
            }
            let lookup = Task {
                await LyricsService(providers: [interrupted], cache: cache).fetchLyrics(for: track, preference: .lrclibOnly)
            }
            while interrupted.callCount == 0 { await Task.yield() }
            lookup.cancel()
            _ = await lookup.value

            let cached = await cache.loadLyrics(for: track, preference: .lrclibOnly)
            XCTAssertNil(cached, "Round \(round)")
        }
    }

    func testAutomaticLookupAsksProvidersThatLRCLIBOnlyNeverAsked() async {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let settled = Track(id: "sp:track:settled", name: "Settled", artist: "Artist", duration: 200)
        let mismatched = Track(id: "sp:track:mismatched", name: "Mismatched", artist: "Artist", duration: 200)
        let docs = [
            settled.id: syncedDocument(for: settled, provider: .lrclib, sourceDuration: 200),
            mismatched.id: syncedDocument(for: mismatched, provider: .lrclib, sourceDuration: 215)
        ]
        let netease = StubLyricsProvider(id: .netease) { [mismatched] _ in
            LyricsDocument(
                trackID: mismatched.id, trackName: mismatched.name, artistName: mismatched.artist,
                provider: .netease, kind: .synced, lines: [LyricLine(time: 1, text: "Right edit")], sourceDuration: 200
            )
        }
        let service = LyricsService(providers: [StubLyricsProvider(id: .lrclib) { docs[$0.id] }, netease], cache: cache)
        for track in [settled, mismatched] {
            _ = await service.fetchLyrics(for: track, preference: .lrclibOnly)
        }

        let stillSettled = await service.fetchLyrics(for: settled, preference: .auto)
        XCTAssertTrue(stillSettled.fromCache, "No provider can beat synced LRCLIB lyrics for this recording")
        XCTAssertEqual(netease.callCount, 0)

        let improved = await service.fetchLyrics(for: mismatched, preference: .auto)
        XCTAssertEqual(improved.document?.provider, .netease)
    }

    func testPartialForcedRefreshKeepsBetterCachedLyrics() async {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:rematch", name: "Rematch", artist: "Artist", duration: 200)
        let sameEdit = syncedDocument(for: track, provider: .lrclib, sourceDuration: 200)
        let differentEdit = syncedDocument(for: track, provider: .kugou, sourceDuration: 215)
        let lrclibIsUp = OSAllocatedUnfairLock(initialState: true)
        let service = LyricsService(
            providers: [
                StubLyricsProvider(id: .lrclib) { _ in
                    guard lrclibIsUp.withLock({ $0 }) else { throw URLError(.timedOut) }
                    return sameEdit
                },
                StubLyricsProvider(id: .kugou) { _ in differentEdit }
            ],
            cache: cache
        )
        _ = await service.fetchLyrics(for: track, preference: .auto)

        lrclibIsUp.withLock { $0 = false }
        let refreshed = await service.fetchLyrics(for: track, preference: .auto, forceRefresh: true)
        XCTAssertEqual(refreshed.status, .found(sameEdit, fromCache: true))
        let replayed = await service.fetchLyrics(for: track, preference: .auto)
        XCTAssertEqual(replayed.document?.provider, .lrclib)

        // Nothing at all arrives: the user asked for a fresh lookup and has to see that it failed.
        let offline = await LyricsService(providers: offlineProviders(), cache: cache)
            .fetchLyrics(for: track, preference: .auto, forceRefresh: true)
        guard case .failed = offline.status else {
            return XCTFail("Expected .failed, got \(offline.status)")
        }
    }

    func testOfflineFallbackIsMarkedSoItCanBeRetried() async {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:marked", name: "Marked", artist: "Artist", duration: 200)
        await cache.saveLyrics(syncedDocument(for: track, provider: .lrclib, sourceDuration: 200), for: track)

        let offline = LyricsService(providers: offlineProviders(), cache: cache)
        let settled = await offline.fetchLyrics(for: track, preference: .auto)
        XCTAssertFalse(settled.isOfflineFallback)
        let fallback = await offline.fetchLyrics(for: track, preference: .kugouFirst)
        XCTAssertTrue(fallback.isOfflineFallback)
    }

    func testDiskEvictionKeepsRecentlyPlayedTracks() async {
        let (_, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let tracks = (1...4).map { Track(id: "lru-\($0)", name: "Song \($0)", artist: "Artist") }

        // Covers both ways to use an entry: from memory, and from disk when only one entry fits in memory.
        // With maxDiskEntries == 3, 90% low-water mark is 2: saving the 4th track evicts the 2 oldest (tracks[1], tracks[2])
        // while keeping the recently replayed tracks[0] and the newly saved tracks[3].
        for maxMemoryEntries in [10, 1] {
            let cache = LyricsCache(
                baseCacheDirectory: tempDir.appendingPathComponent("cache-\(maxMemoryEntries)"),
                baseSupportDirectory: tempDir.appendingPathComponent("support"),
                maxMemoryEntries: maxMemoryEntries,
                maxDiskEntries: 3
            )
            await cache.saveLyrics(syncedDocument(for: tracks[0], provider: .lrclib, sourceDuration: nil), for: tracks[0])
            await cache.saveLyrics(syncedDocument(for: tracks[1], provider: .lrclib, sourceDuration: nil), for: tracks[1])
            await cache.saveLyrics(syncedDocument(for: tracks[2], provider: .lrclib, sourceDuration: nil), for: tracks[2])
            _ = await cache.loadLyrics(for: tracks[0])
            await cache.saveLyrics(syncedDocument(for: tracks[3], provider: .lrclib, sourceDuration: nil), for: tracks[3])

            let replayed = await cache.loadLyrics(for: tracks[0])
            let untouched = await cache.loadLyrics(for: tracks[1])
            XCTAssertNotNil(replayed, "Memory limit \(maxMemoryEntries)")
            XCTAssertNil(untouched, "Memory limit \(maxMemoryEntries)")
        }
    }

    func testUnreadableOffsetsFileIsSetAsideInsteadOfOverwritten() async throws {
        let (_, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let support = tempDir.appendingPathComponent("support")
        let damaged = Data(#"{"song-a": 1.5, "song-b": -0."#.utf8)
        try damaged.write(to: support.appendingPathComponent("offsets.json"))

        let track = Track(id: "sp:track:offset", name: "Offset", artist: "Artist", duration: 200)
        let cache = reopenServiceCache(in: tempDir)
        await cache.saveOffset(0.5, for: track)

        let reloaded = await reopenServiceCache(in: tempDir).loadOffset(for: track)
        XCTAssertEqual(reloaded, 0.5)
        XCTAssertEqual(try Data(contentsOf: support.appendingPathComponent("offsets.unreadable.json")), damaged)
    }

    func testTemporarilyUnreadableOffsetsFileIsReadAgain() async throws {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let offsets = tempDir.appendingPathComponent("support/offsets.json")
        let track = Track(id: "sp:track:locked", name: "Locked", artist: "Artist", duration: 200)
        await cache.saveOffset(1.5, for: track)

        let relaunched = reopenServiceCache(in: tempDir)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: offsets.path)
        let whileLocked = await relaunched.loadOffset(for: track)
        XCTAssertEqual(whileLocked, 0)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: offsets.path)
        let afterwards = await relaunched.loadOffset(for: track)
        XCTAssertEqual(afterwards, 1.5)
    }

    func testManualSearchDoesNotWaitForHungProviders() async {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let track = Track(id: "sp:track:search", name: "Search", artist: "Artist", duration: 200)
        let candidate = LyricsSearchCandidate(
            id: "kugou:1:k", provider: .kugou, title: track.name, artist: track.artist,
            duration: 200, hasSyncedLyrics: true, score: 0.9, payload: .kugou(id: "1", accesskey: "k")
        )
        let hung = StubLyricsProvider(id: .lrclib, handler: { _ in nil }, searchHandler: { _, _ in
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return []
        })
        let kugou = StubLyricsProvider(id: .kugou, handler: { _ in nil }, searchHandler: { _, _ in [candidate] })

        let started = Date()
        let found = await LyricsService(providers: [hung, kugou], cache: cache, softDeadline: 0.1, hardDeadline: 5)
            .searchCandidates(query: "Search", for: track, preference: .auto)
        XCTAssertEqual(found.candidates, [candidate])
        XCTAssertNil(found.errorMessage)

        let nothing = await LyricsService(providers: [hung], cache: cache, softDeadline: 0.1, hardDeadline: 0.2)
            .searchCandidates(query: "Search", for: track, preference: .auto)
        XCTAssertTrue(nothing.candidates.isEmpty)
        XCTAssertEqual(nothing.errorMessage, LyricsProviderError.timedOut(provider: .lrclib).localizedDescription)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    // MARK: - Track B: New Models, Provider Budgets, KRC/YRC, Local LRC, Cache Turbo & L10n

    func testNewAppSettingsPropertiesClampingBackwardCompatAndLightFrostedPreset() throws {
        let low = AppSettings(
            globalLyricsOffset: -99,
            hoverFadeOpacity: 0.001,
            menuBarLyricsMaxWidth: 20
        )
        XCTAssertEqual(low.globalLyricsOffset, -5.0, accuracy: 0.001)
        XCTAssertEqual(low.hoverFadeOpacity, 0.05, accuracy: 0.001)
        XCTAssertEqual(low.menuBarLyricsMaxWidth, 120, accuracy: 0.001)

        let high = AppSettings(
            globalLyricsOffset: 99,
            hoverFadeOpacity: 2.0,
            menuBarLyricsMaxWidth: 999
        )
        XCTAssertEqual(high.globalLyricsOffset, 5.0, accuracy: 0.001)
        XCTAssertEqual(high.hoverFadeOpacity, 0.60, accuracy: 0.001)
        XCTAssertEqual(high.menuBarLyricsMaxWidth, 360, accuracy: 0.001)

        let custom = AppSettings(
            showRomanization: true,
            enableKaraokeHighlight: false,
            globalLyricsOffset: -0.25,
            fadeOnMouseHover: false,
            hoverFadeOpacity: 0.35,
            showInMenuBar: true,
            menuBarLyricsMaxWidth: 280,
            globalHotkeysEnabled: false,
            hasCompletedOnboarding: true
        )
        let data = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(decoded, custom)

        // Legacy JSON missing all new keys decodes with safe defaults.
        let minimalJSON = Data("{}".utf8)
        let defaults = try JSONDecoder().decode(AppSettings.self, from: minimalJSON)
        XCTAssertFalse(defaults.showRomanization)
        XCTAssertTrue(defaults.enableKaraokeHighlight)
        XCTAssertEqual(defaults.globalLyricsOffset, 0, accuracy: 0.001)
        XCTAssertTrue(defaults.fadeOnMouseHover)
        XCTAssertEqual(defaults.hoverFadeOpacity, 0.18, accuracy: 0.001)
        XCTAssertFalse(defaults.showInMenuBar)
        XCTAssertEqual(defaults.menuBarLyricsMaxWidth, 220, accuracy: 0.001)
        XCTAssertTrue(defaults.globalHotkeysEnabled)
        XCTAssertFalse(defaults.hasCompletedOnboarding)

        // Light Frosted preset properties.
        XCTAssertTrue(LyricsStylePreset.lightFrosted.isLightAppearance)
        XCTAssertFalse(LyricsStylePreset.frostedGlass.isLightAppearance)
        XCTAssertEqual(LyricsStylePreset.lightFrosted.backdropStyle, .frostedPill)
        XCTAssertEqual(LyricsStylePreset.lightFrosted.backdropOpacity, 0.78, accuracy: 0.001)
        XCTAssertEqual(
            LyricsStylePreset.lightFrosted.primaryColor,
            RGBAColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 0.96)
        )
        XCTAssertEqual(LyricsStylePreset.lightFrosted.secondaryColor.alpha, 0.72, accuracy: 0.001)

        // LyricsDocument flags + backward-compatible LyricLine decode.
        let legacyLineJSON = Data(#"{"time": 3.5, "text": "Legacy"}"#.utf8)
        let legacyLine = try JSONDecoder().decode(LyricLine.self, from: legacyLineJSON)
        XCTAssertEqual(legacyLine.time, 3.5, accuracy: 0.001)
        XCTAssertNil(legacyLine.translation)
        XCTAssertNil(legacyLine.romanization)
        XCTAssertNil(legacyLine.words)

        let richDoc = LyricsDocument(
            trackID: "rich",
            trackName: "Lemon",
            artistName: "Kenshi Yonezu",
            provider: .netease,
            kind: .synced,
            lines: [
                LyricLine(
                    time: 1.0,
                    text: "夢ならば",
                    translation: "如果是梦",
                    romanization: "yume naraba",
                    words: [LyricWord(startTime: 1.0, duration: 0.5, text: "夢ならば")]
                )
            ]
        )
        XCTAssertTrue(richDoc.hasTranslation)
        XCTAssertTrue(richDoc.hasRomanization)
        XCTAssertTrue(richDoc.hasWordTimings)
    }

    func testNetEaseEncodesPlusSignTreats404AsNotFoundRequestsYRCAndRomalrcAndCapsSearchFanOut() async throws {
        let token = UUID().uuidString
        defer { MockURLProtocol.unregister(token: token) }

        let captured = OSAllocatedUnfairLock(initialState: (searchBodies: [String](), lyricQuery: ""))
        MockURLProtocol.register(token: token) { request in
            let url = request.url!
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path.contains("/api/search/get/web") {
                let body = Self.readRequestBody(request)
                captured.withLock { $0.searchBodies.append(body) }
                let json = #"{"code": 200, "result": {"songs": [{"id": 777, "name": "1+1", "duration": 273000, "artists": [{"name": "Beyonce"}]}]}}"#
                return (resp, Data(json.utf8))
            } else {
                captured.withLock { $0.lyricQuery = url.query ?? "" }
                let json = """
                {
                    "code": 200,
                    "lrc": {"lyric": "[00:05.00]Fallback LRC"},
                    "yrc": {"lyric": "[5000,2000](5000,1000,0)If (6000,1000,0)I"},
                    "tlyric": {"lyric": "[00:05.00]如果我"},
                    "romalrc": {"lyric": "[00:05.00]if-i-roma"}
                }
                """
                return (resp, Data(json.utf8))
            }
        }

        let provider = NetEaseProvider(session: MockURLProtocol.makeSession(token: token))
        let track = Track(id: "ne-plus", name: "1+1", artist: "Beyonce", duration: 273)
        let fetchedDoc = try await provider.fetchLyrics(for: track)
        let doc = try XCTUnwrap(fetchedDoc)

        XCTAssertEqual(doc.provider, .netease)
        XCTAssertTrue(doc.hasWordTimings)
        XCTAssertTrue(doc.hasTranslation)
        XCTAssertTrue(doc.hasRomanization)
        XCTAssertEqual(doc.lines.first?.text, "If I")
        XCTAssertEqual(doc.lines.first?.translation, "如果我")
        XCTAssertEqual(doc.lines.first?.romanization, "if-i-roma")
        XCTAssertEqual(doc.lines.first?.words?.count, 2)

        let snap = captured.withLock { $0 }
        XCTAssertTrue(snap.searchBodies.first?.contains("1%2B1") == true, "Expected + encoded as %2B, got: \(snap.searchBodies)")
        XCTAssertTrue(snap.lyricQuery.contains("lv=-1"))
        XCTAssertTrue(snap.lyricQuery.contains("tv=-1"))
        XCTAssertTrue(snap.lyricQuery.contains("rv=-1"))
        XCTAssertTrue(snap.lyricQuery.contains("yv=-1"))

        // HTTP 400 and 404 must return nil/empty rather than throwing transient .httpError.
        for status in [400, 404] {
            MockURLProtocol.register(token: token) { request in
                let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (resp, Data())
            }
            let empty = try await provider.fetchLyrics(for: track)
            XCTAssertNil(empty, "HTTP \(status) should not throw")
        }

        // Bounded automatic search fan-out: never exceeds 4 search queries even for 4-variant Traditional+Subtitle tracks.
        let countLock = OSAllocatedUnfairLock(initialState: 0)
        MockURLProtocol.register(token: token) { request in
            countLock.withLock { $0 += 1 }
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"code": 200, "result": {"songs": []}}"#.utf8))
        }
        let complexTrack = Track(id: "ne-cap", name: "說好不哭 (Won't Cry)", artist: "Jay Chou", duration: 222)
        let missing = try await provider.fetchLyrics(for: complexTrack)
        XCTAssertNil(missing)
        XCTAssertLessThanOrEqual(countLock.withLock { $0 }, 4)
    }

    func testKugouAPIErrorsGB18030ManualSearchNoDurationKRCAndFanOutCap() async throws {
        let token = UUID().uuidString
        defer { MockURLProtocol.unregister(token: token) }
        let provider = KugouProvider(session: MockURLProtocol.makeSession(token: token))
        let track = Track(id: "kg-adv", name: "晴天", artist: "周杰伦", duration: 269)

        // 1. Non-zero errcode on /search throws LyricsProviderError.apiError (never silently cached as notFound).
        MockURLProtocol.register(token: token) { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"status": 200, "errcode": 403, "errmsg": "rate limited", "candidates": []}"#.utf8))
        }
        do {
            _ = try await provider.fetchLyrics(for: track)
            XCTFail("Expected non-zero errcode to throw")
        } catch let error as LyricsProviderError {
            XCTAssertEqual(error, .apiError(provider: .kugou, code: 403, message: "rate limited"))
        }

        // 2. GB18030-encoded LRC payload decodes cleanly instead of returning nil.
        let gbEncoding = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        )
        let gbData = try XCTUnwrap("[00:10.00]故事的小黄花".data(using: gbEncoding))
        XCTAssertNil(String(data: gbData, encoding: .utf8), "Test fixture must not be valid UTF-8")
        let gbResponse = KugouDownloadResponse(
            status: 200,
            content: gbData.base64EncodedString(),
            fmt: "lrc",
            charset: "gb18030"
        )
        let gbDoc = try XCTUnwrap(KugouProvider.convertDownloadResponse(gbResponse, for: track))
        XCTAssertEqual(gbDoc.kind, .synced)
        XCTAssertEqual(gbDoc.lines.first?.text, "故事的小黄花")

        // 3. Manual searchCandidates omits track.duration query parameter.
        let manualSawDuration = OSAllocatedUnfairLock(initialState: false)
        MockURLProtocol.register(token: token) { request in
            let url = request.url!
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if items.contains(where: { $0.name == "duration" }) {
                manualSawDuration.withLock { $0 = true }
            }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"status": 200, "candidates": [{"id": "55", "accesskey": "K", "song": "晴天", "singer": "周杰伦", "duration": 300000}]}"#.utf8))
        }
        let manualCandidates = try await provider.searchCandidates(query: "晴天", for: track)
        XCTAssertEqual(manualCandidates.count, 1)
        XCTAssertFalse(manualSawDuration.withLock { $0 })

        // 4. fmt=krc succeeds directly with word timings, translation, and romanization in 1 download request!
        let langJSON = #"{"content":[{"type":0,"lyricContent":[["qing ","tian"]]},{"type":1,"lyricContent":[["Sunny Day"]]}]}"#
        let krcSource = "[language:\(Data(langJSON.utf8).base64EncodedString())]\n[5000,2000]<0,1000,0>晴<1000,1000,0>天"
        let krcBase64 = try Self.makeKugouKRCPayload(from: krcSource).base64EncodedString()
        let downloadFmts = OSAllocatedUnfairLock(initialState: [String]())
        MockURLProtocol.register(token: token) { request in
            let url = request.url!
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/search" {
                return (resp, Data(#"{"status": 200, "candidates": [{"id": "90", "accesskey": "KRC", "song": "晴天", "singer": "周杰伦", "duration": 269000}]}"#.utf8))
            }
            let fmt = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "fmt" })?.value ?? ""
            downloadFmts.withLock { $0.append(fmt) }
            return (resp, Data(#"{"status": 200, "fmt": "krc", "content": "\#(krcBase64)"}"#.utf8))
        }
        let fetchedKRCDoc = try await provider.fetchLyrics(for: track)
        let krcDoc = try XCTUnwrap(fetchedKRCDoc)
        XCTAssertEqual(downloadFmts.withLock { $0 }, ["krc"])
        XCTAssertTrue(krcDoc.hasWordTimings)
        XCTAssertEqual(krcDoc.lines.first?.text, "晴天")
        XCTAssertEqual(krcDoc.lines.first?.translation, "Sunny Day")
        XCTAssertEqual(krcDoc.lines.first?.romanization, "qing tian")

        // 5. Search query fan-out capped at <= 4 queries.
        let searchCount = OSAllocatedUnfairLock(initialState: 0)
        MockURLProtocol.register(token: token) { request in
            searchCount.withLock { $0 += 1 }
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"status": 200, "candidates": []}"#.utf8))
        }
        let missing = try await provider.fetchLyrics(for: Track(id: "kg-cap", name: "說好不哭 (Won't Cry)", artist: "Jay Chou", duration: 222))
        XCTAssertNil(missing)
        XCTAssertLessThanOrEqual(searchCount.withLock { $0 }, 4)
    }

    func testLRCLIBUpgradesPlainQueryToSyncedStrippedSubtitleAndCapsFanOut() async throws {
        let token = UUID().uuidString
        defer { MockURLProtocol.unregister(token: token) }

        let searchCount = OSAllocatedUnfairLock(initialState: 0)
        MockURLProtocol.register(token: token) { request in
            let url = request.url!
            if url.path == "/api/get" {
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
            }
            searchCount.withLock { $0 += 1 }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let trackName = items.first(where: { $0.name == "track_name" })?.value ?? ""
            if trackName == "Starlight (Movie Theme)" {
                // Query #1 only yields plain lyrics.
                let plainJSON = #"[{"id": 1, "trackName": "Starlight (Movie Theme)", "artistName": "Muse", "duration": 240, "instrumental": false, "plainLyrics": "Hold you in my arms"}]"#
                return (resp, Data(plainJSON.utf8))
            } else if trackName == "Starlight" {
                // Query #2 (stripped subtitle) yields synced upgrade!
                let syncedJSON = #"[{"id": 2, "trackName": "Starlight", "artistName": "Muse", "duration": 240, "instrumental": false, "syncedLyrics": "[00:15.00]Hold you in my arms"}]"#
                return (resp, Data(syncedJSON.utf8))
            }
            return (resp, Data("[]".utf8))
        }

        let provider = LRCLIBProvider(session: MockURLProtocol.makeSession(token: token))
        let track = Track(id: "lrc-upg", name: "Starlight (Movie Theme)", artist: "Muse", duration: 240)
        let fetchedUpgraded = try await provider.fetchLyrics(for: track)
        let upgraded = try XCTUnwrap(fetchedUpgraded)
        XCTAssertEqual(upgraded.kind, .synced)
        XCTAssertEqual(upgraded.lines.first?.text, "Hold you in my arms")
        XCTAssertEqual(searchCount.withLock { $0 }, 2)

        // Missing track caps `/api/search` queries at <= 4.
        searchCount.withLock { $0 = 0 }
        MockURLProtocol.register(token: token) { request in
            let url = request.url!
            if url.path == "/api/get" {
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
            }
            searchCount.withLock { $0 += 1 }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data("[]".utf8))
        }
        let none = try await provider.fetchLyrics(for: Track(id: "lrc-cap", name: "說好不哭 (Won't Cry)", artist: "Jay Chou", duration: 222))
        XCTAssertNil(none)
        XCTAssertLessThanOrEqual(searchCount.withLock { $0 }, 4)
    }

    func testLocalLRCAutoDiscoveryImportExportAndClear() async throws {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let localDir = tempDir.appendingPathComponent("LocalLyrics", isDirectory: true)
        let onlineDoc = LyricsDocument(
            trackID: "sp:local-1",
            trackName: "Song/One",
            artistName: "Artist:A",
            provider: .lrclib,
            kind: .synced,
            lines: [LyricLine(time: 1.0, text: "Online line")]
        )
        let lrclib = StubLyricsProvider(id: .lrclib) { _ in onlineDoc }
        let service = LyricsService(providers: [lrclib], cache: cache, localLyricsDirectory: localDir)

        // LocalLyrics directory is NOT created eagerly during init.
        XCTAssertFalse(FileManager.default.fileExists(atPath: localDir.path))

        // Auto-discover sanitized `{artist} - {name}.lrc` before hitting network.
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        let track1 = Track(id: "sp:local-1", name: "Song/One", artist: "Artist:A", duration: 180)
        let sanitizedURL = localDir.appendingPathComponent("Artist_A - Song_One.lrc")
        try "[00:02.00]Discovered local lyric\n[00:02.00]本地歌词翻译".write(to: sanitizedURL, atomically: true, encoding: .utf8)

        let discovered = await service.fetchLyrics(for: track1, preference: .auto)
        XCTAssertEqual(discovered.document?.provider, .local)
        XCTAssertEqual(discovered.document?.lines.first?.text, "Discovered local lyric")
        XCTAssertEqual(discovered.document?.lines.first?.translation, "本地歌词翻译")
        XCTAssertEqual(lrclib.callCount, 0)

        // forceRefresh bypasses auto-discovered local file to reach online providers.
        let forced = await service.fetchLyrics(for: track1, preference: .auto, forceRefresh: true)
        XCTAssertEqual(forced.document?.provider, .lrclib)
        XCTAssertEqual(lrclib.callCount, 1)

        // importLocalLRC pins as user-selected `.local`, writes `{diskCacheKey}.lrc`, and survives clearCache().
        let track2 = Track(id: "sp:local-2", name: "Imported Track", artist: "Singer", duration: 200)
        let imported = try await service.importLocalLRC("[00:10.00]Imported line\n[00:10.00]导入翻译", for: track2)
        XCTAssertEqual(imported.provider, .local)
        XCTAssertTrue(imported.isUserSelected)
        XCTAssertTrue(FileManager.default.fileExists(atPath: localDir.appendingPathComponent("\(track2.diskCacheKey).lrc").path))

        // Export matches LRCParser.serialize.
        let exported = service.exportLRC(imported)
        XCTAssertEqual(exported, LRCParser.serialize(imported))
        XCTAssertTrue(exported.contains("[00:10.00]Imported line"))

        await service.clearCache()
        for pref in ProviderPreference.allCases {
            let fetched = await service.fetchLyrics(for: track2, preference: pref)
            XCTAssertEqual(fetched.document?.provider, .local)
            XCTAssertEqual(fetched.document?.lines.first?.text, "Imported line")
        }

        // Clearing user selection removes imported `{diskCacheKey}.lrc` and restores automatic lookup.
        await service.clearUserSelection(for: track2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: localDir.appendingPathComponent("\(track2.diskCacheKey).lrc").path))
        let afterClear = await service.fetchLyrics(for: track2, preference: .auto)
        XCTAssertEqual(afterClear.document?.provider, .lrclib)

        // Empty LRC import rejects cleanly.
        do {
            _ = try await service.importLocalLRC("   \n  ", for: track2)
            XCTFail("Expected empty LRC import to throw")
        } catch let error as LyricsProviderError {
            XCTAssertEqual(error, .invalidResponse(provider: .local))
        }
    }

    func testLyricsCacheBatchLowWaterEvictionThrottledMtimeBoundedSelectionsAndCorruptCleanup() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clock = TestClock(Date(timeIntervalSince1970: 1_750_000_000))
        let cacheRoot = tempDir.appendingPathComponent("cache")
        let supportRoot = tempDir.appendingPathComponent("support")
        let lyricsDir = cacheRoot.appendingPathComponent("lyrics", isDirectory: true)

        let cache = LyricsCache(
            baseCacheDirectory: cacheRoot,
            baseSupportDirectory: supportRoot,
            maxMemoryEntries: 2,
            maxDiskEntries: 10,
            now: { clock.now() }
        )

        // 1. In-memory hits do NOT touch disk mtime; cold disk loads throttle mtime updates to > 1h staleness.
        let t0 = Track(id: "mtime-0", name: "M0", artist: "A")
        let t1 = Track(id: "mtime-1", name: "M1", artist: "A")
        let t2 = Track(id: "mtime-2", name: "M2", artist: "A")
        await cache.saveLyrics(syncedDocument(for: t0, provider: .lrclib, sourceDuration: nil), for: t0)
        let t0URL = lyricsDir.appendingPathComponent("\(t0.diskCacheKey).json")
        let initialMtime = clock.now()
        try FileManager.default.setAttributes([.modificationDate: initialMtime], ofItemAtPath: t0URL.path)

        // Advance clock 3 hours and hit t0 IN MEMORY -> disk mtime MUST remain untouched!
        clock.advance(by: 3 * 3600)
        _ = await cache.loadLyrics(for: t0)
        let mtimeAfterMemoryHit = try FileManager.default.attributesOfItem(atPath: t0URL.path)[.modificationDate] as? Date
        XCTAssertEqual(mtimeAfterMemoryHit?.timeIntervalSince1970 ?? 0, initialMtime.timeIntervalSince1970, accuracy: 1.0)

        // Evict t0 from memory by saving t1 and t2, then load t0 from disk when mtime is > 1h stale -> mtime updates to clock()!
        await cache.saveLyrics(syncedDocument(for: t1, provider: .lrclib, sourceDuration: nil), for: t1)
        await cache.saveLyrics(syncedDocument(for: t2, provider: .lrclib, sourceDuration: nil), for: t2)
        _ = await cache.loadLyrics(for: t0)
        let mtimeAfterStaleDiskHit = try FileManager.default.attributesOfItem(atPath: t0URL.path)[.modificationDate] as? Date
        XCTAssertEqual(mtimeAfterStaleDiskHit?.timeIntervalSince1970 ?? 0, clock.now().timeIntervalSince1970, accuracy: 1.0)

        // Evict t0 from memory again, advance only 10 minutes (< 1h), load from disk -> mtime MUST NOT be rewritten!
        let mtimeBeforeFreshDiskHit = clock.now()
        await cache.saveLyrics(syncedDocument(for: t1, provider: .lrclib, sourceDuration: nil), for: t1)
        await cache.saveLyrics(syncedDocument(for: t2, provider: .lrclib, sourceDuration: nil), for: t2)
        clock.advance(by: 600)
        _ = await cache.loadLyrics(for: t0)
        let mtimeAfterFreshDiskHit = try FileManager.default.attributesOfItem(atPath: t0URL.path)[.modificationDate] as? Date
        XCTAssertEqual(mtimeAfterFreshDiskHit?.timeIntervalSince1970 ?? 0, mtimeBeforeFreshDiskHit.timeIntervalSince1970, accuracy: 1.0)

        // 2. Batch 90% low-water mark eviction: maxDiskEntries == 10 -> 11th entry evicts down to 9!
        for i in 3...10 {
            let tr = Track(id: "batch-\(i)", name: "B\(i)", artist: "A")
            await cache.saveLyrics(syncedDocument(for: tr, provider: .lrclib, sourceDuration: nil), for: tr)
        }
        let countAfterBatchEvict = await cache.cachedTrackCount()
        XCTAssertEqual(countAfterBatchEvict, 9, "Eviction should drop to 90% low-water mark (9 of 10)")

        // 3. memorySelections is bounded by maxMemoryEntries (2) while disk still retains all selections.
        let selTracks = (1...4).map { Track(id: "sel-\($0)", name: "Sel \($0)", artist: "A") }
        for tr in selTracks {
            await cache.saveUserSelection(syncedDocument(for: tr, provider: .local, sourceDuration: nil), for: tr)
        }
        let inMemSelections = await cache.inMemorySelectionCount
        XCTAssertEqual(inMemSelections, 2)
        let reloadedOldSelection = await cache.loadUserSelection(for: selTracks[0])
        XCTAssertEqual(reloadedOldSelection?.trackName, "Sel 1")

        // 4. Corrupt `.json` file in lyricsDirectory is deleted automatically on decode failure.
        let corruptTrack = Track(id: "corrupt-1", name: "Broken", artist: "A")
        let corruptURL = lyricsDir.appendingPathComponent("\(corruptTrack.diskCacheKey).json")
        try Data("{corrupt json".utf8).write(to: corruptURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: corruptURL.path))
        let loadedCorrupt = await cache.loadLyrics(for: corruptTrack)
        XCTAssertNil(loadedCorrupt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: corruptURL.path))

        // 5. `.local` is universally cache-compatible across every ProviderPreference.
        let localDoc = syncedDocument(for: t0, provider: .local, sourceDuration: nil)
        for pref in ProviderPreference.allCases {
            XCTAssertTrue(LyricsCache.isCacheCompatible(localDoc, with: pref))
        }
    }

    func testAskProvidersCancellationNeverEmitsSpuriousTimeoutError() async {
        let (cache, tempDir) = makeServiceCache()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let track = Track(id: "sp:track:cancel-guard", name: "Cancel", artist: "Artist", duration: 200)
        let started = OSAllocatedUnfairLock(initialState: false)
        let slowProvider = StubLyricsProvider(id: .lrclib) { _ in
            started.withLock { $0 = true }
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return nil
        }
        let service = LyricsService(providers: [slowProvider], cache: cache, softDeadline: 5, hardDeadline: 15)

        let task = Task { await service.fetchLyrics(for: track, preference: .lrclibOnly) }
        while !started.withLock({ $0 }) { await Task.yield() }
        task.cancel()
        let result = await task.value

        if case let .failed(message) = result.status {
            XCTAssertFalse(
                message.contains(LyricsProviderError.timedOut(provider: .lrclib).localizedDescription),
                "Parent cancellation must not emit spurious timedOut: \(message)"
            )
        }
    }

    func testNewBilingualLocalizationStringsAreCleanInEnglishAndSimplifiedChinese() {
        func collectTrackBStrings() -> [String] {
            [
                L10n.Providers.local,
                L10n.Presets.lightFrostedTitle,
                L10n.Presets.lightFrostedSubtitle,
                L10n.Settings.showRomanization,
                L10n.Settings.karaokeHighlight,
                L10n.Settings.globalOffset,
                L10n.Settings.globalOffsetHint,
                L10n.Settings.fadeOnHover,
                L10n.Settings.fadeOnHoverHint,
                L10n.Settings.hoverOpacity,
                L10n.Settings.showInMenuBar,
                L10n.Settings.menuBarMaxWidth,
                L10n.Settings.globalHotkeys,
                L10n.Settings.globalHotkeysHint,
                L10n.Settings.hotkeyToggleOverlay,
                L10n.Settings.hotkeyToggleLock,
                L10n.Settings.hotkeyOffsetAdjust,
                L10n.Settings.hotkeyFullLyrics,
                L10n.Settings.shortcutSettingsTabs,
                L10n.MenuBar.tagManual,
                L10n.MenuBar.tagPlain,
                L10n.MenuBar.tagKaraoke,
                L10n.MenuBar.tagRomaji,
                L10n.MenuBar.fullLyricsButton,
                L10n.MenuBar.importLRCButton,
                L10n.MenuBar.exportLRCButton,
                L10n.MenuBar.durationMismatchWarning(12),
                L10n.FullLyrics.windowTitle,
                L10n.FullLyrics.syncToCurrent,
                L10n.FullLyrics.clickToSeekHint,
                L10n.FullLyrics.copyAll,
                L10n.FullLyrics.copiedToast,
                L10n.FullLyrics.emptyTitle,
                L10n.Onboarding.windowTitle,
                L10n.Onboarding.subtitle,
                L10n.Onboarding.stepPermissionTitle,
                L10n.Onboarding.stepPermissionDesc,
                L10n.Onboarding.stepHoverTitle,
                L10n.Onboarding.stepHoverDesc,
                L10n.Onboarding.stepHotkeyTitle,
                L10n.Onboarding.stepHotkeyDesc,
                L10n.Onboarding.getStartedButton
            ]
        }

        let en = L10n.withLanguage(.english) { collectTrackBStrings() }
        let zh = L10n.withLanguage(.simplifiedChinese) { collectTrackBStrings() }
        XCTAssertEqual(en.count, zh.count)
        for (enStr, zhStr) in zip(en, zh) {
            XCTAssertFalse(enStr.isEmpty)
            XCTAssertFalse(zhStr.isEmpty)
            XCTAssertNotEqual(enStr, zhStr)
            XCTAssertFalse(enStr.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }, "Unexpected CJK in EN: \(enStr)")
            XCTAssertTrue(zhStr.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }, "Expected CJK in ZH: \(zhStr)")
        }
    }

    private static func readRequestBody(_ request: URLRequest) -> String {
        if let body = request.httpBody {
            return String(decoding: body, as: UTF8.self)
        }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func makeKugouKRCPayload(from plainKRC: String) throws -> Data {
        let source = Data(plainKRC.utf8)
        var stream = z_stream()
        let initStatus = deflateInit_(&stream, Z_DEFAULT_COMPRESSION, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            throw NSError(domain: "zlib", code: Int(initStatus))
        }
        defer { deflateEnd(&stream) }

        let bound = Int(deflateBound(&stream, uLong(source.count)))
        var compressed = Data(count: max(bound, 64))
        var producedCount = 0
        let status: Int32 = source.withUnsafeBytes { srcRaw in
            compressed.withUnsafeMutableBytes { dstRaw in
                guard
                    let srcPtr = srcRaw.bindMemory(to: Bytef.self).baseAddress,
                    let dstPtr = dstRaw.bindMemory(to: Bytef.self).baseAddress
                else {
                    return Z_MEM_ERROR
                }
                stream.next_in = UnsafeMutablePointer(mutating: srcPtr)
                stream.avail_in = uInt(source.count)
                stream.next_out = dstPtr
                stream.avail_out = uInt(dstRaw.count)
                let ret = deflate(&stream, Z_FINISH)
                producedCount = dstRaw.count - Int(stream.avail_out)
                return ret
            }
        }
        guard status == Z_STREAM_END else {
            throw NSError(domain: "zlib", code: Int(status))
        }
        compressed.count = producedCount

        let key: [UInt8] = [
            0x40, 0x47, 0x61, 0x77, 0x5E, 0x32, 0x74, 0x47,
            0x51, 0x36, 0x31, 0x2D, 0xCE, 0xD2, 0x6E, 0x69
        ]
        var output = Data("krc1".utf8)
        for (index, byte) in compressed.enumerated() {
            output.append(byte ^ key[index & 15])
        }
        return output
    }
}
