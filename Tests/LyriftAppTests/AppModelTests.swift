import AppKit
import Carbon.HIToolbox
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
        var seekError: Error?
        var recordedSeekPositions: [TimeInterval] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var recordedSeekPositions: [TimeInterval] {
        lock.withLock { $0.recordedSeekPositions }
    }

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
        previousTrack: Error? = nil,
        seek: Error? = nil
    ) {
        lock.withLock {
            $0.playPauseError = playPause
            $0.nextTrackError = nextTrack
            $0.previousTrackError = previousTrack
            $0.seekError = seek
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

    func seek(to position: TimeInterval) async throws {
        let err = lock.withLock { state -> Error? in
            state.recordedSeekPositions.append(position)
            return state.seekError
        }
        if let err { throw err }
    }
}

@MainActor
private final class MockGlobalHotkeyService: GlobalHotkeyControlling {
    private(set) var isEnabled: Bool = false
    private(set) var registeredBindings: [GlobalHotkeyAction: HotkeyShortcut] = [:]
    private(set) var setEnabledCallCount: Int = 0
    private(set) var unregisterAllCallCount: Int = 0
    private var handler: (@MainActor (GlobalHotkeyAction) -> Void)?

    func setEnabled(
        _ enabled: Bool,
        bindings: [GlobalHotkeyAction: HotkeyShortcut],
        handler: @escaping @MainActor (GlobalHotkeyAction) -> Void
    ) {
        setEnabledCallCount += 1
        isEnabled = enabled
        registeredBindings = enabled ? bindings : [:]
        self.handler = enabled ? handler : nil
    }

    func unregisterAll() {
        unregisterAllCallCount += 1
        isEnabled = false
        registeredBindings = [:]
        handler = nil
    }

    func trigger(_ action: GlobalHotkeyAction) {
        guard isEnabled else { return }
        handler?(action)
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
            if !data.isEmpty {
                let chunkSize = max(1, min(1024, data.count))
                var offset = data.startIndex
                while offset < data.endIndex {
                    let next = data.index(offset, offsetBy: chunkSize, limitedBy: data.endIndex) ?? data.endIndex
                    client?.urlProtocol(self, didLoad: data[offset..<next])
                    offset = next
                }
            }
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

    private func waitUntilAsync(
        timeoutSeconds: Double = 3.0,
        _ condition: () async -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        return await condition()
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

        // 8. Tightened panelSize (aligned 1:1 with shadowClearance padding + Romaji allowance)
        //    & clampedAnchor prevents clipping behind macOS menu bar / notch.
        let defaultSettings = AppSettings()
        let lockedSize = FloatingLyricsPanelController.panelSize(for: defaultSettings, isInteractive: false)
        let interactiveSize = FloatingLyricsPanelController.panelSize(for: defaultSettings, isInteractive: true)
        XCTAssertLessThan(lockedSize.height, 170)
        XCTAssertLessThan(interactiveSize.height, 210)
        XCTAssertGreaterThan(interactiveSize.height, lockedSize.height)
        XCTAssertEqual(
            FloatingLyricsPanelController.constantPanelSize(for: defaultSettings),
            interactiveSize,
            "FloatingLyricsView outer padding must match shadowClearance 1:1 with zero extra delta"
        )

        var romajiSettings = defaultSettings
        romajiSettings.showRomanization = true
        let romajiLockedSize = FloatingLyricsPanelController.panelSize(for: romajiSettings, isInteractive: false)
        let romajiInteractiveSize = FloatingLyricsPanelController.panelSize(for: romajiSettings, isInteractive: true)
        XCTAssertGreaterThan(romajiLockedSize.height, lockedSize.height)
        XCTAssertGreaterThan(romajiInteractiveSize.height, interactiveSize.height)

        var maxFontRomaji = romajiSettings
        maxFontRomaji.fontSize = AppSettings.maxFontSize
        let maxFontBase = AppSettings(fontSize: AppSettings.maxFontSize, showRomanization: false)
        XCTAssertGreaterThanOrEqual(
            FloatingLyricsPanelController.panelSize(for: maxFontRomaji, isInteractive: true).height
                - FloatingLyricsPanelController.panelSize(for: maxFontBase, isInteractive: true).height,
            40,
            "60pt font with Romaji enabled must reserve sufficient 3-tier vertical clearance"
        )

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

    // MARK: - 12. Wave 1/2 Panel & Interaction Gate Foundations

    func testOptionInteractionGateMaintainsOptionShiftWhileActiveAndRejectsForbiddenChords() {
        var gate = OptionInteractionGate(holdThreshold: 0.30, proximityPadding: 24)
        let panelFrame = NSRect(x: 400, y: 100, width: 600, height: 150)
        let pillFrame = NSRect(x: 500, y: 108, width: 400, height: 80)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Pure modifier helper assertions.
        XCTAssertTrue(OptionInteractionGate.allowsModifiers(.option, whileActive: false))
        XCTAssertFalse(OptionInteractionGate.allowsModifiers([.option, .shift], whileActive: false))
        XCTAssertTrue(OptionInteractionGate.allowsModifiers([.option, .shift], whileActive: true))
        XCTAssertFalse(OptionInteractionGate.allowsModifiers([.option, .command], whileActive: true))
        XCTAssertFalse(OptionInteractionGate.allowsModifiers([.option, .control], whileActive: true))
        XCTAssertFalse(OptionInteractionGate.allowsModifiers([.option, .shift, .command], whileActive: true))
        XCTAssertFalse(OptionInteractionGate.allowsModifiers([.option, .shift, .control], whileActive: true))

        // 1. Initial activation with ⌥+⇧ MUST be rejected even when hovering directly over the pill.
        XCTAssertFalse(gate.evaluate(
            flags: [.option, .shift],
            mouseLocation: NSPoint(x: 600, y: 140),
            pillScreenFrame: pillFrame,
            panelScreenFrame: panelFrame,
            baseOverlayVisible: true,
            isClickThroughLocked: true,
            now: t0
        ))
        XCTAssertFalse(gate.isActive)

        // 2. Pure ⌥ over pill activates immediately.
        XCTAssertTrue(gate.evaluate(
            flags: .option,
            mouseLocation: NSPoint(x: 600, y: 140),
            pillScreenFrame: pillFrame,
            panelScreenFrame: panelFrame,
            baseOverlayVisible: true,
            isClickThroughLocked: true,
            now: t0.addingTimeInterval(0.05)
        ))
        XCTAssertTrue(gate.isActive)

        // 3. Pressing ⇧ while already active (⌥+⇧ for coarse ±0.5s steps) MUST maintain active state.
        XCTAssertTrue(gate.evaluate(
            flags: [.option, .shift],
            mouseLocation: NSPoint(x: 600, y: 210), // inside control bar area of panel
            pillScreenFrame: pillFrame,
            panelScreenFrame: panelFrame,
            baseOverlayVisible: true,
            isClickThroughLocked: true,
            now: t0.addingTimeInterval(0.10)
        ))
        XCTAssertTrue(gate.isActive)

        // 4. Adding ⌘ while active immediately deactivates and resets.
        XCTAssertFalse(gate.evaluate(
            flags: [.option, .shift, .command],
            mouseLocation: NSPoint(x: 600, y: 210),
            pillScreenFrame: pillFrame,
            panelScreenFrame: panelFrame,
            baseOverlayVisible: true,
            isClickThroughLocked: true,
            now: t0.addingTimeInterval(0.15)
        ))
        XCTAssertFalse(gate.isActive)
        XCTAssertNil(gate.optionHeldSince)

        // 5. Re-activate with pure ⌥, then verify .control also resets immediately.
        XCTAssertTrue(gate.evaluate(
            flags: .option,
            mouseLocation: NSPoint(x: 600, y: 140),
            pillScreenFrame: pillFrame,
            panelScreenFrame: panelFrame,
            baseOverlayVisible: true,
            isClickThroughLocked: true,
            now: t0.addingTimeInterval(0.20)
        ))
        XCTAssertFalse(gate.evaluate(
            flags: [.option, .control],
            mouseLocation: NSPoint(x: 600, y: 140),
            pillScreenFrame: pillFrame,
            panelScreenFrame: panelFrame,
            baseOverlayVisible: true,
            isClickThroughLocked: true,
            now: t0.addingTimeInterval(0.25)
        ))
        XCTAssertFalse(gate.isActive)
        XCTAssertNil(gate.optionHeldSince)
    }

    func testDisplayAnchorStorePersistenceLegacyV2MigrationAndExternalDisplayUnplugReplug() {
        let defaults = makeIsolatedDefaults()
        let builtIn = DisplayDescriptor(
            id: "1552-41000-0-1",
            frame: NSRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: NSRect(x: 0, y: 40, width: 1512, height: 904)
        )
        let external = DisplayDescriptor(
            id: "4268-50123-98765-0",
            frame: NSRect(x: 1512, y: 0, width: 2560, height: 1440),
            visibleFrame: NSRect(x: 1512, y: 50, width: 2560, height: 1365)
        )

        // 1. ScreenRelativeAnchor clamping & round-trip.
        let clampedInvalid = ScreenRelativeAnchor(relativeCenterX: .nan, relativeBottomY: 5.0)
        XCTAssertEqual(clampedInvalid.relativeCenterX, 0.5, accuracy: 0.0001)
        XCTAssertEqual(clampedInvalid.relativeBottomY, 1.0, accuracy: 0.0001)

        let derived = ScreenRelativeAnchor.fromAbsolute(
            centerX: external.visibleFrame.minX + external.visibleFrame.width * 0.72,
            bottomY: external.visibleFrame.minY + external.visibleFrame.height * 0.20,
            in: external.visibleFrame
        )
        let absolute = derived.absoluteAnchor(in: external.visibleFrame)
        XCTAssertEqual(absolute.centerX, external.visibleFrame.minX + external.visibleFrame.width * 0.72, accuracy: 0.01)
        XCTAssertEqual(absolute.bottomY, external.visibleFrame.minY + external.visibleFrame.height * 0.20, accuracy: 0.01)

        // 2. Legacy v2 (centerX.v2 / bottomY.v2) migration picks the matching display and stores normalized anchor.
        var migratedStore = DisplayAnchorStore()
        let legacyCenterX = external.visibleFrame.minX + 1280
        let legacyBottomY = external.visibleFrame.minY + 180
        let migrated = migratedStore.migrateLegacyV2(
            centerX: legacyCenterX,
            bottomY: legacyBottomY,
            displays: [builtIn, external],
            mainDisplayID: builtIn.id,
            panelWidth: 780,
            panelHeight: 160
        )
        XCTAssertEqual(migrated?.display.id, external.id)
        XCTAssertEqual(migrated?.anchor.relativeCenterX ?? 0, 0.5, accuracy: 0.01)
        migratedStore.save(to: defaults)

        let reloaded = DisplayAnchorStore.load(from: defaults)
        XCTAssertEqual(reloaded, migratedStore)

        // 3. External display unplug -> falls back cleanly to builtIn without wiping external's saved anchor.
        var store = reloaded
        let builtInAnchor = ScreenRelativeAnchor(relativeCenterX: 0.48, relativeBottomY: 0.05)
        let externalAnchor = ScreenRelativeAnchor(relativeCenterX: 0.75, relativeBottomY: 0.22)
        let singleTopology = DisplayAnchorStore.topologyKey(for: [builtIn])
        let dualTopology = DisplayAnchorStore.topologyKey(for: [builtIn, external])

        store.recordPlacement(displayID: builtIn.id, anchor: builtInAnchor, topology: singleTopology)
        store.recordPlacement(displayID: external.id, anchor: externalAnchor, topology: dualTopology)
        store.save(to: defaults)

        let persisted = DisplayAnchorStore.load(from: defaults)
        // Unplugged (only builtIn present):
        let unpluggedTarget = persisted.resolveTarget(
            for: [builtIn],
            mainDisplayID: builtIn.id,
            currentDisplayID: external.id
        )
        XCTAssertEqual(unpluggedTarget?.display.id, builtIn.id)
        XCTAssertEqual(unpluggedTarget?.anchor, builtInAnchor)
        XCTAssertEqual(persisted.anchorsByDisplay[external.id], externalAnchor)

        // Replugged ([builtIn, external] present again):
        let repluggedTarget = persisted.resolveTarget(
            for: [builtIn, external],
            mainDisplayID: builtIn.id,
            currentDisplayID: builtIn.id
        )
        XCTAssertEqual(repluggedTarget?.display.id, external.id)
        XCTAssertEqual(repluggedTarget?.anchor, externalAnchor)

        // Clear removes persisted keys cleanly.
        DisplayAnchorStore.clear(from: defaults)
        XCTAssertTrue(DisplayAnchorStore.load(from: defaults).isEmpty)
    }

    // MARK: - 13. Global Hotkeys & Transient HUD Toast

    func testGlobalHotkeyShortcutsDisplaySymbolsCodableAndAppModelExecutionWithHUDToast() async throws {
        // 1. HotkeyShortcut display symbols & Codable round-trip.
        XCTAssertEqual(GlobalHotkeyAction.allCases.count, 6)
        XCTAssertEqual(Set(GlobalHotkeyAction.allCases.map(\.hotKeyIdentifier)).count, 6)
        for action in GlobalHotkeyAction.allCases {
            XCTAssertEqual(GlobalHotkeyAction.from(hotKeyIdentifier: action.hotKeyIdentifier), action)
            XCTAssertTrue(action.defaultShortcut.hasModifier)
        }

        XCTAssertEqual(GlobalHotkeyAction.toggleOverlay.defaultShortcut.displaySymbols, ["⌃", "⌥", "L"])
        XCTAssertEqual(GlobalHotkeyAction.toggleOverlay.defaultShortcut.displayString, "⌃⌥L")
        XCTAssertEqual(GlobalHotkeyAction.toggleClickThrough.defaultShortcut.displayString, "⌃⌥K")
        XCTAssertEqual(GlobalHotkeyAction.decreaseOffset.defaultShortcut.displayString, "⌃⌥[")
        XCTAssertEqual(GlobalHotkeyAction.increaseOffset.defaultShortcut.displayString, "⌃⌥]")
        XCTAssertEqual(GlobalHotkeyAction.resetOffset.defaultShortcut.displayString, "⌃⌥0")
        XCTAssertEqual(GlobalHotkeyAction.openFullLyrics.defaultShortcut.displaySymbols, ["⌃", "⌥", "⇧", "L"])
        XCTAssertEqual(GlobalHotkeyAction.openFullLyrics.defaultShortcut.displayString, "⌃⌥⇧L")

        let customShortcut = HotkeyShortcut(keyCode: UInt16(kVK_ANSI_G), modifierFlags: [.command, .shift, .option, .control])
        XCTAssertEqual(customShortcut.displaySymbols, ["⌃", "⌥", "⇧", "⌘", "G"])
        XCTAssertEqual(customShortcut.modifierFlags, [.control, .option, .shift, .command])
        let encoded = try JSONEncoder().encode(customShortcut)
        let decoded = try JSONDecoder().decode(HotkeyShortcut.self, from: encoded)
        XCTAssertEqual(decoded, customShortcut)

        // Invalid modifier bits are masked out on init & decode.
        let maskedJSON = #"{"keyCode": 37, "carbonModifiers": 4294967295}"#.data(using: .utf8)!
        let decodedMasked = try JSONDecoder().decode(HotkeyShortcut.self, from: maskedJSON)
        XCTAssertEqual(decodedMasked.carbonModifiers, HotkeyShortcut.validCarbonModifierMask)

        // 2. AppModel + MockGlobalHotkeyService lifecycle & all 6 actions with HUD toast.
        let bridge = MockSpotifyBridge()
        let track = Track(id: "spotify:track:hk1", name: "Hotkey Song", artist: "Artist", duration: 200)
        let doc = LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .lrclib,
            kind: .synced,
            lines: [LyricLine(time: 5.0, text: "Synced line")]
        )
        bridge.setSnapshot(PlaybackSnapshot(status: .playing, track: track, position: 6.0, isSpotifyRunning: true))

        let mockHotkeys = MockGlobalHotkeyService()
        let model = AppModel(
            monitor: SpotifyPlaybackMonitor(bridge: bridge),
            lyricsService: LyricsService(providers: [StubLyricsProvider(id: .lrclib) { _ in doc }], cache: makeLyricsCache()),
            networkMonitor: MockNetworkMonitor(),
            hotkeyService: mockHotkeys,
            userDefaults: makeIsolatedDefaults(),
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )
        model.settings.autoCheckUpdates = false

        var fullLyricsOpenedCount = 0
        model.onOpenFullLyrics = { fullLyricsOpenedCount += 1 }

        XCTAssertFalse(mockHotkeys.isEnabled)
        model.start()
        defer { model.stop() }

        XCTAssertTrue(mockHotkeys.isEnabled)
        XCTAssertEqual(mockHotkeys.registeredBindings, GlobalHotkeyAction.defaultBindings)

        let loaded = await waitUntil { model.lyricsState.document?.trackID == track.id }
        XCTAssertTrue(loaded)

        // Action 1: toggleOverlay
        XCTAssertTrue(model.settings.isOverlayVisible)
        mockHotkeys.trigger(.toggleOverlay)
        XCTAssertFalse(model.settings.isOverlayVisible)
        XCTAssertEqual(model.hudToast?.symbolName, "eye.slash.fill")
        XCTAssertFalse(model.hudToast?.text.isEmpty ?? true)

        mockHotkeys.trigger(.toggleOverlay)
        XCTAssertTrue(model.settings.isOverlayVisible)
        XCTAssertEqual(model.hudToast?.symbolName, "eye.fill")

        // Action 2: toggleClickThrough
        XCTAssertTrue(model.settings.isClickThroughLocked)
        mockHotkeys.trigger(.toggleClickThrough)
        XCTAssertFalse(model.settings.isClickThroughLocked)
        XCTAssertEqual(model.hudToast?.symbolName, "lock.open.fill")
        XCTAssertEqual(model.hudToast?.text, L10n.MenuBar.tileUnlocked)

        mockHotkeys.trigger(.toggleClickThrough)
        XCTAssertTrue(model.settings.isClickThroughLocked)
        XCTAssertEqual(model.hudToast?.symbolName, "lock.fill")
        XCTAssertEqual(model.hudToast?.text, L10n.MenuBar.tileLocked)

        // Action 3: increaseOffset
        mockHotkeys.trigger(.increaseOffset)
        XCTAssertEqual(model.userOffset, 0.1, accuracy: 0.001)
        XCTAssertTrue(model.hudToast?.text.contains("+0.1s") == true)

        // Action 4: decreaseOffset
        mockHotkeys.trigger(.decreaseOffset)
        mockHotkeys.trigger(.decreaseOffset)
        XCTAssertEqual(model.userOffset, -0.1, accuracy: 0.001)
        XCTAssertTrue(model.hudToast?.text.contains("-0.1s") == true)

        // Action 5: resetOffset
        mockHotkeys.trigger(.resetOffset)
        XCTAssertEqual(model.userOffset, 0.0, accuracy: 0.001)
        XCTAssertTrue(model.hudToast?.text.contains("0.0s") == true)

        // Action 6: openFullLyrics
        mockHotkeys.trigger(.openFullLyrics)
        XCTAssertEqual(fullLyricsOpenedCount, 1)
        XCTAssertEqual(model.hudToast?.text, L10n.MenuBar.fullLyricsButton)

        // Toggling settings.globalHotkeysEnabled unregisters and re-registers cleanly.
        model.settings.globalHotkeysEnabled = false
        XCTAssertFalse(mockHotkeys.isEnabled)
        XCTAssertTrue(mockHotkeys.registeredBindings.isEmpty)

        model.settings.globalHotkeysEnabled = true
        XCTAssertTrue(mockHotkeys.isEnabled)
        XCTAssertEqual(mockHotkeys.registeredBindings, GlobalHotkeyAction.defaultBindings)

        // HUD toast replacement cancels prior timer and auto-dismisses cleanly.
        model.showHUDToast(symbolName: "sparkles", text: "First", durationNanoseconds: 30_000_000)
        model.showHUDToast(symbolName: "checkmark", text: "Second", durationNanoseconds: 60_000_000)
        XCTAssertEqual(model.hudToast?.text, "Second")
        let autoDismissed = await waitUntil { model.hudToast == nil }
        XCTAssertTrue(autoDismissed)

        model.showHUDToast(symbolName: "bell", text: "Manual", durationNanoseconds: 5_000_000_000)
        XCTAssertNotNil(model.hudToast)
        model.dismissHUDToast()
        XCTAssertNil(model.hudToast)

        // stop() unregisters hotkeys and dismisses active toast.
        model.showHUDToast(text: "Before Stop", durationNanoseconds: 5_000_000_000)
        model.stop()
        XCTAssertFalse(mockHotkeys.isEnabled)
        XCTAssertNil(model.hudToast)
    }

    // MARK: - 14. Menu Bar Inline Lyrics Controller & Menu Bar Only Timer Tracking

    func testMenuBarLyricsControllerClampingNotchCapSanitizationContextMenuAndMenuBarOnlyMode() async {
        // 1. Clamping & MacBook notch auxiliaryTopRightWidth cap.
        XCTAssertEqual(MenuBarLyricsController.clampedMaxWidth(40), MenuBarLyricsController.minAllowedWidth)
        XCTAssertEqual(MenuBarLyricsController.clampedMaxWidth(600), MenuBarLyricsController.maxAllowedWidth)
        XCTAssertEqual(MenuBarLyricsController.clampedMaxWidth(.nan), MenuBarLyricsController.defaultMaxWidth)
        XCTAssertEqual(MenuBarLyricsController.clampedMaxWidth(240), 240)

        XCTAssertEqual(
            MenuBarLyricsController.effectiveMaxWidth(configuredMaxWidth: 320, auxiliaryTopRightWidth: nil),
            320
        )
        XCTAssertEqual(
            MenuBarLyricsController.effectiveMaxWidth(configuredMaxWidth: 320, auxiliaryTopRightWidth: 400),
            180 // floor(400 * 0.45)
        )
        XCTAssertEqual(
            MenuBarLyricsController.effectiveMaxWidth(configuredMaxWidth: 320, auxiliaryTopRightWidth: 160),
            MenuBarLyricsController.minAllowedWidth
        )

        // 2. Sanitization & attributed string formatting.
        XCTAssertEqual(MenuBarLyricsController.sanitizeDisplayText("  Hello\n\t  world   "), "Hello world")
        XCTAssertEqual(MenuBarLyricsController.sanitizeDisplayText(" \n\t "), "")

        let attributed = MenuBarLyricsController.attributedLyricString(for: "Sample lyric")
        XCTAssertEqual(attributed.string, "Sample lyric")
        XCTAssertNil(attributed.attribute(.foregroundColor, at: 0, effectiveRange: nil))
        let paragraph = attributed.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(paragraph?.lineBreakMode, .byTruncatingTail)

        XCTAssertEqual(
            MenuBarLyricsController.resolvedStatusItemLength(for: "   ", maxWidth: 220),
            NSStatusItem.variableLength
        )
        XCTAssertEqual(
            MenuBarLyricsController.resolvedStatusItemLength(for: "Hi", maxWidth: 220),
            NSStatusItem.variableLength
        )
        let longLyric = String(repeating: "Long lyric segment ", count: 12)
        XCTAssertEqual(
            MenuBarLyricsController.resolvedStatusItemLength(
                for: longLyric,
                maxWidth: 300,
                auxiliaryTopRightWidth: 400
            ),
            180
        )

        // 3. Context menu construction & action invocation (no live NSStatusItem created).
        var toggleOverlayCount = 0
        var toggleLockCount = 0
        var openFullCount = 0
        var openPrefsCount = 0
        var quitCount = 0

        let labels = MenuBarLyricsLabels(
            showFloatingLyrics: "Show Overlay",
            hideFloatingLyrics: "Hide Overlay",
            lockClickThrough: "Lock Click-Through",
            unlockClickThrough: "Unlock Click-Through",
            openFullLyrics: "Full Lyrics",
            preferences: "Preferences…",
            quit: "Quit Lyrift"
        )
        let controller = MenuBarLyricsController(
            maxWidth: 240,
            state: MenuBarLyricsState(isOverlayVisible: true, isClickThroughLocked: true),
            labels: labels,
            actions: MenuBarLyricsActions(
                onToggleFloatingLyrics: { toggleOverlayCount += 1 },
                onToggleClickThrough: { toggleLockCount += 1 },
                onOpenFullLyrics: { openFullCount += 1 },
                onOpenPreferences: { openPrefsCount += 1 },
                onQuit: { quitCount += 1 }
            )
        )
        XCTAssertFalse(controller.isStatusItemInstalled)

        let menu1 = controller.makeContextMenu()
        let actionItems1 = menu1.items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(actionItems1.map(\.title), [
            "Hide Overlay",
            "Unlock Click-Through",
            "Full Lyrics",
            "Preferences…",
            "Quit Lyrift"
        ])
        for item in actionItems1 {
            XCTAssertTrue(item.isEnabled)
            if let action = item.action {
                _ = controller.perform(action, with: item)
            }
        }
        XCTAssertEqual(toggleOverlayCount, 1)
        XCTAssertEqual(toggleLockCount, 1)
        XCTAssertEqual(openFullCount, 1)
        XCTAssertEqual(openPrefsCount, 1)
        XCTAssertEqual(quitCount, 1)

        controller.updateState(MenuBarLyricsState(isOverlayVisible: false, isClickThroughLocked: false))
        let menu2 = controller.makeContextMenu()
        let actionItems2 = menu2.items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(actionItems2[0].title, "Show Overlay")
        XCTAssertEqual(actionItems2[1].title, "Lock Click-Through")
        controller.tearDown()

        // 4. AppModel Menu Bar Only mode (isOverlayVisible == false && showInMenuBar == true) & Full Lyrics window.
        let bridge = MockSpotifyBridge()
        let track = Track(id: "spotify:track:mb1", name: "Menu Bar Song", artist: "Artist", duration: 120)
        let doc = LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .lrclib,
            kind: .synced,
            lines: [
                LyricLine(time: 10.0, text: "Menu bar line 1"),
                LyricLine(time: 10.09, text: "Menu bar line 2"),
                LyricLine(time: 30.0, text: "Menu bar line 3")
            ]
        )
        bridge.setSnapshot(PlaybackSnapshot(status: .playing, track: track, position: 10.0, capturedAt: PlaybackClock.now(), isSpotifyRunning: true))

        let model = AppModel(
            monitor: SpotifyPlaybackMonitor(bridge: bridge),
            lyricsService: LyricsService(providers: [StubLyricsProvider(id: .lrclib) { _ in doc }], cache: makeLyricsCache()),
            networkMonitor: MockNetworkMonitor(),
            userDefaults: makeIsolatedDefaults(),
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )
        model.settings.autoCheckUpdates = false
        model.settings.isOverlayVisible = false
        model.settings.showInMenuBar = true

        var menuBarChangeCallbacks = 0
        model.onMenuBarLyricsChanged = { menuBarChangeCallbacks += 1 }

        XCTAssertFalse(model.shouldDisplayOverlay)
        XCTAssertTrue(model.shouldTrackLiveLyrics)

        model.start()
        defer { model.stop() }

        let advancedInMenuBarOnly = await waitUntil {
            model.currentFrame.currentIndex == 1 && model.currentMenuBarLyricText == "Menu bar line 2"
        }
        XCTAssertTrue(advancedInMenuBarOnly, "Event-driven timer must advance lines in Menu Bar Only mode")
        XCTAssertFalse(model.shouldDisplayOverlay)
        XCTAssertTrue(model.isRenderTimerScheduled, "Render timer must stay active in Menu Bar Only mode")
        XCTAssertGreaterThan(menuBarChangeCallbacks, 0)

        let callbacksBeforeWidthChange = menuBarChangeCallbacks
        model.settings.menuBarLyricsMaxWidth = 280
        XCTAssertGreaterThan(menuBarChangeCallbacks, callbacksBeforeWidthChange)

        // Disabling Menu Bar lyrics while overlay & Full Lyrics are off stops timer completely.
        model.settings.showInMenuBar = false
        XCTAssertFalse(model.shouldTrackLiveLyrics)
        XCTAssertFalse(model.isRenderTimerScheduled)

        // Opening Full Lyrics reader re-arms the event-driven timer, and closing stops it again.
        model.isFullLyricsWindowOpen = true
        XCTAssertTrue(model.shouldTrackLiveLyrics)
        XCTAssertTrue(model.isRenderTimerScheduled)

        model.isFullLyricsWindowOpen = false
        XCTAssertFalse(model.shouldTrackLiveLyrics)
        XCTAssertFalse(model.isRenderTimerScheduled)
    }

    // MARK: - 15. Global Offset, Interpolated Time Accessors & Debounced Offset Save

    func testGlobalLyricsOffsetInterpolatedAccessorsAndDebouncedOffsetPersistence() async {
        let fixedNow = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_700_001_000))
        let bridge = MockSpotifyBridge()
        let cache = makeLyricsCache()
        let track1 = Track(id: "spotify:track:goff1", name: "Offset Track 1", artist: "Artist", duration: 180)
        let track2 = Track(id: "spotify:track:goff2", name: "Offset Track 2", artist: "Artist", duration: 180)

        let syncedDoc = LyricsDocument(
            trackID: track1.id,
            trackName: track1.name,
            artistName: track1.artist,
            provider: .lrclib,
            kind: .synced,
            lines: [
                LyricLine(time: 10.0, text: "Line A"),
                LyricLine(time: 11.0, text: "Line B"),
                LyricLine(time: 20.0, text: "Line C")
            ]
        )
        let plainDoc = LyricsDocument(
            trackID: track2.id,
            trackName: track2.name,
            artistName: track2.artist,
            provider: .lrclib,
            kind: .plain,
            lines: [],
            plainText: "Plain only"
        )
        let provider = StubLyricsProvider(id: .lrclib) { track in
            track.id == track1.id ? syncedDoc : plainDoc
        }
        let lyricsService = LyricsService(providers: [provider], cache: cache)
        let monitor = SpotifyPlaybackMonitor(bridge: bridge)

        let t0 = fixedNow.withLock { $0 }
        bridge.setSnapshot(PlaybackSnapshot(status: .paused, track: track1, position: 10.2, capturedAt: t0, isSpotifyRunning: true))

        let model = AppModel(
            monitor: monitor,
            lyricsService: lyricsService,
            networkMonitor: MockNetworkMonitor(),
            userDefaults: makeIsolatedDefaults(),
            offsetSaveDebounceNanoseconds: 300_000_000,
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000,
            now: { fixedNow.withLock { $0 } }
        )
        model.settings.autoCheckUpdates = false
        model.start()
        defer { model.stop() }

        let loaded1 = await waitUntil { model.lyricsState.document?.trackID == track1.id }
        XCTAssertTrue(loaded1)
        XCTAssertTrue(model.canAdjustTimingOffsetInUI)
        XCTAssertEqual(model.currentFrame.currentLine?.text, "Line A")

        // Global audio offset shifts frame immediately and flows through effectiveLyricsOffset & estimatedEffectiveLyricsTime.
        model.settings.globalLyricsOffset = 1.0
        XCTAssertEqual(
            model.effectiveLyricsOffset,
            model.userOffset + 1.0 + LyricsSyncEngine.defaultDisplayLeadTime,
            accuracy: 0.0001
        )
        XCTAssertEqual(model.currentFrame.currentLine?.text, "Line B")
        XCTAssertEqual(model.estimatedPlaybackPosition(at: t0), 10.2, accuracy: 0.001)
        XCTAssertEqual(
            model.estimatedEffectiveLyricsTime(at: t0),
            10.2 + model.effectiveLyricsOffset,
            accuracy: 0.001
        )

        model.settings.globalLyricsOffset = -1.0
        XCTAssertNil(model.currentFrame.currentLine, "Negative global offset shifts back before line 0")

        // Rapid offset steps are debounced (not written immediately to cache).
        model.adjustOffset(by: 0.1)
        model.adjustOffset(by: 0.1)
        model.adjustOffset(by: 0.2)
        XCTAssertEqual(model.userOffset, 0.4, accuracy: 0.001)
        let immediateCached = await cache.loadOffset(for: track1)
        XCTAssertEqual(immediateCached, 0.0, accuracy: 0.001, "Debounced offset must not flush to disk immediately")

        // Track switch BEFORE the 300ms debounce expires MUST flush track1's pending offset!
        bridge.setSnapshot(PlaybackSnapshot(status: .paused, track: track2, position: 5.0, capturedAt: t0, isSpotifyRunning: true))
        monitor.refreshNow()
        let loaded2 = await waitUntil { model.lyricsState.document?.trackID == track2.id }
        XCTAssertTrue(loaded2)
        XCTAssertFalse(model.canAdjustTimingOffsetInUI, "Plain lyrics must disable timing offset controls in UI")

        let persistedTrack1 = await waitUntilAsync {
            abs(await cache.loadOffset(for: track1) - 0.4) < 0.001
        }
        XCTAssertTrue(persistedTrack1, "Track switch must flush pending debounced offset save before changing activeTrackKey")

        // stop() BEFORE 300ms debounce expires MUST flush track2's pending offset save too!
        model.adjustOffset(by: -0.5)
        XCTAssertEqual(model.userOffset, -0.5, accuracy: 0.001)
        model.stop()

        let persistedTrack2 = await waitUntilAsync {
            abs(await cache.loadOffset(for: track2) - (-0.5)) < 0.001
        }
        XCTAssertTrue(persistedTrack2, "stop() must flush pending debounced offset save")

        // Also verify natural debounce flush (short 40ms window without manual stop/switch).
        let bridge2 = MockSpotifyBridge()
        let cache2 = makeLyricsCache()
        let track3 = Track(id: "spotify:track:goff3", name: "Natural Debounce Song", artist: "Artist", duration: 180)
        bridge2.setSnapshot(PlaybackSnapshot(status: .paused, track: track3, position: 5.0, capturedAt: t0, isSpotifyRunning: true))
        let model2 = AppModel(
            monitor: SpotifyPlaybackMonitor(bridge: bridge2),
            lyricsService: LyricsService(providers: [StubLyricsProvider(id: .lrclib) { _ in nil }], cache: cache2),
            networkMonitor: MockNetworkMonitor(),
            userDefaults: makeIsolatedDefaults(),
            offsetSaveDebounceNanoseconds: 40_000_000,
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000,
            now: { fixedNow.withLock { $0 } }
        )
        model2.settings.autoCheckUpdates = false
        model2.start()
        defer { model2.stop() }

        let gotTrack3 = await waitUntil { model2.snapshot.track?.id == track3.id }
        XCTAssertTrue(gotTrack3)
        model2.adjustOffset(by: 0.3)
        let savedNaturally = await waitUntilAsync {
            abs(await cache2.loadOffset(for: track3) - 0.3) < 0.001
        }
        XCTAssertTrue(savedNaturally, "Debounced offset save must persist automatically after debounce interval")
    }

    // MARK: - 16. Preference-Aware Cache Reuse

    func testProviderPreferenceChangeReusesCachedResultWithoutForcedNetworkWipe() async {
        let bridge = MockSpotifyBridge()
        let cache = makeLyricsCache()
        let track = Track(id: "spotify:track:pref1", name: "Pref Song", artist: "Artist", duration: 200)

        let lrclibDoc = LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .lrclib,
            kind: .synced,
            lines: [LyricLine(time: 1.0, text: "LRCLIB line")],
            sourceDuration: 200
        )
        let neteaseDoc = LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .netease,
            kind: .synced,
            lines: [LyricLine(time: 1.0, text: "NetEase cached line")],
            sourceDuration: 200
        )
        let kugouDoc = LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .kugou,
            kind: .synced,
            lines: [LyricLine(time: 1.0, text: "Kugou fresh line")],
            sourceDuration: 200
        )

        let shouldGateKugou = OSAllocatedUnfairLock(initialState: false)
        let kugouStarted = AsyncGate()
        let releaseKugou = AsyncGate()

        let lrclibProvider = StubLyricsProvider(id: .lrclib) { _ in lrclibDoc }
        let neteaseProvider = StubLyricsProvider(id: .netease) { _ in neteaseDoc }
        let kugouProvider = StubLyricsProvider(id: .kugou) { _ in
            if shouldGateKugou.withLock({ $0 }) {
                kugouStarted.open()
                await releaseKugou.wait()
            }
            return kugouDoc
        }

        bridge.setSnapshot(PlaybackSnapshot(status: .playing, track: track, position: 2.0, isSpotifyRunning: true))

        let model = AppModel(
            monitor: SpotifyPlaybackMonitor(bridge: bridge),
            lyricsService: LyricsService(providers: [lrclibProvider, neteaseProvider, kugouProvider], cache: cache),
            networkMonitor: MockNetworkMonitor(),
            userDefaults: makeIsolatedDefaults(),
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000
        )
        model.settings.autoCheckUpdates = false
        model.settings.providerPreference = .neteaseFirst
        model.start()
        defer {
            releaseKugou.open()
            model.stop()
        }

        // Initial load under `.neteaseFirst` populates the cache with NetEase's synced lyrics.
        let loadedNetEase = await waitUntil { model.lyricsState == .loaded(neteaseDoc, fromCache: false) }
        XCTAssertTrue(loadedNetEase)
        let lrclibCallsBefore = lrclibProvider.callCount
        let neteaseCallsBefore = neteaseProvider.callCount

        // Switching to `.auto` must reuse the preference-compatible cached NetEase result with ZERO forced network fetch!
        model.settings.providerPreference = .auto
        let reusedNetEase = await waitUntil { model.lyricsState == .loaded(neteaseDoc, fromCache: true) }
        XCTAssertTrue(reusedNetEase, "Preference change should reuse preference-compatible cache hit")
        XCTAssertEqual(lrclibProvider.callCount, lrclibCallsBefore, "Cache hit must not force an LRCLIB network refetch")
        XCTAssertEqual(neteaseProvider.callCount, neteaseCallsBefore, "Cache hit must not force a NetEase network refetch")

        // Switching to an incompatible preference (`.kugouFirst`) keeps current lyrics on screen while fetching!
        shouldGateKugou.withLock { $0 = true }
        model.settings.providerPreference = .kugouFirst
        await kugouStarted.wait()
        XCTAssertEqual(
            model.lyricsState.document?.provider,
            .netease,
            "Current lyrics must remain visible (no flash to .loading) while switching provider preference"
        )
        releaseKugou.open()
        let loadedKugou = await waitUntil { model.lyricsState == .loaded(kugouDoc, fromCache: false) }
        XCTAssertTrue(loadedKugou)
    }

    // MARK: - 17. Seek, Local LRC Import/Export, Settings Preview Gating, Cursor Dodge & Onboarding

    func testSeekImportExportLocalLRCSettingsPreviewGatingCursorDodgeAndOnboarding() async throws {
        let fixedNow = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_700_002_000))
        let bridge = MockSpotifyBridge()
        let cache = makeLyricsCache()
        let localDir = makeTempDir().appendingPathComponent("local-lyrics", isDirectory: true)
        let track = Track(id: "spotify:track:io1", name: "Seek & LRC Song", artist: "Artist", duration: 120)

        let lyricsService = LyricsService(
            providers: [StubLyricsProvider(id: .lrclib) { _ in nil }],
            cache: cache,
            localLyricsDirectory: localDir
        )
        let monitor = SpotifyPlaybackMonitor(bridge: bridge)
        let defaults = makeIsolatedDefaults()

        bridge.setSnapshot(PlaybackSnapshot(status: .playing, track: track, position: 5.0, capturedAt: fixedNow.withLock { $0 }, isSpotifyRunning: true))

        let model = AppModel(
            monitor: monitor,
            lyricsService: lyricsService,
            networkMonitor: MockNetworkMonitor(),
            userDefaults: defaults,
            settingsSaveDebounceNanoseconds: 400_000_000,
            initialUpdateCheckDelayNanoseconds: 3_600_000_000_000,
            now: { fixedNow.withLock { $0 } }
        )
        model.settings.autoCheckUpdates = false
        model.start()
        defer { model.stop() }

        let initialSettled = await waitUntil { model.lyricsState == .notFound }
        XCTAssertTrue(initialSettled)
        XCTAssertFalse(model.canExportCurrentLRC)

        // 1. Local .lrc import & export.
        let sampleLRC = """
        [ti:Seek & LRC Song]
        [ar:Artist]
        [00:05.00]Opening line
        [00:05.00]开场翻译
        [00:40.00]Chorus line
        [01:10.00]Final verse
        """
        let importURL = makeTempDir().appendingPathComponent("custom.lrc")
        try sampleLRC.write(to: importURL, atomically: true, encoding: .utf8)

        let imported = await model.importLocalLRC(from: importURL)
        XCTAssertTrue(imported)
        XCTAssertEqual(model.lyricsState.document?.provider, .local)
        XCTAssertEqual(model.lyricsState.document?.isUserSelected, true)
        XCTAssertEqual(model.currentFrame.currentLine?.text, "Opening line")
        XCTAssertEqual(model.hudToast?.text, L10n.FullLyrics.importedToast)
        XCTAssertTrue(model.canExportCurrentLRC)

        let exportURL = makeTempDir().appendingPathComponent("exported.lrc")
        XCTAssertTrue(model.exportCurrentLRC(to: exportURL))
        XCTAssertEqual(model.hudToast?.text, L10n.FullLyrics.exportedToast)
        let exportedText = try String(contentsOf: exportURL, encoding: .utf8)
        let reparsed = LRCParser.parse(exportedText)
        XCTAssertEqual(reparsed.lines.map(\.text), ["Opening line", "Chorus line", "Final verse"])
        XCTAssertEqual(reparsed.lines.first?.translation, "开场翻译")

        // Importing empty file fails cleanly without overwriting current lyrics and surfaces localized failure toast.
        let emptyURL = makeTempDir().appendingPathComponent("empty.lrc")
        try "   \n ".write(to: emptyURL, atomically: true, encoding: .utf8)
        let emptyImported = await model.importLocalLRC(from: emptyURL)
        XCTAssertFalse(emptyImported)
        XCTAssertEqual(model.lyricsState.document?.provider, .local)
        XCTAssertEqual(model.hudToast?.text, L10n.FullLyrics.importFailed)

        // 2. Optimistic seek(to:) + clamping + bridge forwarding.
        model.seek(to: 42.0)
        XCTAssertEqual(model.snapshot.position, 42.0, accuracy: 0.001)
        XCTAssertEqual(model.estimatedPlaybackPosition(at: fixedNow.withLock { $0 }), 42.0, accuracy: 0.001)
        XCTAssertEqual(model.currentFrame.currentLine?.text, "Chorus line")

        model.seek(to: -10.0)
        XCTAssertEqual(model.snapshot.position, 0.0, accuracy: 0.001)

        model.seek(to: 999.0)
        XCTAssertEqual(model.snapshot.position, 120.0, accuracy: 0.001)

        let seekForwarded = await waitUntil { bridge.recordedSeekPositions.count == 3 }
        XCTAssertTrue(seekForwarded)
        XCTAssertEqual(bridge.recordedSeekPositions[0], 42.0, accuracy: 0.001)
        XCTAssertEqual(bridge.recordedSeekPositions[1], 0.0, accuracy: 0.001)
        XCTAssertEqual(bridge.recordedSeekPositions[2], 120.0, accuracy: 0.001)

        // Bridge error dismissal.
        bridge.setControlErrors(seek: SpotifyBridgeError.scriptExecutionFailed("Seek failed"))
        model.seek(to: 10.0)
        let gotSeekErr = await waitUntil { model.lastBridgeError?.contains("Seek failed") == true }
        XCTAssertTrue(gotSeekErr)
        model.dismissBridgeError()
        XCTAssertNil(model.lastBridgeError)

        // 3. Smart Cursor Dodge auto-reset on interactive mode & hidden overlay.
        XCTAssertTrue(model.isBaseOverlayVisible)
        XCTAssertFalse(model.isInteractiveMode)
        model.isCursorDodging = true
        XCTAssertTrue(model.isCursorDodging)

        model.isOptionKeyPressed = true
        XCTAssertTrue(model.isInteractiveMode)
        XCTAssertFalse(model.isCursorDodging, "Entering interactive mode must auto-reset isCursorDodging")
        model.isOptionKeyPressed = false

        model.isCursorDodging = true
        XCTAssertTrue(model.isCursorDodging)
        model.settings.isOverlayVisible = false
        XCTAssertFalse(model.isBaseOverlayVisible)
        XCTAssertFalse(model.isCursorDodging, "Hiding overlay must auto-reset isCursorDodging")

        // 4. settingsForceOverlayPreview gating for Settings tabs.
        var visibilityCallbacks = 0
        model.onOverlayVisibilityNeeded = { visibilityCallbacks += 1 }
        model.isSettingsWindowOpen = true
        XCTAssertTrue(model.settingsForceOverlayPreview)
        XCTAssertTrue(model.shouldDisplayOverlay, "Settings preview force-shows hidden overlay while preview is enabled")

        let callbacksBeforePreviewOff = visibilityCallbacks
        model.settingsForceOverlayPreview = false
        XCTAssertFalse(model.shouldDisplayOverlay, "General tab (settingsForceOverlayPreview == false) must not force-pop hidden overlay")
        XCTAssertFalse(model.isRenderTimerScheduled)
        XCTAssertGreaterThan(visibilityCallbacks, callbacksBeforePreviewOff)
        model.isSettingsWindowOpen = false

        // 5. Onboarding callbacks & immediate synchronous persistence.
        var onboardingOpened = 0
        model.onOpenOnboarding = { onboardingOpened += 1 }
        model.openOnboardingWindow()
        XCTAssertEqual(onboardingOpened, 1)

        XCTAssertFalse(model.settings.hasCompletedOnboarding)
        model.completeOnboarding()
        XCTAssertTrue(model.settings.hasCompletedOnboarding)
        XCTAssertTrue(
            AppSettings.load(from: defaults).hasCompletedOnboarding,
            "completeOnboarding() must flush settings immediately to UserDefaults"
        )
    }

    // MARK: - 18. UpdateController Post-Failure Late Progress Regression

    func testUpdateControllerPostFailureLateProgressNeverOverwritesFailedState() async {
        let archToken = UpdateArchitecture.current.rawValue
        let dmgURL = URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.4.0/Lyrift-0.4.0-\(archToken).dmg")!
        let shaURL = URL(string: "https://github.com/JoyceMkm/Lyrift/releases/download/v0.4.0/Lyrift-0.4.0-\(archToken).dmg.sha256")!
        let release = ReleaseInfo(
            tagName: "v0.4.0",
            version: SemanticVersion(major: 0, minor: 4, patch: 0),
            title: "Lyrift 0.4.0",
            notes: "",
            htmlURL: URL(string: "https://github.com/JoyceMkm/Lyrift/releases/tag/v0.4.0")!,
            dmgDownloadURL: dmgURL,
            dmgFileName: "Lyrift-0.4.0-\(archToken).dmg",
            sha256DownloadURL: shaURL,
            publishedAt: nil
        )

        // Multi-chunk DMG payload (64KB -> ~64 `didWriteData` progress callbacks!) followed by a
        // SHA256 HTTP 500 failure so late `.downloading` / `.verifying` MainActor stage tasks race with `.failed`.
        let payload = Data(repeating: 0x5A, count: 64 * 1024)
        let session = makeMockURLSession { request in
            let url = request.url!
            if url.path.hasSuffix(".dmg") {
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Length": "\(payload.count)"]
                )!
                return (resp, payload)
            }
            let resp = HTTPURLResponse(url: url, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (resp, Data("checksum unavailable".utf8))
        }

        let dummyApp = makeTempDir().appendingPathComponent("Lyrift.app", isDirectory: true)
        try? FileManager.default.createDirectory(at: dummyApp, withIntermediateDirectories: true)

        let controller = UpdateController(
            service: UpdateService(session: session),
            installer: UpdateInstaller(session: session, publicKeyBase64: nil),
            currentVersionProvider: { SemanticVersion(major: 0, minor: 1, patch: 0) },
            targetAppURL: dummyApp,
            initialCheckDelayNanoseconds: 3_600_000_000_000,
            checkIntervalNanoseconds: 3_600_000_000_000,
            terminateApp: {},
            openURL: { _ in }
        )

        controller.install(release)
        let enteredFailed = await waitUntil {
            if case .failed = controller.state { return true }
            return false
        }
        XCTAssertTrue(enteredFailed, "Checksum HTTP 500 must transition UpdateController to .failed")

        // Drain any late-queued MainActor progress/verifying tasks and verify `.failed` is never overwritten.
        try? await Task.sleep(nanoseconds: 120_000_000)
        if case .failed = controller.state {
            // Expected: late stage updates must not clobber `.failed` back to `.installing`.
        } else {
            XCTFail("Late progress/stage update overwrote .failed state with \(controller.state)")
        }
    }

    // MARK: - 19. Wave 1/2 Bilingual L10n & Design Helpers

    func testWave1AndWave2BilingualLocalizationAndDesignHelpers() {
        func containsCJK(_ text: String) -> Bool {
            text.unicodeScalars.contains { scalar in
                (0x4E00...0x9FFF).contains(scalar.value)
            }
        }

        func collectWave12Strings() -> [String] {
            [
                L10n.Providers.local,
                L10n.Presets.lightFrostedTitle,
                L10n.Presets.lightFrostedSubtitle,
                L10n.MenuBar.restoreAutomaticLyricsHelp,
                L10n.MenuBar.tagManual,
                L10n.MenuBar.tagPlain,
                L10n.MenuBar.tagKaraoke,
                L10n.MenuBar.tagRomaji,
                L10n.MenuBar.fullLyricsButton,
                L10n.MenuBar.importLRCButton,
                L10n.MenuBar.exportLRCButton,
                L10n.MenuBar.durationMismatchWarning(7),
                L10n.MenuBar.playbackProgress,
                L10n.MenuBar.moreActionsHelp,
                L10n.MenuBar.translationUnavailable,
                L10n.Settings.showRomanization,
                L10n.Settings.karaokeHighlight,
                L10n.Settings.fadeOnHover,
                L10n.Settings.fadeOnHoverHint,
                L10n.Settings.hoverOpacity,
                L10n.Settings.showInMenuBar,
                L10n.Settings.menuBarMaxWidth,
                L10n.Settings.globalOffset,
                L10n.Settings.globalOffsetHint,
                L10n.Settings.globalHotkeys,
                L10n.Settings.globalHotkeysHint,
                L10n.Settings.hotkeyToggleOverlay,
                L10n.Settings.hotkeyToggleLock,
                L10n.Settings.hotkeyOffsetAdjust,
                L10n.Settings.hotkeyOffsetReset,
                L10n.Settings.hotkeyFullLyrics,
                L10n.Settings.shortcutSettingsTabs,
                L10n.Settings.shortcutQuitApp,
                L10n.FullLyrics.windowTitle,
                L10n.FullLyrics.syncToCurrent,
                L10n.FullLyrics.clickToSeekHint,
                L10n.FullLyrics.copyAll,
                L10n.FullLyrics.copyLine,
                L10n.FullLyrics.copiedToast,
                L10n.FullLyrics.importedToast,
                L10n.FullLyrics.exportedToast,
                L10n.FullLyrics.importFailed,
                L10n.FullLyrics.exportFailed,
                L10n.FullLyrics.emptyTitle,
                L10n.Onboarding.windowTitle,
                L10n.Onboarding.subtitle,
                L10n.Onboarding.stepPermissionTitle,
                L10n.Onboarding.stepPermissionDesc,
                L10n.Onboarding.permissionConnected,
                L10n.Onboarding.permissionCheckButton,
                L10n.Onboarding.stepHoverTitle,
                L10n.Onboarding.stepHoverDesc,
                L10n.Onboarding.stepHotkeyTitle,
                L10n.Onboarding.stepHotkeyDesc,
                L10n.Onboarding.getStartedButton,
                L10n.Onboarding.openGuide,
                PlaybackProgressMicroBar.accessibilityLabelText()
            ]
        }

        let enStrings = L10n.withLanguage(.english) { collectWave12Strings() }
        let zhStrings = L10n.withLanguage(.simplifiedChinese) { collectWave12Strings() }

        XCTAssertEqual(enStrings.count, zhStrings.count)
        for (en, zh) in zip(enStrings, zhStrings) {
            XCTAssertFalse(en.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(zh.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(containsCJK(en), "English Wave 1/2 string must not contain CJK: '\(en)'")
            XCTAssertTrue(containsCJK(zh), "Simplified Chinese Wave 1/2 string must contain CJK: '\(zh)'")
            XCTAssertNotEqual(en, zh)
        }

        // Latin romanization preview sample differs between English and Simplified Chinese without CJK glyphs.
        let enRomaji = L10n.withLanguage(.english) { L10n.Settings.previewSampleRomanization }
        let zhRomaji = L10n.withLanguage(.simplifiedChinese) { L10n.Settings.previewSampleRomanization }
        XCTAssertEqual(enRomaji, "yoru no kaze ga fuku")
        XCTAssertEqual(zhRomaji, "Wan feng chui guo chuang tai")
        XCTAssertFalse(containsCJK(enRomaji))
        XCTAssertFalse(containsCJK(zhRomaji))

        // VoiceOver progress value formatting.
        XCTAssertEqual(
            L10n.withLanguage(.english) { PlaybackProgressMicroBar.accessibilityValueText(position: 65, duration: 200) },
            "1:05 of 3:20"
        )
        XCTAssertEqual(
            L10n.withLanguage(.simplifiedChinese) { PlaybackProgressMicroBar.accessibilityValueText(position: 65, duration: 200) },
            "1:05 / 3:20"
        )

        // LyriftGlassPillSurface rim attenuation & darkOnLight control tone.
        XCTAssertEqual(LyriftGlassPillSurface.rimAttenuation(for: 0.68), 1.0, accuracy: 0.0001)
        XCTAssertEqual(LyriftGlassPillSurface.rimAttenuation(for: 0.35), 1.0, accuracy: 0.0001)
        XCTAssertLessThan(LyriftGlassPillSurface.rimAttenuation(for: 0.20), 0.60)
        XCTAssertGreaterThan(LyriftGlassPillSurface.rimAttenuation(for: 0.20), 0.50)
        XCTAssertEqual(LyriftGlassPillSurface.rimAttenuation(for: 0.0), 0.0, accuracy: 0.0001)
        XCTAssertEqual(LyriftControlTone.darkOnLight, .darkOnLight)
    }

    // MARK: - 20. Light Glass Luminance, GPU Karaoke Timeline & Full Lyrics Formatting

    func testLightGlassLuminanceKaraokeTimelineBuilderAndFullLyricsFormatter() {
        // 1. Light frosted glass detection matches `.lightFrosted` and custom dark ink on frosted pill only.
        for preset in LyricsStylePreset.allCases {
            var s = AppSettings()
            s.apply(preset: preset)
            XCTAssertEqual(
                FloatingLyricsView.isLightGlassSurface(for: s),
                preset == .lightFrosted,
                "Preset \(preset.rawValue) light glass surface detection mismatch"
            )
        }
        var customDarkInk = AppSettings(
            backdropStyle: .frostedPill,
            primaryColor: RGBAColor(red: 0.15, green: 0.15, blue: 0.20)
        )
        XCTAssertTrue(FloatingLyricsView.isLightGlassSurface(for: customDarkInk))
        customDarkInk.backdropStyle = .shadowTextOnly
        XCTAssertFalse(FloatingLyricsView.isLightGlassSurface(for: customDarkInk))

        // 2. Word-level piecewise karaoke plan preserves pauses and mid-line seek phase.
        let wordLine = LyricLine(
            time: 10.0,
            text: "Hello world",
            words: [
                LyricWord(startTime: 10.0, duration: 1.0, text: "Hello"),
                LyricWord(startTime: 12.0, duration: 1.0, text: "world")
            ]
        )
        let fullWordPlan = KaraokeTimelineBuilder.makePlan(for: wordLine, at: 10.0, lineEndTime: 14.0)
        XCTAssertTrue(fullWordPlan.shouldAnimate)
        XCTAssertEqual(fullWordPlan.initialProgress, 0.0, accuracy: 0.001)
        XCTAssertEqual(fullWordPlan.duration, 3.0, accuracy: 0.001)
        XCTAssertEqual(fullWordPlan.keyTimes.first ?? -1, 0.0, accuracy: 0.0001)
        XCTAssertEqual(fullWordPlan.keyTimes.last ?? -1, 1.0, accuracy: 0.0001)
        XCTAssertEqual(fullWordPlan.progresses.last ?? -1, 1.0, accuracy: 0.0001)
        // Verify monotonic keyTimes and inter-word hold around 11.0s -> 12.0s.
        for i in 1..<fullWordPlan.keyTimes.count {
            XCTAssertGreaterThanOrEqual(fullWordPlan.keyTimes[i], fullWordPlan.keyTimes[i - 1])
        }

        // Seeking mid-way through word 2 starts at ~75% progress with 0.5s remaining.
        let resumedPlan = KaraokeTimelineBuilder.makePlan(for: wordLine, at: 12.5, lineEndTime: 14.0)
        XCTAssertTrue(resumedPlan.shouldAnimate)
        XCTAssertEqual(resumedPlan.initialProgress, 0.75, accuracy: 0.01)
        XCTAssertEqual(resumedPlan.duration, 0.5, accuracy: 0.001)

        // Past end of line produces static completed plan (no GPU animation needed).
        let finishedPlan = KaraokeTimelineBuilder.makePlan(for: wordLine, at: 13.5, lineEndTime: 14.0)
        XCTAssertFalse(finishedPlan.shouldAnimate)
        XCTAssertEqual(finishedPlan.initialProgress, 1.0, accuracy: 0.001)

        // Line-level fallback (words == nil) builds 2-keyframe linear sweep, and splitForTwoLines splits at 0.5.
        let linearLine = LyricLine(time: 20.0, text: "Linear sweep lyric")
        let linearPlan = KaraokeTimelineBuilder.makePlan(for: linearLine, at: 20.0, lineEndTime: 24.0)
        XCTAssertTrue(linearPlan.shouldAnimate)
        XCTAssertEqual(linearPlan.keyTimes, [0.0, 1.0])
        XCTAssertEqual(linearPlan.progresses, [0.0, 1.0])
        XCTAssertEqual(linearPlan.duration, 4.0, accuracy: 0.001)

        let split = KaraokeTimelineBuilder.splitForTwoLines(linearPlan)
        XCTAssertEqual(split.top.keyTimes, [0.0, 0.5, 1.0])
        XCTAssertEqual(split.top.progresses, [0.0, 1.0, 1.0])
        XCTAssertEqual(split.bottom.keyTimes, [0.0, 0.5, 1.0])
        XCTAssertEqual(split.bottom.progresses, [0.0, 0.0, 1.0])

        // 3. FullLyricsFormatter timestamp, clipboard text, and filename sanitization.
        XCTAssertEqual(FullLyricsFormatter.timestamp(for: -3), "[00:00]")
        XCTAssertEqual(FullLyricsFormatter.timestamp(for: 65.9), "[01:05]")
        let sampleDoc = LyricsDocument(
            trackID: "spotify:track:fmt1",
            trackName: "Rock/Roll: Live",
            artistName: "AC/DC",
            provider: .netease,
            kind: .synced,
            lines: [
                LyricLine(time: 5.0, text: "Line One", translation: "Trans One", romanization: "Rom One")
            ]
        )
        XCTAssertEqual(
            FullLyricsFormatter.copyableText(for: sampleDoc, showRomanization: true, showTranslation: true),
            "Rom One\nLine One\nTrans One"
        )
        XCTAssertEqual(
            FullLyricsFormatter.copyableText(for: sampleDoc, showRomanization: false, showTranslation: false),
            "Line One"
        )
        let track = Track(id: "spotify:track:fmt1", name: "Rock/Roll: Live", artist: "AC/DC", duration: 180)
        XCTAssertEqual(
            FullLyricsFormatter.sanitizedExportFilename(for: track, document: sampleDoc),
            "AC_DC - Rock_Roll_ Live.lrc"
        )
    }
}
