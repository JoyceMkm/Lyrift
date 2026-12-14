import Foundation
import os
import XCTest
@testable import LyriftCore

// MARK: - Test Helpers

private final class StubLyricsProvider: LyricsProvider {
    let id: LyricsProviderID
    private let callCountLock = OSAllocatedUnfairLock(initialState: 0)
    private let handler: @Sendable (Track) async throws -> LyricsDocument?

    var callCount: Int {
        callCountLock.withLock { $0 }
    }

    init(
        id: LyricsProviderID,
        handler: @escaping @Sendable (Track) async throws -> LyricsDocument?
    ) {
        self.id = id
        self.handler = handler
    }

    func fetchLyrics(for track: Track) async throws -> LyricsDocument? {
        callCountLock.withLock { $0 += 1 }
        return try await handler(track)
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
        XCTAssertEqual(AppleScriptSpotifyBridge.normalizeDuration(225_000, position: 40), 225.0, accuracy: 0.01)
        // Defensive fallback if a future client ever reports seconds directly
        XCTAssertEqual(AppleScriptSpotifyBridge.normalizeDuration(225, position: 40), 225.0, accuracy: 0.01)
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

        XCTAssertEqual(LyricsProviderID.allCases, [.lrclib, .netease])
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
            [.frostedGlass, .cinemaSubtitle, .minimalFloat, .warmVinyl, .coolMist]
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
}
