import AppKit
import Foundation
import os
import XCTest
@testable import LyriftApp
@testable import LyriftCore

// MARK: - Test Doubles

private final class MockSpotifyBridge: SpotifyBridgeProtocol, Sendable {
    private struct State {
        var running: Bool = true
        var snapshot: PlaybackSnapshot = .idle
        var playPauseError: Error?
        var nextTrackError: Error?
        var previousTrackError: Error?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setRunning(_ running: Bool) {
        lock.withLock { $0.running = running }
    }

    func setSnapshot(_ snapshot: PlaybackSnapshot) {
        lock.withLock {
            $0.running = snapshot.isSpotifyRunning
            $0.snapshot = snapshot
        }
    }

    func setControlErrors(
        playPause: Error? = nil,
        nextTrack: Error? = nil,
        previousTrack: Error? = nil
    ) {
        lock.withLock {
            $0.playPauseError = playPause
            $0.nextTrackError = nextTrack
            $0.previousTrackError = previousTrack
        }
    }

    func isSpotifyRunning() -> Bool {
        lock.withLock { $0.running }
    }

    func fetchSnapshot() async throws -> PlaybackSnapshot {
        lock.withLock { $0.snapshot }
    }

    func playPause() async throws {
        if let err = lock.withLock({ $0.playPauseError }) { throw err }
    }

    func nextTrack() async throws {
        if let err = lock.withLock({ $0.nextTrackError }) { throw err }
    }

    func previousTrack() async throws {
        if let err = lock.withLock({ $0.previousTrackError }) { throw err }
    }
}

private final class MockNetworkMonitor: NetworkPathMonitoring, Sendable {
    private struct State {
        var isStarted = false
        var handler: (@Sendable (Bool) -> Void)?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var isStarted: Bool {
        lock.withLock { $0.isStarted }
    }

    func start(onStatusChange: @escaping @Sendable (Bool) -> Void) {
        lock.withLock {
            $0.isStarted = true
            $0.handler = onStatusChange
        }
    }

    func stop() {
        lock.withLock {
            $0.isStarted = false
            $0.handler = nil
        }
    }

    func emit(satisfied: Bool) {
        let handler = lock.withLock { $0.handler }
        handler?(satisfied)
    }
}

private enum MockLaunchAtLoginError: Error, LocalizedError {
    case permissionDenied

    var errorDescription: String? {
        "Unable to register login item"
    }
}

private final class MockLaunchAtLoginService: LaunchAtLoginControlling, Sendable {
    private struct State: Sendable {
        var currentStatus: LaunchAtLoginStatus
        var nextStatusOverride: LaunchAtLoginStatus?
        var nextError: Error?
        var calls: [Bool] = []
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(initialStatus: LaunchAtLoginStatus = .disabled) {
        self.lock = OSAllocatedUnfairLock(initialState: State(currentStatus: initialStatus))
    }

    var recordedCalls: [Bool] {
        lock.withLock { $0.calls }
    }

    func setCurrentStatus(_ status: LaunchAtLoginStatus) {
        lock.withLock { $0.currentStatus = status }
    }

    func setNextBehavior(status: LaunchAtLoginStatus? = nil, error: Error? = nil) {
        lock.withLock {
            $0.nextStatusOverride = status
            $0.nextError = error
        }
    }

    func status() -> LaunchAtLoginStatus {
        lock.withLock { $0.currentStatus }
    }

    func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginStatus {
        try lock.withLock { state in
            state.calls.append(enabled)
            if let error = state.nextError {
                state.nextError = nil
                throw error
            }
            let updated: LaunchAtLoginStatus
            if let override = state.nextStatusOverride {
                updated = override
                state.nextStatusOverride = nil
            } else {
                updated = enabled ? .enabled : .disabled
            }
            state.currentStatus = updated
            return updated
        }
    }
}

private final class StubLyricsProvider: LyricsProvider, Sendable {
    let id: LyricsProviderID
    private let lock = OSAllocatedUnfairLock(initialState: 0)
    private let handlerLock: OSAllocatedUnfairLock<@Sendable (Track) async throws -> LyricsDocument?>
    private let searchHandlerLock: OSAllocatedUnfairLock<@Sendable (String, Track) async throws -> [LyricsSearchCandidate]>
    private let fetchCandidateHandlerLock: OSAllocatedUnfairLock<@Sendable (LyricsSearchCandidate, Track) async throws -> LyricsDocument?>

    var callCount: Int {
        lock.withLock { $0 }
    }

    init(
        id: LyricsProviderID,
        handler: @escaping @Sendable (Track) async throws -> LyricsDocument?,
        searchHandler: @escaping @Sendable (String, Track) async throws -> [LyricsSearchCandidate] = { _, _ in [] },
        fetchCandidateHandler: @escaping @Sendable (LyricsSearchCandidate, Track) async throws -> LyricsDocument? = { _, _ in nil }
    ) {
        self.id = id
        self.handlerLock = OSAllocatedUnfairLock(initialState: handler)
        self.searchHandlerLock = OSAllocatedUnfairLock(initialState: searchHandler)
        self.fetchCandidateHandlerLock = OSAllocatedUnfairLock(initialState: fetchCandidateHandler)
    }

    func setHandler(_ handler: @escaping @Sendable (Track) async throws -> LyricsDocument?) {
        handlerLock.withLock { $0 = handler }
    }

    func fetchLyrics(for track: Track) async throws -> LyricsDocument? {
        lock.withLock { $0 += 1 }
        let handler = handlerLock.withLock { $0 }
        return try await handler(track)
    }

    func searchCandidates(query: String, for track: Track) async throws -> [LyricsSearchCandidate] {
        let handler = searchHandlerLock.withLock { $0 }
        return try await handler(query, track)
    }

    func fetchCandidate(_ candidate: LyricsSearchCandidate, for track: Track) async throws -> LyricsDocument? {
        let handler = fetchCandidateHandlerLock.withLock { $0 }
        return try await handler(candidate, track)
    }
}

private final class AsyncGate: Sendable {
    private struct State {
        var isOpen = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func wait() async {
        await withCheckedContinuation { continuation in
            let immediate = lock.withLock { state -> Bool in
                if state.isOpen { return true }
                state.waiters.append(continuation)
                return false
            }
            if immediate {
                continuation.resume()
            }
        }
    }

    func open() {
        let waiters = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.isOpen = true
            let pending = state.waiters
            state.waiters.removeAll()
            return pending
        }
        for waiter in waiters {
            waiter.resume()
        }
    }
}

private final class AppMockURLProtocol: URLProtocol, @unchecked Sendable {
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
        config.protocolClasses = [AppMockURLProtocol.self]
        config.httpAdditionalHeaders = ["X-AppTest-Token": token]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let token = request.value(forHTTPHeaderField: "X-AppTest-Token") ?? ""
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

@MainActor
final class AppModelTests: XCTestCase {
    private struct TrackedResources: Sendable {
        var tempDirs: [URL] = []
        var suiteNames: [String] = []
        var urlTokens: [String] = []
    }

    private nonisolated let trackedResources = OSAllocatedUnfairLock(initialState: TrackedResources())

    nonisolated override func tearDown() {
        L10n.overrideLanguage = nil
        let resources = trackedResources.withLock { state -> TrackedResources in
            let drained = state
            state = TrackedResources()
            return drained
        }
        for token in resources.urlTokens {
            AppMockURLProtocol.unregister(token: token)
        }
        for suite in resources.suiteNames {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        for dir in resources.tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        super.tearDown()
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        let name = "com.lyrift.tests.\(UUID().uuidString)"
        trackedResources.withLock { $0.suiteNames.append(name) }
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrift-app-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        trackedResources.withLock { $0.tempDirs.append(dir) }
        return dir
    }

    private func makeLyricsCache() -> LyricsCache {
        let root = makeTempDir()
        return LyricsCache(
            baseCacheDirectory: root.appendingPathComponent("cache"),
            baseSupportDirectory: root.appendingPathComponent("support")
        )
    }

    private func makeMockURLSession(
        handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    ) -> URLSession {
        let token = UUID().uuidString
        trackedResources.withLock { $0.urlTokens.append(token) }
        AppMockURLProtocol.register(token: token, handler: handler)
        return AppMockURLProtocol.makeSession(token: token)
    }

    private func waitUntil(
        timeoutSeconds: Double = 3.0,
        _ condition: () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        return condition()
    }

    // MARK: - 1. Track Switch, Lyrics Load & Event-Driven Timer

    func testTrackSwitchLoadsLyricsSchedulesEventDrivenTimerAndStopsWhenHiddenPausedOrAtLastLine() async {
        let bridge = MockSpotifyBridge()
        let track = Track(id: "spotify:track:sync1", name: "Sync Song", artist: "Artist", duration: 120)
        let doc = LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .lrclib,
            kind: .synced,
            lines: [
                LyricLine(time: 10.0, text: "First line"),
                LyricLine(time: 10.09, text: "Second line"),
                LyricLine(time: 25.0, text: "Final line")
            ]
        )

        let provider = StubLyricsProvider(id: .lrclib) { _ in doc }
        let lyricsService = LyricsService(providers: [provider], cache: makeLyricsCache())
        let monitor = SpotifyPlaybackMonitor(bridge: bridge)
        let defaults = makeIsolatedDefaults()

        // Start playback right at 10.0s so line 0 is active and line 1 is ~0.09s away.
        bridge.setSnapshot(PlaybackSnapshot(status: .playing, track: track, position: 10.0, capturedAt: Date(), isSpotifyRunning: true))

        let model = AppModel(
            monitor: monitor,
            lyricsService: lyricsService,
            networkMonitor: MockNetworkMonitor(),
            userDefaults: defaults,
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )
        model.settings.autoCheckUpdates = false
        model.start()
        defer { model.stop() }

        // Wait for lyrics load and automatic one-shot transition from line 0 -> line 1!
        let reachedLine1 = await waitUntil {
            model.lyricsState.document != nil && model.currentFrame.currentIndex == 1
        }
        XCTAssertTrue(reachedLine1, "Event-driven timer should automatically advance to line 1")
        XCTAssertEqual(model.currentFrame.currentLine?.text, "Second line")
        XCTAssertTrue(model.isRenderTimerScheduled)
        // Next line is at 25.0s (~14.9s away), proving we schedule an event-driven delay instead of 80ms polling!
        XCTAssertGreaterThan(model.scheduledRenderTimerInterval ?? 0, 5.0)

        // Hiding the overlay MUST stop the render timer completely.
        model.settings.isOverlayVisible = false
        XCTAssertFalse(model.shouldDisplayOverlay)
        XCTAssertFalse(model.isRenderTimerScheduled, "Timer must stop when overlay is hidden")

        // Re-showing the overlay MUST immediately recompute and re-arm the timer.
        model.settings.isOverlayVisible = true
        XCTAssertTrue(model.shouldDisplayOverlay)
        XCTAssertTrue(model.isRenderTimerScheduled, "Timer must re-arm when overlay becomes visible again")

        // Pausing playback MUST stop the render timer completely.
        bridge.setSnapshot(PlaybackSnapshot(status: .paused, track: track, position: 12.0, capturedAt: Date(), isSpotifyRunning: true))
        monitor.refreshNow()
        let paused = await waitUntil { model.snapshot.status == .paused }
        XCTAssertTrue(paused)
        XCTAssertFalse(model.isRenderTimerScheduled, "Timer must stop while paused")

        // Seeking onto the final line (no nextTransitionTime) while playing MUST NOT schedule a timer.
        bridge.setSnapshot(PlaybackSnapshot(status: .playing, track: track, position: 26.0, capturedAt: Date(), isSpotifyRunning: true))
        monitor.refreshNow()
        let onFinalLine = await waitUntil { model.currentFrame.currentIndex == 2 }
        XCTAssertTrue(onFinalLine)
        XCTAssertNil(model.currentFrame.nextTransitionTime)
        XCTAssertFalse(model.isRenderTimerScheduled, "Timer must not be scheduled after the final lyric line")
    }

    // MARK: - 2. Podcast & Ad Handling

    func testPodcastAndAdvertisementTracksReportNotApplicableWithoutCallingProviders() async {
        let bridge = MockSpotifyBridge()
        let provider = StubLyricsProvider(id: .lrclib) { track in
            LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .lrclib,
                kind: .synced,
                lines: [LyricLine(time: 1.0, text: "Music line")]
            )
        }
        let lyricsService = LyricsService(providers: [provider], cache: makeLyricsCache())
        let monitor = SpotifyPlaybackMonitor(bridge: bridge)

        let episode = Track(id: "spotify:episode:ep42", name: "Tech Podcast Ep 42", artist: "Host", duration: 1800)
        bridge.setSnapshot(PlaybackSnapshot(status: .playing, track: episode, position: 15, isSpotifyRunning: true))

        let model = AppModel(
            monitor: monitor,
            lyricsService: lyricsService,
            networkMonitor: MockNetworkMonitor(),
            userDefaults: makeIsolatedDefaults(),
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )
        model.settings.autoCheckUpdates = false
        model.start()
        defer { model.stop() }

        let gotEpisode = await waitUntil { model.lyricsState == .notApplicable }
        XCTAssertTrue(gotEpisode)
        XCTAssertEqual(provider.callCount, 0)
        XCTAssertFalse(model.isRenderTimerScheduled)

        // Manual reload on podcast must keep .notApplicable and never call providers.
        model.reloadCurrentLyrics()
        XCTAssertEqual(model.lyricsState, .notApplicable)
        XCTAssertEqual(provider.callCount, 0)

        // Switch to Spotify advertisement -> also .notApplicable with 0 provider calls.
        let ad = Track(id: "spotify:ad:promo99", name: "Sponsor Message", artist: "", duration: 30)
        bridge.setSnapshot(PlaybackSnapshot(status: .playing, track: ad, position: 2, isSpotifyRunning: true))
        monitor.refreshNow()

        let gotAd = await waitUntil { model.snapshot.track?.id == ad.id && model.lyricsState == .notApplicable }
        XCTAssertTrue(gotAd)
        XCTAssertEqual(provider.callCount, 0)

        // Switch to a real music track -> fetches and loads lyrics normally.
        let music = Track(id: "spotify:track:real1", name: "Real Song", artist: "Real Artist", duration: 200)
        bridge.setSnapshot(PlaybackSnapshot(status: .playing, track: music, position: 2, isSpotifyRunning: true))
        monitor.refreshNow()

        let gotMusic = await waitUntil { model.lyricsState.document?.trackID == music.id }
        XCTAssertTrue(gotMusic)
        XCTAssertEqual(provider.callCount, 1)
    }

    // MARK: - 3. Network Failure (.failed), Auto-Retry on Reconnect & Manual Retry

    func testNetworkFailureTransitionsToFailedAndAutoRetriesOnReconnect() async {
        let bridge = MockSpotifyBridge()
        let networkMonitor = MockNetworkMonitor()
        let track = Track(id: "spotify:track:net1", name: "Offline Song", artist: "Artist", duration: 180)
        let doc = LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .lrclib,
            kind: .synced,
            lines: [LyricLine(time: 1.0, text: "Recovered lyric")]
        )

        let shouldFail = OSAllocatedUnfairLock(initialState: true)
        let provider = StubLyricsProvider(id: .lrclib) { _ in
            if shouldFail.withLock({ $0 }) {
                throw LyricsProviderError.httpError(provider: .lrclib, statusCode: 503)
            }
            return doc
        }
        let lyricsService = LyricsService(providers: [provider], cache: makeLyricsCache())
        let monitor = SpotifyPlaybackMonitor(bridge: bridge)

        bridge.setSnapshot(PlaybackSnapshot(status: .playing, track: track, position: 5, isSpotifyRunning: true))

        let model = AppModel(
            monitor: monitor,
            lyricsService: lyricsService,
            networkMonitor: networkMonitor,
            userDefaults: makeIsolatedDefaults(),
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )
        model.settings.autoCheckUpdates = false
        model.start()
        defer { model.stop() }

        XCTAssertTrue(networkMonitor.isStarted)

        // Network failure must set `.failed`, NEVER `.notFound`.
        let enteredFailed = await waitUntil {
            if case .failed = model.lyricsState { return true }
            return false
        }
        XCTAssertTrue(enteredFailed)
        XCTAssertNotEqual(model.lyricsState, .notFound)

        // Simulate offline -> online recovery transition: AppModel must auto-retry!
        networkMonitor.emit(satisfied: false)
        try? await Task.sleep(nanoseconds: 30_000_000)

        shouldFail.withLock { $0 = false }
        networkMonitor.emit(satisfied: true)

        let autoRecovered = await waitUntil { model.lyricsState == .loaded(doc, fromCache: false) }
        XCTAssertTrue(autoRecovered, "Restoring network connectivity must automatically retry failed lyrics fetch")
        XCTAssertEqual(provider.callCount, 2)

        // Verify manual retry after a forced failure also recovers cleanly.
        shouldFail.withLock { $0 = true }
        model.reloadCurrentLyrics()
        let failedAgain = await waitUntil {
            if case .failed = model.lyricsState { return true }
            return false
        }
        XCTAssertTrue(failedAgain)

        shouldFail.withLock { $0 = false }
        model.reloadCurrentLyrics()
        let manuallyRecovered = await waitUntil { model.lyricsState == .loaded(doc, fromCache: false) }
        XCTAssertTrue(manuallyRecovered)
    }

    func testOfflineFallbackStaysOnScreenAndIsReplacedOnReconnect() async {
        let bridge = MockSpotifyBridge()
        let networkMonitor = MockNetworkMonitor()
        let track = Track(id: "spotify:track:net2", name: "Cached Song", artist: "Artist", duration: 180)
        func document(_ provider: LyricsProviderID) -> LyricsDocument {
            LyricsDocument(
                trackID: track.id, trackName: track.name, artistName: track.artist, provider: provider,
                kind: .synced, lines: [LyricLine(time: 1.0, text: "\(provider.rawValue) lyric")], sourceDuration: 180
            )
        }
        let lrclibDoc = document(.lrclib)
        let kugouDoc = document(.kugou)
        let cache = makeLyricsCache()
        await cache.saveLyrics(lrclibDoc, for: track)
        await cache.saveOffset(-1.5, for: track)

        let isOnline = OSAllocatedUnfairLock(initialState: false)
        let retried = AsyncGate()
        let releaseRetry = AsyncGate()
        let kugou = StubLyricsProvider(id: .kugou) { _ in
            guard isOnline.withLock({ $0 }) else { throw URLError(.notConnectedToInternet) }
            retried.open()
            await releaseRetry.wait()
            return kugouDoc
        }
        let monitor = SpotifyPlaybackMonitor(bridge: bridge)
        bridge.setSnapshot(PlaybackSnapshot(status: .playing, track: track, position: 5, isSpotifyRunning: true))
        let model = AppModel(
            monitor: monitor,
            lyricsService: LyricsService(providers: [kugou], cache: cache),
            networkMonitor: networkMonitor,
            userDefaults: makeIsolatedDefaults(),
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )
        model.settings.autoCheckUpdates = false
        model.settings.providerPreference = .kugouFirst
        model.start()
        defer { model.stop() }

        let showsFallback = await waitUntil { model.lyricsState == .loaded(lrclibDoc, fromCache: true) }
        XCTAssertTrue(showsFallback)
        XCTAssertEqual(model.userOffset, -1.5)
        let askedOffline = await waitUntil { kugou.callCount == 1 }
        XCTAssertTrue(askedOffline)

        networkMonitor.emit(satisfied: false)
        try? await Task.sleep(nanoseconds: 30_000_000)
        isOnline.withLock { $0 = true }
        networkMonitor.emit(satisfied: true)
        await retried.wait()
        XCTAssertEqual(model.lyricsState, .loaded(lrclibDoc, fromCache: true), "The cached lyrics must not blink away")

        releaseRetry.open()
        let improved = await waitUntil { model.lyricsState == .loaded(kugouDoc, fromCache: false) }
        XCTAssertTrue(improved)
    }

    // MARK: - 4. userOffset Race Condition Safety

    func testInFlightFetchAndReloadNeverClobberUserOffsetAdjustments() async {
        let bridge = MockSpotifyBridge()
        let track1 = Track(id: "spotify:track:offset1", name: "Offset Song", artist: "Artist", duration: 200)
        let track2 = Track(id: "spotify:track:offset2", name: "Second Song", artist: "Artist", duration: 200)

        let cache = makeLyricsCache()
        await cache.saveOffset(-1.5, for: track2)

        let enteredFetch = AsyncGate()
        let releaseFetch = AsyncGate()
        let provider = StubLyricsProvider(id: .lrclib) { track in
            if track.id == track1.id {
                enteredFetch.open()
                await releaseFetch.wait()
            }
            return LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .lrclib,
                kind: .synced,
                lines: [LyricLine(time: 10.0, text: "Line")]
            )
        }
        let lyricsService = LyricsService(providers: [provider], cache: cache)
        let monitor = SpotifyPlaybackMonitor(bridge: bridge)

        bridge.setSnapshot(PlaybackSnapshot(status: .playing, track: track1, position: 10, isSpotifyRunning: true))

        let model = AppModel(
            monitor: monitor,
            lyricsService: lyricsService,
            networkMonitor: MockNetworkMonitor(),
            userDefaults: makeIsolatedDefaults(),
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )
        model.settings.autoCheckUpdates = false
        model.start()
        defer {
            releaseFetch.open()
            model.stop()
        }

        await enteredFetch.wait()
        // Wait until AppModel has processed the snapshot and entered .loading.
        let isLoading = await waitUntil { model.lyricsState == .loading && model.snapshot.track?.id == track1.id }
        XCTAssertTrue(isLoading)

        // User adjusts offset while initial fetch is STILL in flight.
        model.adjustOffset(by: 0.5)
        model.adjustOffset(by: 0.5)
        XCTAssertEqual(model.userOffset, 1.0, accuracy: 0.001)

        // Release in-flight fetch -> must NOT clobber userOffset back to 0.0!
        releaseFetch.open()
        let loaded = await waitUntil { model.lyricsState.document?.trackID == track1.id }
        XCTAssertTrue(loaded)
        XCTAssertEqual(model.userOffset, 1.0, accuracy: 0.001, "In-flight fetch must not overwrite userOffset")

        // Reloading lyrics for the same track must also preserve userOffset.
        model.reloadCurrentLyrics()
        let reloaded = await waitUntil { model.lyricsState.document?.trackID == track1.id && provider.callCount >= 2 }
        XCTAssertTrue(reloaded)
        XCTAssertEqual(model.userOffset, 1.0, accuracy: 0.001, "reloadCurrentLyrics must not overwrite userOffset")

        // Switching to a new track loads that track's persisted offset (-1.5s).
        bridge.setSnapshot(PlaybackSnapshot(status: .playing, track: track2, position: 10, isSpotifyRunning: true))
        monitor.refreshNow()
        let loadedTrack2 = await waitUntil { model.lyricsState.document?.trackID == track2.id }
        XCTAssertTrue(loadedTrack2)
        XCTAssertEqual(model.userOffset, -1.5, accuracy: 0.001)
    }

    // MARK: - 5. Overlay Visibility & Option Key Gating

    func testShouldDisplayOverlayNeverPopsUpOnOptionWhenSpotifyStoppedOrHidden() async {
        let bridge = MockSpotifyBridge()
        bridge.setRunning(false)
        let monitor = SpotifyPlaybackMonitor(bridge: bridge)
        let model = AppModel(
            monitor: monitor,
            lyricsService: LyricsService(providers: [], cache: makeLyricsCache()),
            networkMonitor: MockNetworkMonitor(),
            userDefaults: makeIsolatedDefaults(),
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )
        model.settings.autoCheckUpdates = false

        // Spotify not running + locked -> overlay hidden, and pressing Option MUST NOT pop it up!
        XCTAssertFalse(model.shouldDisplayOverlay)
        model.isOptionKeyPressed = true
        XCTAssertFalse(model.shouldDisplayOverlay, "Holding Option must never force-show overlay when Spotify is stopped")
        XCTAssertFalse(model.isInteractiveMode)
        model.isOptionKeyPressed = false

        // Explicit unlock DOES show overlay for positioning.
        model.settings.isClickThroughLocked = false
        XCTAssertTrue(model.shouldDisplayOverlay)
        XCTAssertTrue(model.isInteractiveMode)
        model.settings.isClickThroughLocked = true
        XCTAssertFalse(model.shouldDisplayOverlay)

        // Opening Settings window DOES show overlay for preview/positioning.
        model.isSettingsWindowOpen = true
        XCTAssertTrue(model.shouldDisplayOverlay)
        model.isSettingsWindowOpen = false
        XCTAssertFalse(model.shouldDisplayOverlay)

        // When Spotify is playing and locked, overlay IS visible and Option activates interactive mode.
        let track = Track(id: "spotify:track:play1", name: "Playing", artist: "Artist", duration: 180)
        bridge.setSnapshot(PlaybackSnapshot(status: .playing, track: track, position: 5, isSpotifyRunning: true))
        model.start()
        defer { model.stop() }

        let playing = await waitUntil { model.snapshot.status == .playing }
        XCTAssertTrue(playing)
        XCTAssertTrue(model.shouldDisplayOverlay)
        XCTAssertFalse(model.isInteractiveMode)

        model.isOptionKeyPressed = true
        XCTAssertTrue(model.isInteractiveMode)

        // When user hides overlay completely, Option must not show or activate it.
        model.settings.isOverlayVisible = false
        XCTAssertFalse(model.shouldDisplayOverlay)
        XCTAssertFalse(model.isInteractiveMode)
        XCTAssertFalse(model.isOptionKeyPressed)
    }

    func testOptionInteractionGateClampingPanelSizingAndSettingsPreview() {
        var gate = OptionInteractionGate(holdThreshold: 0.30, proximityPadding: 24)
        let panelFrame = NSRect(x: 400, y: 100, width: 600, height: 150)
        let pillFrame = NSRect(x: 500, y: 108, width: 400, height: 80)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // 1. Base overlay hidden -> never activates even when cursor is right on pill.
        XCTAssertFalse(gate.evaluate(
            flags: .option,
            mouseLocation: NSPoint(x: 600, y: 140),
            pillScreenFrame: pillFrame,
            panelScreenFrame: panelFrame,
            baseOverlayVisible: false,
            isClickThroughLocked: true,
            now: t0
        ))

        // 2. Modifier chords (⌥⌘, ⌥⇧, ⌥⌃) -> never activate even when hovering pill.
        for chord: NSEvent.ModifierFlags in [[.option, .command], [.option, .shift], [.option, .control]] {
            XCTAssertFalse(gate.evaluate(
                flags: chord,
                mouseLocation: NSPoint(x: 600, y: 140),
                pillScreenFrame: pillFrame,
                panelScreenFrame: panelFrame,
                baseOverlayVisible: true,
                isClickThroughLocked: true,
                now: t0
            ))
        }

        // 3. Pure ⌥ with cursor within 24pt of pill -> activates immediately (0ms).
        XCTAssertTrue(gate.evaluate(
            flags: .option,
            mouseLocation: NSPoint(x: 480, y: 140), // 20pt left of pill (within 24pt padding)
            pillScreenFrame: pillFrame,
            panelScreenFrame: panelFrame,
            baseOverlayVisible: true,
            isClickThroughLocked: true,
            now: t0
        ))

        // 4. Cursor exits panel while pointer is NOT pressed -> deactivates.
        XCTAssertFalse(gate.evaluate(
            flags: .option,
            mouseLocation: NSPoint(x: 100, y: 500),
            pillScreenFrame: pillFrame,
            panelScreenFrame: panelFrame,
            baseOverlayVisible: true,
            isClickThroughLocked: true,
            isPointerPressed: false,
            now: t0.addingTimeInterval(0.05)
        ))

        // 5. Pure ⌥ pressed far away from panel -> stays inactive even after 500ms if cursor stays outside.
        gate.reset()
        XCTAssertFalse(gate.evaluate(
            flags: .option,
            mouseLocation: NSPoint(x: 50, y: 500),
            pillScreenFrame: pillFrame,
            panelScreenFrame: panelFrame,
            baseOverlayVisible: true,
            isClickThroughLocked: true,
            now: t0
        ))
        XCTAssertFalse(gate.evaluate(
            flags: .option,
            mouseLocation: NSPoint(x: 60, y: 500),
            pillScreenFrame: pillFrame,
            panelScreenFrame: panelFrame,
            baseOverlayVisible: true,
            isClickThroughLocked: true,
            now: t0.addingTimeInterval(0.50)
        ))

        // 6. While pure ⌥ has been held >= 300ms and cursor moves into panel -> activates!
        XCTAssertTrue(gate.evaluate(
            flags: .option,
            mouseLocation: NSPoint(x: 420, y: 230), // inside panel (control bar zone), outside pill
            pillScreenFrame: pillFrame,
            panelScreenFrame: panelFrame,
            baseOverlayVisible: true,
            isClickThroughLocked: true,
            now: t0.addingTimeInterval(0.55)
        ))

        // 7. Releasing ⌥ (including via Secure Input live flag verification) clears state cleanly.
        XCTAssertFalse(gate.evaluate(
            flags: [],
            mouseLocation: NSPoint(x: 600, y: 140),
            pillScreenFrame: pillFrame,
            panelScreenFrame: panelFrame,
            baseOverlayVisible: true,
            isClickThroughLocked: true,
            now: t0.addingTimeInterval(0.60)
        ))
        XCTAssertNil(gate.optionHeldSince)

        // 8. Tightened panelSize & clampedAnchor prevents clipping behind macOS menu bar / notch.
        let defaultSettings = AppSettings()
        let lockedSize = FloatingLyricsPanelController.panelSize(for: defaultSettings, isInteractive: false)
        let interactiveSize = FloatingLyricsPanelController.panelSize(for: defaultSettings, isInteractive: true)
        XCTAssertLessThan(lockedSize.height, 150)
        XCTAssertLessThan(interactiveSize.height, 190)
        XCTAssertGreaterThan(interactiveSize.height, lockedSize.height)

        let screenBounds = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let clamped = FloatingLyricsPanelController.clampedAnchor(
            centerX: 720,
            bottomY: 850, // way too high near top edge
            panelHeight: interactiveSize.height,
            bounds: screenBounds
        )
        XCTAssertLessThanOrEqual(
            clamped.bottomY + interactiveSize.height,
            screenBounds.maxY - 8,
            "clampedAnchor must keep bottomY + panelHeight <= bounds.maxY - 8"
        )

        // 9. SettingsView preview secondary line: singleLine + showTranslation without translation must NOT show nextLine.
        let frameNoTranslation = SyncedLyricsFrame(
            currentIndex: 0,
            currentLine: LyricLine(time: 1, text: "Current line", translation: nil),
            nextLine: LyricLine(time: 5, text: "Next line"),
            lineProgress: 0.2,
            nextTransitionTime: 5
        )
        var singleSettings = AppSettings(displayMode: .singleLine, showTranslation: true)
        XCTAssertNil(
            SettingsView.resolvedPreviewSecondaryLine(settings: singleSettings, currentFrame: frameNoTranslation),
            "singleLine + showTranslation without a real translation must not falsely preview nextLine"
        )

        let frameWithTranslation = SyncedLyricsFrame(
            currentIndex: 0,
            currentLine: LyricLine(time: 1, text: "Current line", translation: "当前行翻译"),
            nextLine: LyricLine(time: 5, text: "Next line"),
            lineProgress: 0.2,
            nextTransitionTime: 5
        )
        XCTAssertEqual(
            SettingsView.resolvedPreviewSecondaryLine(settings: singleSettings, currentFrame: frameWithTranslation),
            "当前行翻译"
        )

        singleSettings.showTranslation = false
        XCTAssertNil(SettingsView.resolvedPreviewSecondaryLine(settings: singleSettings, currentFrame: frameWithTranslation))

        let dualSettings = AppSettings(displayMode: .dualLine, showTranslation: true)
        XCTAssertEqual(
            SettingsView.resolvedPreviewSecondaryLine(settings: dualSettings, currentFrame: frameNoTranslation),
            "Next line"
        )

        // During an intro the primary line is the sample text, so the secondary line has to be too.
        let introFrame = SyncedLyricsFrame(
            currentIndex: nil, currentLine: nil, nextLine: LyricLine(time: 5, text: "First real line"),
            lineProgress: 0, nextTransitionTime: 5
        )
        XCTAssertEqual(
            SettingsView.resolvedPreviewSecondaryLine(settings: dualSettings, currentFrame: introFrame),
            L10n.Settings.previewSampleSecondary
        )
    }

    // MARK: - 6. Debounced Settings Save & Legacy Repository Migration

    func testDebouncedSettingsSaveFlushesOnStopAndLegacyUpdateRepositoryIgnored() async throws {
        let defaults = makeIsolatedDefaults()
        let model = AppModel(
            monitor: SpotifyPlaybackMonitor(bridge: MockSpotifyBridge()),
            lyricsService: LyricsService(providers: [], cache: makeLyricsCache()),
            networkMonitor: MockNetworkMonitor(),
            userDefaults: defaults,
            settingsSaveDebounceNanoseconds: 400_000_000, // 400ms
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )

        // Rapid slider-style mutations should NOT immediately write to UserDefaults.
        model.settings.fontSize = 26
        model.settings.fontSize = 28
        model.settings.fontSize = 34
        model.settings.backdropOpacity = 0.85
        XCTAssertEqual(AppSettings.load(from: defaults).fontSize, AppSettings.defaultFontSize)

        // Calling stop() MUST flush pending save synchronously!
        model.stop()
        let persisted = AppSettings.load(from: defaults)
        XCTAssertEqual(persisted.fontSize, 34)
        XCTAssertEqual(persisted.backdropOpacity, 0.85, accuracy: 0.001)

        // Verify natural debounce flush as well (with short 40ms debounce).
        let defaults2 = makeIsolatedDefaults()
        let model2 = AppModel(
            monitor: SpotifyPlaybackMonitor(bridge: MockSpotifyBridge()),
            lyricsService: LyricsService(providers: [], cache: makeLyricsCache()),
            networkMonitor: MockNetworkMonitor(),
            userDefaults: defaults2,
            settingsSaveDebounceNanoseconds: 40_000_000,
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )
        model2.settings.maxOverlayWidth = 960
        XCTAssertEqual(AppSettings.load(from: defaults2).maxOverlayWidth, AppSettings.defaultOverlayWidth)
        let savedAfterDebounce = await waitUntil { AppSettings.load(from: defaults2).maxOverlayWidth == 960 }
        XCTAssertTrue(savedAfterDebounce)
        model2.stop()

        // Verify legacy JSON with `updateRepository` decodes silently and re-encoding omits `updateRepository`.
        let legacyJSON = """
        {
            "fontSize": 30,
            "autoCheckUpdates": false,
            "updateRepository": "attacker/evil-fork"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
        XCTAssertEqual(decoded.fontSize, 30)
        XCTAssertFalse(decoded.autoCheckUpdates)

        let reencoded = try JSONEncoder().encode(decoded)
        let reencodedString = String(decoding: reencoded, as: UTF8.self)
        XCTAssertFalse(reencodedString.contains("updateRepository"), "Encoded AppSettings must not emit removed updateRepository key")
    }

    // MARK: - 7. Update State Machine, Re-entrancy Guard, canAutoInstall & Periodic Check

    func testUpdateStateMachineReentrancyCanAutoInstallErrorSurfacingAndPeriodicCheck() async {
        let archToken = UpdateArchitecture.current.rawValue
        let requestCount = OSAllocatedUnfairLock(initialState: 0)
        let requestedPaths = OSAllocatedUnfairLock<[String]>(initialState: [])

        let releaseJSON = """
        {
          "tag_name": "v0.2.0",
          "name": "Lyrift 0.2.0",
          "body": "Improvements",
          "html_url": "https://github.com/JoyceMkm/Lyrift/releases/tag/v0.2.0",
          "assets": [
            {
              "name": "Lyrift-0.2.0-\(archToken).dmg",
              "browser_download_url": "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-\(archToken).dmg"
            },
            {
              "name": "Lyrift-0.2.0-\(archToken).dmg.sha256",
              "browser_download_url": "https://github.com/JoyceMkm/Lyrift/releases/download/v0.2.0/Lyrift-0.2.0-\(archToken).dmg.sha256"
            }
          ]
        }
        """

        let downloadCount = OSAllocatedUnfairLock(initialState: 0)
        let session = makeMockURLSession { request in
            let url = request.url!
            if url.host == "api.github.com" {
                requestCount.withLock { $0 += 1 }
                requestedPaths.withLock { $0.append(url.path) }
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(releaseJSON.utf8))
            }
            // Simulate slow/failing DMG download when installer runs.
            downloadCount.withLock { $0 += 1 }
            Thread.sleep(forTimeInterval: 0.12)
            let resp = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (resp, Data("server error".utf8))
        }

        // Create a dummy writable `.app` bundle so pre-flight target validation passes and hits the download stage.
        let dummyApp = makeTempDir().appendingPathComponent("Lyrift.app", isDirectory: true)
        try? FileManager.default.createDirectory(at: dummyApp, withIntermediateDirectories: true)

        var openedURLs: [URL] = []
        let model = AppModel(
            monitor: SpotifyPlaybackMonitor(bridge: MockSpotifyBridge()),
            lyricsService: LyricsService(providers: [], cache: makeLyricsCache()),
            updateService: UpdateService(session: session),
            updateInstaller: UpdateInstaller(session: session),
            networkMonitor: MockNetworkMonitor(),
            userDefaults: makeIsolatedDefaults(),
            initialUpdateCheckDelayNanoseconds: 25_000_000,
            periodicUpdateCheckIntervalNanoseconds: 60_000_000,
            currentVersionProvider: { SemanticVersion(major: 0, minor: 1, patch: 0) },
            updateTargetAppURL: dummyApp,
            terminateApp: {},
            openURL: { openedURLs.append($0) }
        )

        // 1. Manual checkForUpdates always targets UpdateService.defaultRepository and surfaces .available.
        model.checkForUpdates(silent: false)
        let gotAvailable = await waitUntil {
            if case .available = model.updateState { return true }
            return false
        }
        XCTAssertTrue(gotAvailable)
        XCTAssertEqual(requestedPaths.withLock { $0.first }, "/repos/\(UpdateService.defaultRepository)/releases/latest")

        guard case let .available(release) = model.updateState else {
            return XCTFail("Expected .available")
        }
        XCTAssertTrue(release.canAutoInstall)

        // 2. installUpdate re-entrancy guard: second call while .installing must be ignored!
        model.installUpdate(release)
        if case .installing = model.updateState {
            // Expected immediate transition into .installing
        } else {
            XCTFail("Expected immediate .installing state")
        }
        model.installUpdate(release) // Re-entrant call -> must be ignored!
        model.checkForUpdates(silent: false) // Check while installing -> must also be ignored!

        // Wait for installer failure (checksum/DMG download error) -> surfaces .failed visibly!
        let gotFailed = await waitUntil {
            if case .failed = model.updateState { return true }
            return false
        }
        XCTAssertTrue(gotFailed)
        XCTAssertEqual(downloadCount.withLock { $0 }, 1, "Re-entrant installUpdate must not trigger duplicate downloads")

        // Dismiss clears .failed back to .idle.
        model.dismissUpdateError()
        XCTAssertEqual(model.updateState, .idle)

        // 3. Release with canAutoInstall == false opens release page instead of failing install!
        let manualRelease = ReleaseInfo(
            tagName: "v0.3.0",
            version: SemanticVersion(major: 0, minor: 3, patch: 0),
            title: "Lyrift 0.3.0",
            notes: "",
            htmlURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/tag/v0.3.0")!,
            dmgDownloadURL: nil,
            dmgFileName: nil,
            sha256DownloadURL: nil,
            publishedAt: nil
        )
        XCTAssertFalse(manualRelease.canAutoInstall)
        model.installUpdate(manualRelease)
        XCTAssertEqual(openedURLs, [manualRelease.htmlURL])
        XCTAssertEqual(model.updateState, .idle)

        // 4. Periodic update task checks on launch + periodically, and stops cleanly on stop().
        let countBeforeStart = requestCount.withLock { $0 }
        model.settings.autoCheckUpdates = true
        model.start()
        let gotPeriodicChecks = await waitUntil { requestCount.withLock { $0 } >= countBeforeStart + 2 }
        XCTAssertTrue(gotPeriodicChecks, "Periodic update task should run launch check and subsequent interval check")

        model.stop()
        let countAfterStop = requestCount.withLock { $0 }
        try? await Task.sleep(nanoseconds: 140_000_000)
        XCTAssertEqual(requestCount.withLock { $0 }, countAfterStop, "stop() must cancel periodic update task cleanly")
    }

    // MARK: - 8. Playback Control Error Surfacing

    func testPlaybackControlsSurfaceErrorsInsteadOfSilentTry() async {
        let bridge = MockSpotifyBridge()
        let monitor = SpotifyPlaybackMonitor(bridge: bridge)
        let model = AppModel(
            monitor: monitor,
            lyricsService: LyricsService(providers: [], cache: makeLyricsCache()),
            networkMonitor: MockNetworkMonitor(),
            userDefaults: makeIsolatedDefaults(),
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )

        bridge.setControlErrors(playPause: SpotifyBridgeError.automationPermissionDenied)
        model.playPause()
        let denied = await waitUntil { model.isAutomationPermissionDenied }
        XCTAssertTrue(denied)

        bridge.setControlErrors(nextTrack: SpotifyBridgeError.scriptExecutionFailed("Timed out (-1712)"))
        model.nextTrack()
        let gotBridgeErr = await waitUntil { model.lastBridgeError?.contains("-1712") == true }
        XCTAssertTrue(gotBridgeErr)

        bridge.setControlErrors()
        model.previousTrack()
        let cleared = await waitUntil { !model.isAutomationPermissionDenied && model.lastBridgeError == nil }
        XCTAssertTrue(cleared)
    }

    // MARK: - 9. Bilingual Localization (en + zh-Hans)

    func testBilingualLocalizationEnglishAndSimplifiedChinese() {
        // Language resolution rules
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: ["en-US", "zh-Hans-CN"]), .english)
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: ["zh-Hans-CN", "en-US"]), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: ["zh-Hant-TW"]), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: ["ja-JP", "zh-Hans"]), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: ["fr-FR", "de-DE"]), .english)
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: []), .english)

        func containsCJK(_ text: String) -> Bool {
            text.unicodeScalars.contains { scalar in
                (0x4E00...0x9FFF).contains(scalar.value)
            }
        }

        // Collect representative strings across LyriftCore models, errors, and LyriftApp UI.
        func collectStrings() -> [String] {
            var values: [String] = []
            values += LyricsDisplayMode.allCases.map(\.title)
            values += BackdropStyle.allCases.map(\.title)
            values += TextEffectStyle.allCases.map(\.title)
            values += ProviderPreference.allCases.map(\.title)
            values += LyricsFontFamily.allCases.map(\.title)
            values += LyricsFontWeight.allCases.map(\.title)
            values += AccentColorPreset.allCases.map(\.title)
            values += LyricsStylePreset.allCases.map(\.title)
            values += LyricsStylePreset.allCases.map(\.subtitle)
            values.append(LyricsProviderID.netease.displayName)
            values.append(LyricsProviderID.kugou.displayName)
            values.append(L10n.Providers.kugou)

            values.append(SpotifyBridgeError.notRunning.localizedDescription)
            values.append(SpotifyBridgeError.automationPermissionDenied.localizedDescription)
            values.append(SpotifyBridgeError.scriptExecutionFailed("x").localizedDescription)
            values.append(LyricsProviderError.apiError(provider: .netease, code: 400, message: "bad").localizedDescription)
            values.append(LyricsProviderError.invalidResponse(provider: .lrclib).localizedDescription)
            values.append(LyricsProviderError.invalidResponse(provider: .kugou).localizedDescription)
            values.append(UpdateError.missingDownloadAsset.localizedDescription)
            values.append(UpdateError.missingChecksumAsset.localizedDescription)
            values.append(UpdateError.checksumMismatch(expected: "a", actual: "b").localizedDescription)
            values.append(UpdateError.appTranslocated("/tmp/x").localizedDescription)

            values += [
                L10n.Presets.sectionTitle,
                L10n.Presets.restoreDefaults,
                L10n.Presets.custom,
                L10n.Overlay.waitingForSpotify,
                L10n.Overlay.instrumentalTitle,
                L10n.Overlay.dragToMoveHint,
                L10n.Overlay.lyricsFetchFailedHint,
                L10n.Overlay.lyricsFetchFailedLockedHint,
                L10n.Overlay.unlockClickThroughHelp,
                L10n.Settings.hideWhenPausedInactiveHint,
                L10n.Overlay.podcastStatus,
                L10n.Overlay.advertisementStatus,
                L10n.MenuBar.permissionTitle,
                L10n.MenuBar.sourceFailed,
                L10n.MenuBar.sourcePodcast,
                L10n.MenuBar.statusPlaying,
                L10n.MenuBar.statusPaused,
                L10n.MenuBar.statusIdle,
                L10n.MenuBar.tileLyricsVisible,
                L10n.MenuBar.tileLyricsOn,
                L10n.MenuBar.tileLyricsOff,
                L10n.MenuBar.tileClickThrough,
                L10n.MenuBar.tileLocked,
                L10n.MenuBar.tileUnlocked,
                L10n.MenuBar.syncOffset,
                L10n.MenuBar.translationShort,
                L10n.MenuBar.checkUpdatesHelp,
                L10n.MenuBar.openSettingsHelp,
                L10n.Update.updateFailedTitle,
                L10n.Update.openReleasePageButton,
                L10n.Update.stageDownloading(50),
                L10n.Settings.tabAppearance,
                L10n.Settings.tabOverlay,
                L10n.Settings.tabGeneral,
                L10n.Settings.wallpaperDark,
                L10n.Settings.wallpaperLight,
                L10n.Settings.wallpaperAurora,
                L10n.Settings.wallpaperStudio,
                L10n.Settings.sectionSystem,
                L10n.Settings.launchAtLogin,
                L10n.Settings.launchAtLoginRequiresApproval,
                L10n.Settings.launchAtLoginUnbundledHint,
                L10n.Settings.openLoginItems,
                L10n.Settings.shortcutsFocusedNote,
                L10n.Settings.offsetsPreservedNote,
                L10n.Settings.sectionAboutUpdate,
                L10n.Settings.checkNow,
                L10n.Settings.providerAuto,
                L10n.Settings.providerKugouFirst,
                L10n.Settings.cachedTrackCount(3),
                L10n.Settings.autoCheckUpdates,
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
            return values
        }

        let enStrings = L10n.withLanguage(.english) { collectStrings() }
        let zhStrings = L10n.withLanguage(.simplifiedChinese) { collectStrings() }

        XCTAssertEqual(enStrings.count, zhStrings.count)
        for (en, zh) in zip(enStrings, zhStrings) {
            XCTAssertFalse(en.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(zh.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(containsCJK(en), "English localization must not contain CJK characters: '\(en)'")
            XCTAssertTrue(containsCJK(zh), "Simplified Chinese localization should contain CJK characters: '\(zh)'")
            XCTAssertNotEqual(en, zh)
        }
    }

    // MARK: - 10. Style Presets, Launch at Login & Design Helpers

    func testAppModelStylePresetsAndRestoreDefaultAppearance() {
        let defaults = makeIsolatedDefaults()
        let model = AppModel(
            monitor: SpotifyPlaybackMonitor(bridge: MockSpotifyBridge()),
            lyricsService: LyricsService(providers: [], cache: makeLyricsCache()),
            networkMonitor: MockNetworkMonitor(),
            launchAtLoginService: MockLaunchAtLoginService(initialStatus: .disabled),
            userDefaults: defaults,
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )

        var settingsChangesCount = 0
        model.onSettingsChanged = { _ in settingsChangesCount += 1 }

        XCTAssertEqual(model.settings.matchingStylePreset, .frostedGlass)

        model.applyStylePreset(.warmVinyl)
        XCTAssertEqual(model.settings.matchingStylePreset, .warmVinyl)
        XCTAssertEqual(model.settings.fontFamily, .serif)
        XCTAssertEqual(model.settings.backdropOpacity, 0.76, accuracy: 0.001)
        XCTAssertEqual(settingsChangesCount, 1)

        model.settings.displayMode = .singleLine
        model.settings.showTranslation = false
        model.settings.maxOverlayWidth = 1040
        model.settings.hideWhenPaused = true

        model.applyStylePreset(.cinemaSubtitle)
        XCTAssertEqual(model.settings.matchingStylePreset, .cinemaSubtitle)
        XCTAssertEqual(model.settings.textEffect, .crispOutline)
        XCTAssertEqual(model.settings.backdropStyle, .shadowTextOnly)

        model.restoreDefaultAppearance()
        XCTAssertEqual(model.settings.matchingStylePreset, .frostedGlass)
        XCTAssertEqual(model.settings.displayMode, .dualLine)
        XCTAssertTrue(model.settings.showTranslation)
        XCTAssertEqual(model.settings.maxOverlayWidth, AppSettings.defaultOverlayWidth)
        XCTAssertTrue(model.settings.hideWhenPaused)

        model.flushPendingSettingsSave()
        let persisted = AppSettings.load(from: defaults)
        XCTAssertEqual(persisted.matchingStylePreset, .frostedGlass)
        XCTAssertTrue(persisted.hideWhenPaused)
    }

    func testAppModelLaunchAtLoginStatesErrorsAndUnbundledFallback() throws {
        // SystemLaunchAtLoginService degrades cleanly to `.unavailable` outside a `.app` bundle.
        let unbundledService = SystemLaunchAtLoginService(bundleURL: URL(fileURLWithPath: "/tmp/Lyrift"))
        XCTAssertEqual(unbundledService.status(), .unavailable)
        XCTAssertEqual(try unbundledService.setEnabled(true), .unavailable)
        XCTAssertEqual(try unbundledService.setEnabled(false), .unavailable)

        let mockLogin = MockLaunchAtLoginService(initialStatus: .disabled)
        var openedURLs: [URL] = []
        let model = AppModel(
            monitor: SpotifyPlaybackMonitor(bridge: MockSpotifyBridge()),
            lyricsService: LyricsService(providers: [], cache: makeLyricsCache()),
            networkMonitor: MockNetworkMonitor(),
            launchAtLoginService: mockLogin,
            userDefaults: makeIsolatedDefaults(),
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000,
            openURL: { openedURLs.append($0) }
        )

        XCTAssertEqual(model.launchAtLoginStatus, .disabled)
        XCTAssertFalse(model.isLaunchAtLoginEnabled)
        XCTAssertNil(model.lastLaunchAtLoginError)

        // Enable -> .enabled
        model.setLaunchAtLogin(true)
        XCTAssertEqual(model.launchAtLoginStatus, .enabled)
        XCTAssertTrue(model.isLaunchAtLoginEnabled)
        XCTAssertNil(model.lastLaunchAtLoginError)

        // Disable -> .disabled
        model.setLaunchAtLogin(false)
        XCTAssertEqual(model.launchAtLoginStatus, .disabled)
        XCTAssertFalse(model.isLaunchAtLoginEnabled)

        // Enable requiring user approval -> .requiresApproval
        mockLogin.setNextBehavior(status: .requiresApproval)
        model.setLaunchAtLogin(true)
        XCTAssertEqual(model.launchAtLoginStatus, .requiresApproval)
        XCTAssertFalse(model.isLaunchAtLoginEnabled)
        XCTAssertNil(model.lastLaunchAtLoginError)

        // Opening Login Items Settings forwards the macOS System Settings deep link.
        model.openLoginItemsSettings()
        XCTAssertEqual(
            openedURLs.last?.absoluteString,
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        )

        // Error handling surfaces localized error and syncs status from service.
        mockLogin.setCurrentStatus(.disabled)
        mockLogin.setNextBehavior(error: MockLaunchAtLoginError.permissionDenied)
        model.setLaunchAtLogin(true)
        XCTAssertEqual(model.launchAtLoginStatus, .disabled)
        XCTAssertEqual(model.lastLaunchAtLoginError, MockLaunchAtLoginError.permissionDenied.localizedDescription)

        // External approval followed by refresh clears error and updates status.
        mockLogin.setCurrentStatus(.enabled)
        model.refreshLaunchAtLoginStatus()
        XCTAssertEqual(model.launchAtLoginStatus, .enabled)
        XCTAssertTrue(model.isLaunchAtLoginEnabled)
        XCTAssertNil(model.lastLaunchAtLoginError)

        // Opening Settings refreshes Launch at Login status automatically.
        mockLogin.setCurrentStatus(.unavailable)
        model.isSettingsWindowOpen = true
        XCTAssertEqual(model.launchAtLoginStatus, .unavailable)
        XCTAssertFalse(model.isLaunchAtLoginEnabled)
        model.isSettingsWindowOpen = false

        XCTAssertEqual(mockLogin.recordedCalls, [true, false, true, true])
    }

    func testPlaybackProgressMicroBarTimeFormatting() {
        XCTAssertEqual(PlaybackProgressMicroBar.formatTime(0), "0:00")
        XCTAssertEqual(PlaybackProgressMicroBar.formatTime(-5), "0:00")
        XCTAssertEqual(PlaybackProgressMicroBar.formatTime(.nan), "0:00")
        XCTAssertEqual(PlaybackProgressMicroBar.formatTime(9), "0:09")
        XCTAssertEqual(PlaybackProgressMicroBar.formatTime(65.8), "1:05")
        XCTAssertEqual(PlaybackProgressMicroBar.formatTime(3661), "1:01:01")
    }

    // MARK: - 11. Manual Lyrics Candidate Search & Selection

    func testManualCandidateSearchReturnsMultiProviderResultsAndClearsOnTrackChange() async {
        let bridge = MockSpotifyBridge()
        let track1 = Track(
            id: "spotify:track:picker1",
            name: "Starlight (2024 Remaster)",
            artist: "Primary Artist, Featured Guest",
            duration: 210
        )
        let track2 = Track(
            id: "spotify:track:picker2",
            name: "Another Track",
            artist: "Second Artist",
            duration: 185
        )

        let staleSearchStarted = AsyncGate()
        let releaseStaleSearch = AsyncGate()
        let shouldGateSearch = OSAllocatedUnfairLock(initialState: false)

        let lrclibCandidate = LyricsSearchCandidate(
            id: "lrclib:101",
            provider: .lrclib,
            title: "Starlight",
            artist: "Primary Artist",
            duration: 210,
            hasSyncedLyrics: true,
            score: 0.92,
            payload: .lrclib(
                LRCLIBRecord(
                    id: 101,
                    trackName: "Starlight",
                    artistName: "Primary Artist",
                    albumName: nil,
                    duration: 210,
                    instrumental: false,
                    plainLyrics: "Starlight",
                    syncedLyrics: "[00:05.00]Starlight"
                )
            )
        )
        let neteaseCandidate = LyricsSearchCandidate(
            id: "netease:202",
            provider: .netease,
            title: "Starlight",
            artist: "Primary Artist",
            duration: 211,
            hasSyncedLyrics: nil,
            score: 0.85,
            payload: .netease(songID: 202)
        )
        let kugouCandidate = LyricsSearchCandidate(
            id: "kugou:303:key303",
            provider: .kugou,
            title: "Starlight",
            artist: "Primary Artist",
            duration: 209,
            hasSyncedLyrics: true,
            score: 0.89,
            payload: .kugou(id: "303", accesskey: "key303")
        )

        let lrclibProvider = StubLyricsProvider(
            id: .lrclib,
            handler: { _ in nil },
            searchHandler: { query, _ in
                if shouldGateSearch.withLock({ $0 }) {
                    staleSearchStarted.open()
                    await releaseStaleSearch.wait()
                }
                return query.contains("Starlight") ? [lrclibCandidate] : []
            }
        )
        let neteaseProvider = StubLyricsProvider(
            id: .netease,
            handler: { _ in nil },
            searchHandler: { query, _ in
                query.contains("Starlight") ? [neteaseCandidate] : []
            }
        )
        let kugouProvider = StubLyricsProvider(
            id: .kugou,
            handler: { _ in nil },
            searchHandler: { query, _ in
                query.contains("Starlight") ? [kugouCandidate] : []
            }
        )

        let lyricsService = LyricsService(
            providers: [lrclibProvider, neteaseProvider, kugouProvider],
            cache: makeLyricsCache()
        )
        let monitor = SpotifyPlaybackMonitor(bridge: bridge)
        bridge.setSnapshot(
            PlaybackSnapshot(status: .playing, track: track1, position: 12, isSpotifyRunning: true)
        )

        let model = AppModel(
            monitor: monitor,
            lyricsService: lyricsService,
            networkMonitor: MockNetworkMonitor(),
            userDefaults: makeIsolatedDefaults(),
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )
        model.settings.autoCheckUpdates = false
        model.start()
        defer {
            releaseStaleSearch.open()
            model.stop()
        }

        let gotTrack1 = await waitUntil { model.snapshot.track?.id == track1.id }
        XCTAssertTrue(gotTrack1)

        // Default query trims cleanedName + primaryArtist.
        XCTAssertEqual(model.defaultCandidateSearchQuery(), "Starlight Primary Artist")

        // Search aggregates candidates across LRCLIB, NetEase, and Kugou.
        model.searchLyricsCandidates(query: model.defaultCandidateSearchQuery())
        let gotCandidates = await waitUntil {
            !model.isSearchingCandidates && model.candidateSearchResults.count == 3
        }
        XCTAssertTrue(gotCandidates)
        XCTAssertNil(model.candidateSearchError)
        XCTAssertEqual(
            Set(model.candidateSearchResults.map(\.provider)),
            Set([.lrclib, .netease, .kugou])
        )

        // Start an in-flight search on track1, then switch to track2 before it completes.
        shouldGateSearch.withLock { $0 = true }
        model.searchLyricsCandidates(query: "Starlight")
        await staleSearchStarted.wait()
        XCTAssertTrue(model.isSearchingCandidates)

        bridge.setSnapshot(
            PlaybackSnapshot(status: .playing, track: track2, position: 5, isSpotifyRunning: true)
        )
        monitor.refreshNow()

        let switchedToTrack2 = await waitUntil { model.snapshot.track?.id == track2.id }
        XCTAssertTrue(switchedToTrack2)
        XCTAssertTrue(model.candidateSearchResults.isEmpty, "Track switch must clear candidate search results")
        XCTAssertFalse(model.isSearchingCandidates, "Track switch must cancel in-flight candidate search")
        XCTAssertNil(model.candidateSearchError)

        // Releasing the stale track1 search must NOT repopulate results for track2.
        releaseStaleSearch.open()
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertTrue(model.candidateSearchResults.isEmpty, "Stale candidate response from previous track must be ignored")
        XCTAssertFalse(model.isSearchingCandidates)
    }

    func testApplyLyricsCandidateMarksUserSelectedPersistsAcrossPreferenceChangesAndArmsTimer() async {
        let bridge = MockSpotifyBridge()
        let track1 = Track(id: "spotify:track:apply1", name: "Picked Song", artist: "Artist", duration: 180)
        let track2 = Track(id: "spotify:track:apply2", name: "Other Song", artist: "Other", duration: 180)

        let autoLRCLIBDoc = LyricsDocument(
            trackID: track1.id,
            trackName: track1.name,
            artistName: track1.artist,
            provider: .lrclib,
            kind: .plain,
            lines: [],
            plainText: "Plain auto lyrics"
        )
        let pickedKugouDoc = LyricsDocument(
            trackID: track1.id,
            trackName: track1.name,
            artistName: track1.artist,
            provider: .kugou,
            kind: .synced,
            lines: [
                LyricLine(time: 10.0, text: "Manual line one"),
                LyricLine(time: 10.09, text: "Manual line two"),
                LyricLine(time: 30.0, text: "Manual final line")
            ]
        )

        let failingNetEaseCandidate = LyricsSearchCandidate(
            id: "netease:999",
            provider: .netease,
            title: track1.name,
            artist: track1.artist,
            duration: track1.duration,
            hasSyncedLyrics: nil,
            score: 0.7,
            payload: .netease(songID: 999)
        )
        let kugouCandidate = LyricsSearchCandidate(
            id: "kugou:777:acc777",
            provider: .kugou,
            title: track1.name,
            artist: track1.artist,
            duration: track1.duration,
            hasSyncedLyrics: true,
            score: 0.95,
            payload: .kugou(id: "777", accesskey: "acc777")
        )

        let lrclibProvider = StubLyricsProvider(
            id: .lrclib,
            handler: { track in
                track.id == track1.id ? autoLRCLIBDoc : nil
            }
        )
        let neteaseProvider = StubLyricsProvider(
            id: .netease,
            handler: { _ in nil },
            fetchCandidateHandler: { _, _ in
                throw LyricsProviderError.httpError(provider: .netease, statusCode: 503)
            }
        )
        let kugouProvider = StubLyricsProvider(
            id: .kugou,
            handler: { _ in nil },
            fetchCandidateHandler: { candidate, _ in
                candidate.id == kugouCandidate.id ? pickedKugouDoc : nil
            }
        )

        let lyricsService = LyricsService(
            providers: [lrclibProvider, neteaseProvider, kugouProvider],
            cache: makeLyricsCache()
        )
        let monitor = SpotifyPlaybackMonitor(bridge: bridge)
        bridge.setSnapshot(
            PlaybackSnapshot(status: .playing, track: track1, position: 10.0, capturedAt: Date(), isSpotifyRunning: true)
        )

        let model = AppModel(
            monitor: monitor,
            lyricsService: lyricsService,
            networkMonitor: MockNetworkMonitor(),
            userDefaults: makeIsolatedDefaults(),
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )
        model.settings.autoCheckUpdates = false
        model.start()
        defer { model.stop() }

        let initialLoaded = await waitUntil { model.lyricsState == .loaded(autoLRCLIBDoc, fromCache: false) }
        XCTAssertTrue(initialLoaded)
        XCTAssertFalse(model.isRenderTimerScheduled, "Plain lyrics should not schedule a transition timer")

        // 1. Failing candidate surfaces an error cleanly without corrupting current lyricsState.
        let failedApply = await model.applyLyricsCandidate(failingNetEaseCandidate)
        XCTAssertFalse(failedApply)
        XCTAssertNil(model.applyingCandidateID)
        XCTAssertNotNil(model.candidateSearchError)
        XCTAssertEqual(model.lyricsState, .loaded(autoLRCLIBDoc, fromCache: false))

        // 2. Selecting synced Kugou candidate sets .loaded with isUserSelected == true and arms event-driven timer.
        bridge.setSnapshot(
            PlaybackSnapshot(status: .playing, track: track1, position: 10.0, capturedAt: Date(), isSpotifyRunning: true)
        )
        monitor.refreshNow()
        let syncedSnapshot = await waitUntil { model.snapshot.position >= 10.0 }
        XCTAssertTrue(syncedSnapshot)

        let applied = await model.applyLyricsCandidate(kugouCandidate)
        XCTAssertTrue(applied)
        XCTAssertNil(model.applyingCandidateID)
        XCTAssertNil(model.candidateSearchError)
        guard case let .loaded(appliedDoc, fromCache) = model.lyricsState else {
            return XCTFail("Expected .loaded after applyLyricsCandidate")
        }
        XCTAssertFalse(fromCache)
        XCTAssertEqual(appliedDoc.provider, .kugou)
        XCTAssertTrue(appliedDoc.isUserSelected)
        XCTAssertGreaterThanOrEqual(model.cachedTrackCount, 1)

        // Event-driven timer should fire automatically from line 0 -> line 1 and arm long delay to line 2 (30.0s).
        let reachedLine1 = await waitUntil { model.currentFrame.currentIndex == 1 }
        XCTAssertTrue(reachedLine1, "Event-driven timer must advance lines after applying synced candidate")
        XCTAssertEqual(model.currentFrame.currentLine?.text, "Manual line two")
        XCTAssertTrue(model.isRenderTimerScheduled)
        XCTAssertGreaterThan(model.scheduledRenderTimerInterval ?? 0, 5.0)

        // 3. Changing settings.providerPreference to .lrclibOnly preserves the user-selected Kugou lyrics both now
        //    and when switching away and returning to the track from cache.
        model.settings.providerPreference = .lrclibOnly
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(model.lyricsState.document?.provider, .kugou)
        XCTAssertEqual(model.lyricsState.document?.isUserSelected, true)

        bridge.setSnapshot(
            PlaybackSnapshot(status: .playing, track: track2, position: 5.0, capturedAt: Date(), isSpotifyRunning: true)
        )
        monitor.refreshNow()
        let switchedAway = await waitUntil { model.snapshot.track?.id == track2.id }
        XCTAssertTrue(switchedAway)

        bridge.setSnapshot(
            PlaybackSnapshot(status: .playing, track: track1, position: 12.0, capturedAt: Date(), isSpotifyRunning: true)
        )
        monitor.refreshNow()
        let restoredFromCache = await waitUntil {
            if case let .loaded(doc, cached) = model.lyricsState {
                return cached && doc.provider == .kugou && doc.isUserSelected
            }
            return false
        }
        XCTAssertTrue(
            restoredFromCache,
            "User-selected candidate must persist in cache even after changing settings.providerPreference"
        )
    }

    // MARK: - Manual Selection During Automatic Lookup

    func testClosingPickerOrFailedChoiceDuringAutomaticLookupNeverLeavesLyricsLoading() async {
        let bridge = MockSpotifyBridge()
        let track = Track(id: "spotify:track:race", name: "Race Song", artist: "Artist", duration: 200)
        let autoDoc = LyricsDocument(
            trackID: track.id, trackName: track.name, artistName: track.artist,
            provider: .lrclib, kind: .plain, lines: [], plainText: "Automatic lyrics"
        )
        let pickedDoc = LyricsDocument(
            trackID: track.id, trackName: track.name, artistName: track.artist,
            provider: .kugou, kind: .synced, lines: [LyricLine(time: 1, text: "Picked")]
        )
        let goodCandidate = LyricsSearchCandidate(
            id: "kugou:1:a", provider: .kugou, title: track.name, artist: track.artist,
            duration: 200, hasSyncedLyrics: true, score: 0.9, payload: .kugou(id: "1", accesskey: "a")
        )
        let badCandidate = LyricsSearchCandidate(
            id: "netease:2", provider: .netease, title: track.name, artist: track.artist,
            duration: 200, hasSyncedLyrics: nil, score: 0.5, payload: .netease(songID: 2)
        )

        let releaseAutomatic = AsyncGate()
        let releasePick = AsyncGate()
        let lrclib = StubLyricsProvider(id: .lrclib, handler: { _ in
            await releaseAutomatic.wait()
            return autoDoc
        })
        let netease = StubLyricsProvider(
            id: .netease,
            handler: { _ in nil },
            fetchCandidateHandler: { _, _ in throw LyricsProviderError.httpError(provider: .netease, statusCode: 503) }
        )
        let kugou = StubLyricsProvider(
            id: .kugou,
            handler: { _ in nil },
            fetchCandidateHandler: { _, _ in
                await releasePick.wait()
                return pickedDoc
            }
        )
        bridge.setSnapshot(PlaybackSnapshot(status: .playing, track: track, position: 5, isSpotifyRunning: true))

        let model = AppModel(
            monitor: SpotifyPlaybackMonitor(bridge: bridge),
            lyricsService: LyricsService(providers: [lrclib, netease, kugou], cache: makeLyricsCache()),
            networkMonitor: MockNetworkMonitor(),
            userDefaults: makeIsolatedDefaults(),
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )
        model.settings.autoCheckUpdates = false
        model.start()
        defer {
            releaseAutomatic.open()
            releasePick.open()
            model.stop()
        }

        let isLoading = await waitUntil { model.lyricsState == .loading }
        XCTAssertTrue(isLoading)

        // 1. A failing choice while the automatic lookup is still running keeps that lookup alive.
        let failed = await model.applyLyricsCandidate(badCandidate)
        XCTAssertFalse(failed)
        XCTAssertEqual(model.lyricsState, .loading, "Automatic lookup must still be in flight")

        // 2. Closing the picker while a choice is being applied does not discard the choice.
        let applyTask = Task { await model.applyLyricsCandidate(goodCandidate) }
        let applying = await waitUntil { model.applyingCandidateID == goodCandidate.id }
        XCTAssertTrue(applying)
        model.clearCandidateSearch()
        releasePick.open()
        let applied = await applyTask.value
        XCTAssertTrue(applied)
        XCTAssertEqual(model.lyricsState.document?.provider, .kugou)
        XCTAssertEqual(model.lyricsState.document?.isUserSelected, true)

        // 3. The cancelled automatic lookup finishing later must not overwrite the choice.
        releaseAutomatic.open()
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(model.lyricsState.document?.provider, .kugou)

        // 4. Re-matching a manual choice forgets it and returns to automatic matching.
        model.reloadCurrentLyrics()
        let rematched = await waitUntil {
            model.lyricsState.document?.provider == .lrclib && model.lyricsState.document?.isUserSelected == false
        }
        XCTAssertTrue(rematched, "Re-match must clear the manual choice and load automatic lyrics")
    }

    func testLaterManualChoiceWinsEvenWhenEarlierChoiceFinishesLast() async {
        let bridge = MockSpotifyBridge()
        let track = Track(id: "spotify:track:order", name: "Order Song", artist: "Artist", duration: 200)
        let firstDoc = LyricsDocument(
            trackID: track.id, trackName: track.name, artistName: track.artist,
            provider: .kugou, kind: .synced, lines: [LyricLine(time: 1, text: "First choice")]
        )
        let secondDoc = LyricsDocument(
            trackID: track.id, trackName: track.name, artistName: track.artist,
            provider: .netease, kind: .synced, lines: [LyricLine(time: 1, text: "Second choice")]
        )
        let firstCandidate = LyricsSearchCandidate(
            id: "kugou:1:a", provider: .kugou, title: track.name, artist: track.artist,
            duration: 200, hasSyncedLyrics: true, score: 0.9, payload: .kugou(id: "1", accesskey: "a")
        )
        let secondCandidate = LyricsSearchCandidate(
            id: "netease:2", provider: .netease, title: track.name, artist: track.artist,
            duration: 200, hasSyncedLyrics: true, score: 0.8, payload: .netease(songID: 2)
        )

        let releaseFirst = AsyncGate()
        let lrclib = StubLyricsProvider(id: .lrclib, handler: { _ in nil })
        let netease = StubLyricsProvider(id: .netease, handler: { _ in nil }, fetchCandidateHandler: { _, _ in secondDoc })
        let kugou = StubLyricsProvider(id: .kugou, handler: { _ in nil }, fetchCandidateHandler: { _, _ in
            await releaseFirst.wait()
            return firstDoc
        })
        bridge.setSnapshot(PlaybackSnapshot(status: .playing, track: track, position: 5, isSpotifyRunning: true))

        let service = LyricsService(providers: [lrclib, netease, kugou], cache: makeLyricsCache())
        let model = AppModel(
            monitor: SpotifyPlaybackMonitor(bridge: bridge),
            lyricsService: service,
            networkMonitor: MockNetworkMonitor(),
            userDefaults: makeIsolatedDefaults(),
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )
        model.settings.autoCheckUpdates = false
        model.start()
        defer {
            releaseFirst.open()
            model.stop()
        }
        let settled = await waitUntil { model.lyricsState == .notFound }
        XCTAssertTrue(settled)

        // Pick A (slow), close the picker, reopen it and pick B (fast), then let A finish.
        let firstApply = Task { await model.applyLyricsCandidate(firstCandidate) }
        let applying = await waitUntil { model.applyingCandidateID == firstCandidate.id }
        XCTAssertTrue(applying)
        model.clearCandidateSearch()
        let secondApply = Task { await model.applyLyricsCandidate(secondCandidate) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        releaseFirst.open()
        _ = await firstApply.value
        let secondApplied = await secondApply.value

        XCTAssertTrue(secondApplied)
        XCTAssertEqual(model.lyricsState.document?.provider, .netease, "The last click must be what is shown")
        let stored = await service.fetchLyrics(for: track, preference: model.settings.providerPreference, forceRefresh: true)
        guard case let .found(storedDoc, _) = stored.status else {
            return XCTFail("Expected the manual choice to be stored")
        }
        XCTAssertEqual(storedDoc.provider, .netease, "The last click must be what is saved")
    }

    // MARK: - Overlapping Update Checks

    func testBackgroundUpdateCheckNeverCancelsOrHidesUserCheck() async {
        let requestCount = OSAllocatedUnfairLock(initialState: 0)
        let releaseJSON = """
        {"tag_name": "v0.1.0", "name": "Lyrift 0.1.0", "body": "", "html_url": "https://github.com/JoyceMkm/Lyrift/releases/tag/v0.1.0", "assets": []}
        """
        let session = makeMockURLSession { request in
            requestCount.withLock { $0 += 1 }
            Thread.sleep(forTimeInterval: 0.15)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(releaseJSON.utf8))
        }
        let model = AppModel(
            monitor: SpotifyPlaybackMonitor(bridge: MockSpotifyBridge()),
            lyricsService: LyricsService(providers: [], cache: makeLyricsCache()),
            updateService: UpdateService(session: session),
            networkMonitor: MockNetworkMonitor(),
            userDefaults: makeIsolatedDefaults(),
            currentVersionProvider: { SemanticVersion(major: 0, minor: 2, patch: 0) }
        )

        // User check, then a background check fires while it is still running.
        model.checkForUpdates(silent: false)
        model.checkForUpdates(silent: true)
        XCTAssertEqual(model.updateState, .checking)
        let finished = await waitUntil {
            if case .upToDate = model.updateState { return true }
            return false
        }
        XCTAssertTrue(finished, "User check must complete instead of being cancelled and stuck at .checking")
        XCTAssertEqual(requestCount.withLock { $0 }, 1)

        // Background check running, then the user asks: the running check reports to the user.
        model.dismissUpdateError()
        model.checkForUpdates(silent: true)
        model.checkForUpdates(silent: false)
        XCTAssertEqual(model.updateState, .checking)
        let finishedAgain = await waitUntil {
            if case .upToDate = model.updateState { return true }
            return false
        }
        XCTAssertTrue(finishedAgain)
        XCTAssertEqual(requestCount.withLock { $0 }, 2)
    }

    func testOffsetLabelIsSignedWithOneDecimalAndNeverShowsNegativeZero() {
        XCTAssertEqual(LyricsFormatting.formattedOffset(0), "0.0s")
        XCTAssertEqual(LyricsFormatting.formattedOffset(-0.004), "0.0s")
        XCTAssertEqual(LyricsFormatting.formattedOffset(0.1), "+0.1s")
        XCTAssertEqual(LyricsFormatting.formattedOffset(-1.25), "-1.2s")
        XCTAssertEqual(LyricsFormatting.formattedOffset(2.5), "+2.5s")
    }

    func testOffsetStepperUsesFineStepAndShiftForCoarseStep() {
        XCTAssertEqual(AppModel.offsetStep(for: []), 0.1, accuracy: 0.0001)
        XCTAssertEqual(AppModel.offsetStep(for: [.shift]), 0.5, accuracy: 0.0001)
        XCTAssertEqual(AppModel.offsetStep(for: [.option]), 0.1, accuracy: 0.0001)
    }
}
