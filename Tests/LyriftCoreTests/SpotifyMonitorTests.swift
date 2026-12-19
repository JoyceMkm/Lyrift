import AppKit
import CoreServices
import Foundation
import os
import XCTest
@testable import LyriftCore

// MARK: - Thread-Safe Mocks

private final class MockSpotifyBridge: SpotifyBridgeProtocol, Sendable {
    private struct State {
        var running: Bool = true
        var fetchCount: Int = 0
        var activeFetches: Int = 0
        var maxConcurrentFetches: Int = 0
        var controlCalls: [String] = []

        var snapshotResult: Result<PlaybackSnapshot, Error> = .success(.idle)
        var playPauseError: Error?
        var nextTrackError: Error?
        var previousTrackError: Error?

        var fetchGate: (@Sendable () async throws -> PlaybackSnapshot)?
        var onFetchEntered: (@Sendable (Int) -> Void)?
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    var isRunning: Bool {
        get { stateLock.withLock { $0.running } }
        set { stateLock.withLock { $0.running = newValue } }
    }

    var fetchCount: Int {
        stateLock.withLock { $0.fetchCount }
    }

    var maxConcurrentFetches: Int {
        stateLock.withLock { $0.maxConcurrentFetches }
    }

    var controlCalls: [String] {
        stateLock.withLock { $0.controlCalls }
    }

    func setSnapshot(_ snapshot: PlaybackSnapshot) {
        stateLock.withLock {
            $0.snapshotResult = .success(snapshot)
            $0.fetchGate = nil
        }
    }

    func setFetchError(_ error: Error) {
        stateLock.withLock {
            $0.snapshotResult = .failure(error)
            $0.fetchGate = nil
        }
    }

    func setFetchHandler(_ handler: (@Sendable () async throws -> PlaybackSnapshot)?) {
        stateLock.withLock { $0.fetchGate = handler }
    }

    func setOnFetchEntered(_ callback: (@Sendable (Int) -> Void)?) {
        stateLock.withLock { $0.onFetchEntered = callback }
    }

    func setControlErrors(playPause: Error? = nil, nextTrack: Error? = nil, previousTrack: Error? = nil) {
        stateLock.withLock {
            $0.playPauseError = playPause
            $0.nextTrackError = nextTrack
            $0.previousTrackError = previousTrack
        }
    }

    func isSpotifyRunning() -> Bool {
        stateLock.withLock { $0.running }
    }

    func fetchSnapshot() async throws -> PlaybackSnapshot {
        let (count, gate, result, onEnter) = stateLock.withLock { state -> (
            Int,
            (@Sendable () async throws -> PlaybackSnapshot)?,
            Result<PlaybackSnapshot, Error>,
            (@Sendable (Int) -> Void)?
        ) in
            state.fetchCount += 1
            state.activeFetches += 1
            if state.activeFetches > state.maxConcurrentFetches {
                state.maxConcurrentFetches = state.activeFetches
            }
            return (state.fetchCount, state.fetchGate, state.snapshotResult, state.onFetchEntered)
        }

        defer {
            stateLock.withLock { $0.activeFetches -= 1 }
        }

        onEnter?(count)

        if let gate {
            return try await gate()
        }
        return try result.get()
    }

    func playPause() async throws {
        let err = stateLock.withLock { state -> Error? in
            state.controlCalls.append("playPause")
            return state.playPauseError
        }
        if let err { throw err }
    }

    func nextTrack() async throws {
        let err = stateLock.withLock { state -> Error? in
            state.controlCalls.append("nextTrack")
            return state.nextTrackError
        }
        if let err { throw err }
    }

    func previousTrack() async throws {
        let err = stateLock.withLock { state -> Error? in
            state.controlCalls.append("previousTrack")
            return state.previousTrackError
        }
        if let err { throw err }
    }
}

private final class MockAppleEventClient: SpotifyAppleEventClient, Sendable {
    private struct State {
        var queriedProperties: [SpotifyAppleEventProperty] = []
        var sentCommands: [SpotifyAppleEventCommand] = []
        var values: [SpotifyAppleEventProperty: Result<SpotifyAppleEventValue, Error>] = [:]
        /// One-shot results consumed before `values`, in order.
        var queuedResults: [SpotifyAppleEventProperty: [Result<SpotifyAppleEventValue, Error>]] = [:]
        var commandError: Error?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var queriedProperties: [SpotifyAppleEventProperty] {
        lock.withLock { $0.queriedProperties }
    }

    var sentCommands: [SpotifyAppleEventCommand] {
        lock.withLock { $0.sentCommands }
    }

    func resetLog() {
        lock.withLock {
            $0.queriedProperties.removeAll()
            $0.sentCommands.removeAll()
        }
    }

    func setValue(_ value: SpotifyAppleEventValue, for property: SpotifyAppleEventProperty) {
        lock.withLock { $0.values[property] = .success(value) }
    }

    func setError(_ error: Error, for property: SpotifyAppleEventProperty) {
        lock.withLock { $0.values[property] = .failure(error) }
    }

    func enqueue(_ results: [Result<SpotifyAppleEventValue, Error>], for property: SpotifyAppleEventProperty) {
        lock.withLock { $0.queuedResults[property, default: []].append(contentsOf: results) }
    }

    func setCommandError(_ error: Error?) {
        lock.withLock { $0.commandError = error }
    }

    func getProperty(
        _ property: SpotifyAppleEventProperty,
        targetPID: pid_t,
        timeout: TimeInterval
    ) throws -> SpotifyAppleEventValue {
        let result = lock.withLock { state -> Result<SpotifyAppleEventValue, Error> in
            state.queriedProperties.append(property)
            if var queued = state.queuedResults[property], !queued.isEmpty {
                let next = queued.removeFirst()
                state.queuedResults[property] = queued
                return next
            }
            return state.values[property] ?? .success(.missing)
        }
        return try result.get()
    }

    func sendCommand(
        _ command: SpotifyAppleEventCommand,
        targetPID: pid_t,
        timeout: TimeInterval
    ) throws {
        let err = lock.withLock { state -> Error? in
            state.sentCommands.append(command)
            return state.commandError
        }
        if let err { throw err }
    }
}

/// Thread-safe event collector for `AsyncStream<PlaybackMonitorEvent>` with deterministic waiting.
private final class EventCollector: Sendable {
    private struct Waiter {
        let id: UInt64
        let predicate: @Sendable ([PlaybackMonitorEvent], Bool) -> Bool
        let continuation: CheckedContinuation<Bool, Never>
    }

    private struct State {
        var events: [PlaybackMonitorEvent] = []
        var finished: Bool = false
        var nextWaiterID: UInt64 = 0
        var waiters: [Waiter] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func start(consuming stream: AsyncStream<PlaybackMonitorEvent>) -> Task<Void, Never> {
        Task { [weak self] in
            for await event in stream {
                self?.append(event)
            }
            self?.markFinished()
        }
    }

    var events: [PlaybackMonitorEvent] {
        lock.withLock { $0.events }
    }

    var isFinished: Bool {
        lock.withLock { $0.finished }
    }

    private func append(_ event: PlaybackMonitorEvent) {
        let toResume: [CheckedContinuation<Bool, Never>] = lock.withLock { state in
            state.events.append(event)
            var matched: [CheckedContinuation<Bool, Never>] = []
            state.waiters.removeAll { waiter in
                if waiter.predicate(state.events, state.finished) {
                    matched.append(waiter.continuation)
                    return true
                }
                return false
            }
            return matched
        }
        for continuation in toResume {
            continuation.resume(returning: true)
        }
    }

    private func markFinished() {
        let toResume: [CheckedContinuation<Bool, Never>] = lock.withLock { state in
            state.finished = true
            let all = state.waiters.map(\.continuation)
            state.waiters.removeAll()
            return all
        }
        for continuation in toResume {
            continuation.resume(returning: true)
        }
    }

    func waitUntil(
        timeoutSeconds: Double = 2.0,
        predicate: @escaping @Sendable ([PlaybackMonitorEvent], Bool) -> Bool
    ) async -> Bool {
        let alreadySatisfied: Bool = lock.withLock { predicate($0.events, $0.finished) }
        if alreadySatisfied { return true }

        let waiterID: UInt64 = lock.withLock { state in
            state.nextWaiterID &+= 1
            return state.nextWaiterID
        }

        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            let timedOut: CheckedContinuation<Bool, Never>? = self.lock.withLock { state in
                guard let idx = state.waiters.firstIndex(where: { $0.id == waiterID }) else {
                    return nil
                }
                return state.waiters.remove(at: idx).continuation
            }
            timedOut?.resume(returning: false)
        }
        defer { timeoutTask.cancel() }

        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let immediate: Bool = lock.withLock { state in
                if predicate(state.events, state.finished) {
                    return true
                }
                state.waiters.append(Waiter(id: waiterID, predicate: predicate, continuation: continuation))
                return false
            }
            if immediate {
                continuation.resume(returning: true)
            }
        }
        return result && lock.withLock { predicate($0.events, $0.finished) }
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
            let shouldResumeNow = lock.withLock { state -> Bool in
                if state.isOpen { return true }
                state.waiters.append(continuation)
                return false
            }
            if shouldResumeNow {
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

// MARK: - Tests

final class SpotifyMonitorTests: XCTestCase {
    private func makeFastMonitor(
        bridge: MockSpotifyBridge,
        distributedCenter: NotificationCenter = NotificationCenter(),
        workspaceCenter: NotificationCenter = NotificationCenter(),
        pollIntervalNs: UInt64 = 25_000_000,
        confirmDelayNs: UInt64 = 15_000_000,
        boostDuration: TimeInterval = 6.0,
        initialIsSpotifyFrontmost: @escaping @Sendable () -> Bool = { false }
    ) -> SpotifyPlaybackMonitor {
        let schedule = SpotifyPlaybackMonitor.PollSchedule(
            intervalNanoseconds: pollIntervalNs,
            toleranceNanoseconds: 0
        )
        return SpotifyPlaybackMonitor(
            bridge: bridge,
            distributedCenter: distributedCenter,
            workspaceCenter: workspaceCenter,
            pollIntervals: .init(
                permissionDenied: schedule,
                notRunning: schedule,
                playingActive: schedule,
                playingBackground: schedule,
                pausedOrStopped: schedule
            ),
            boostDuration: boostDuration,
            quickConfirmDelayNanoseconds: confirmDelayNs,
            notificationConfirmDelayNanoseconds: confirmDelayNs,
            launchConfirmDelayNanoseconds: confirmDelayNs,
            workspaceSpotifyMatcher: { notification in
                (notification.userInfo?["bundleID"] as? String) == AppleEventSpotifyBridge.spotifyBundleIdentifier
            },
            initialIsSpotifyFrontmost: initialIsSpotifyFrontmost
        )
    }

    private func makeAdaptiveMonitor(
        bridge: MockSpotifyBridge,
        distributedCenter: NotificationCenter = NotificationCenter(),
        workspaceCenter: NotificationCenter = NotificationCenter(),
        pollIntervals: SpotifyPlaybackMonitor.PollIntervals,
        boostDuration: TimeInterval = 0.18,
        confirmDelayNs: UInt64 = 15_000_000,
        initialIsSpotifyFrontmost: @escaping @Sendable () -> Bool = { false }
    ) -> SpotifyPlaybackMonitor {
        SpotifyPlaybackMonitor(
            bridge: bridge,
            distributedCenter: distributedCenter,
            workspaceCenter: workspaceCenter,
            pollIntervals: pollIntervals,
            boostDuration: boostDuration,
            quickConfirmDelayNanoseconds: confirmDelayNs,
            notificationConfirmDelayNanoseconds: confirmDelayNs,
            launchConfirmDelayNanoseconds: confirmDelayNs,
            workspaceSpotifyMatcher: { notification in
                (notification.userInfo?["bundleID"] as? String) == AppleEventSpotifyBridge.spotifyBundleIdentifier
            },
            initialIsSpotifyFrontmost: initialIsSpotifyFrontmost
        )
    }

    private func makeTrack(
        id: String = "spotify:track:1",
        name: String = "Song A",
        artist: String = "Artist A",
        album: String = "Album A",
        duration: TimeInterval = 200
    ) -> Track {
        Track(id: id, name: name, artist: artist, album: album, duration: duration)
    }

    // MARK: - Monitor Tests

    func testInitialSnapshotDelivery() async {
        let bridge = MockSpotifyBridge()
        let track = makeTrack()
        let initial = PlaybackSnapshot(status: .playing, track: track, position: 12.5, isSpotifyRunning: true)
        bridge.setSnapshot(initial)

        let monitor = makeFastMonitor(bridge: bridge, pollIntervalNs: 5_000_000_000)
        let collector = EventCollector()
        let consumer = collector.start(consuming: monitor.events())
        defer {
            monitor.stop()
            consumer.cancel()
        }

        let gotInitial = await collector.waitUntil { events, _ in
            events.contains(.snapshot(initial))
        }
        XCTAssertTrue(gotInitial)
        XCTAssertEqual(collector.events, [.snapshot(initial)])
    }

    func testDriftResyncThresholdEmitsOnlyWhenExceedingThreshold() async {
        let bridge = MockSpotifyBridge()
        let track = makeTrack()
        let start = Date()
        let initial = PlaybackSnapshot(status: .playing, track: track, position: 10.0, capturedAt: start, isSpotifyRunning: true)
        bridge.setSnapshot(initial)

        let monitor = makeFastMonitor(bridge: bridge, pollIntervalNs: 15_000_000)
        let collector = EventCollector()
        let consumer = collector.start(consuming: monitor.events())
        defer {
            monitor.stop()
            consumer.cancel()
        }

        let gotInitial = await collector.waitUntil { events, _ in !events.isEmpty }
        XCTAssertTrue(gotInitial)

        // Measurement noise (0.015s < 0.025s threshold) should NOT trigger a snapshot emission.
        let smallDrift = PlaybackSnapshot(
            status: .playing,
            track: track,
            position: initial.interpolatedPosition(at: start.addingTimeInterval(0.1)) + 0.015,
            capturedAt: start.addingTimeInterval(0.1),
            isSpotifyRunning: true
        )
        bridge.setSnapshot(smallDrift)

        let pollsBeforeSeek = bridge.fetchCount
        let polledAgain = await waitForCondition { bridge.fetchCount >= pollsBeforeSeek + 2 }
        XCTAssertTrue(polledAgain)
        XCTAssertEqual(collector.events.count, 1, "Small drift under the resync threshold should not emit a new snapshot")

        // A ~40ms anchor error (Spotify still settling after a track start) MUST be corrected.
        let settledAnchor = PlaybackSnapshot(
            status: .playing,
            track: track,
            position: initial.interpolatedPosition(at: start.addingTimeInterval(0.2)) + 0.04,
            capturedAt: start.addingTimeInterval(0.2),
            isSpotifyRunning: true
        )
        bridge.setSnapshot(settledAnchor)
        let gotSettled = await collector.waitUntil { events, _ in
            events.contains(.snapshot(settledAnchor))
        }
        XCTAssertTrue(gotSettled, "A 40ms anchor error must be re-anchored by the next poll")

        // The same drift measured with a slow, uncertain sample is not trusted enough to re-anchor.
        let uncertain = PlaybackSnapshot(
            status: .playing,
            track: track,
            position: settledAnchor.interpolatedPosition(at: start.addingTimeInterval(0.3)) + 0.04,
            capturedAt: start.addingTimeInterval(0.3),
            isSpotifyRunning: true,
            positionUncertainty: 0.03
        )
        let eventsBeforeUncertain = collector.events.count
        bridge.setSnapshot(uncertain)
        let pollsBeforeUncertain = bridge.fetchCount
        let polledUncertain = await waitForCondition { bridge.fetchCount >= pollsBeforeUncertain + 2 }
        XCTAssertTrue(polledUncertain)
        XCTAssertEqual(collector.events.count, eventsBeforeUncertain, "Drift within threshold + uncertainty must not emit")

        // Large seek (jump to 75.0s, well above the threshold) MUST trigger a resync snapshot.
        let seeked = PlaybackSnapshot(
            status: .playing,
            track: track,
            position: 75.0,
            capturedAt: Date(),
            isSpotifyRunning: true
        )
        bridge.setSnapshot(seeked)

        let gotSeek = await collector.waitUntil { events, _ in
            events.contains(.snapshot(seeked))
        }
        XCTAssertTrue(gotSeek)
    }

    func testNoRedundantBridgeErrorNilOnSteadyPollsAndSingleClearOnRecovery() async {
        let bridge = MockSpotifyBridge()
        let track = makeTrack()
        let anchor = Date()
        bridge.setFetchHandler {
            let now = Date()
            let pos = 20.0 + max(0, now.timeIntervalSince(anchor))
            return PlaybackSnapshot(status: .playing, track: track, position: pos, capturedAt: now, isSpotifyRunning: true)
        }

        let monitor = makeFastMonitor(bridge: bridge, pollIntervalNs: 15_000_000)
        let collector = EventCollector()
        let consumer = collector.start(consuming: monitor.events())
        defer {
            monitor.stop()
            consumer.cancel()
        }

        // Wait for several steady background polls.
        let polledSeveralTimes = await waitForCondition { bridge.fetchCount >= 4 }
        XCTAssertTrue(polledSeveralTimes)

        let steadyEvents = collector.events
        XCTAssertEqual(steadyEvents.count, 1, "Steady playback should emit only the initial snapshot")
        XCTAssertFalse(steadyEvents.contains(.bridgeError(nil)), "Steady polls must never emit redundant .bridgeError(nil)")

        // Trigger a transient bridge error -> must emit .bridgeError(message) once.
        let transient = SpotifyBridgeError.scriptExecutionFailed("Timed out (-1712)")
        bridge.setFetchError(transient)

        let gotError = await collector.waitUntil { events, _ in
            events.contains(.bridgeError(transient.localizedDescription))
        }
        XCTAssertTrue(gotError)

        // Recover -> must emit .bridgeError(nil) exactly once, then stay quiet on further steady polls.
        bridge.setFetchHandler {
            let now = Date()
            let pos = 20.0 + max(0, now.timeIntervalSince(anchor))
            return PlaybackSnapshot(status: .playing, track: track, position: pos, capturedAt: now, isSpotifyRunning: true)
        }

        let gotClear = await collector.waitUntil { events, _ in
            events.contains(.bridgeError(nil))
        }
        XCTAssertTrue(gotClear)

        let pollsAfterClear = bridge.fetchCount
        let polledAfterRecovery = await waitForCondition { bridge.fetchCount >= pollsAfterClear + 3 }
        XCTAssertTrue(polledAfterRecovery)

        let nilErrorCount = collector.events.filter { $0 == .bridgeError(nil) }.count
        XCTAssertEqual(nilErrorCount, 1, ".bridgeError(nil) must only be emitted once on transition from non-nil to nil")
    }

    func testPermissionDeniedPausesBackgroundPollingAndRefreshNowRestores() async {
        let bridge = MockSpotifyBridge()
        bridge.setFetchError(SpotifyBridgeError.automationPermissionDenied)

        let monitor = makeFastMonitor(bridge: bridge, pollIntervalNs: 15_000_000)
        let collector = EventCollector()
        let consumer = collector.start(consuming: monitor.events())
        defer {
            monitor.stop()
            consumer.cancel()
        }

        let gotDenied = await collector.waitUntil { events, _ in
            events.contains(.permissionDenied)
        }
        XCTAssertTrue(gotDenied)

        let countAfterDenial = bridge.fetchCount
        // Let multiple background poll cycles elapse; bridge must NOT be called again while permission is denied.
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(bridge.fetchCount, countAfterDenial, "Background polling must pause while permission is denied")

        // User grants permission and triggers refreshNow().
        let track = makeTrack(id: "spotify:track:restored", name: "Restored Song")
        let restored = PlaybackSnapshot(status: .playing, track: track, position: 5.0, isSpotifyRunning: true)
        bridge.setSnapshot(restored)

        monitor.refreshNow()

        let gotRestored = await collector.waitUntil { events, _ in
            events.contains(.permissionRestored) && events.contains(.snapshot(restored))
        }
        XCTAssertTrue(gotRestored)

        let restoredIdx = collector.events.firstIndex(of: .permissionRestored)
        let snapIdx = collector.events.firstIndex(of: .snapshot(restored))
        XCTAssertNotNil(restoredIdx)
        XCTAssertNotNil(snapIdx)
        if let restoredIdx, let snapIdx {
            XCTAssertLessThan(restoredIdx, snapIdx)
        }
    }

    func testStaleSlowPollDoesNotOverwriteNewerDistributedNotificationState() async {
        let bridge = MockSpotifyBridge()
        let distCenter = NotificationCenter()

        let enteredGate = AsyncGate()
        let releaseSlowPoll = AsyncGate()

        let staleTrack = makeTrack(id: "spotify:track:old", name: "Old Song", artist: "Old Artist")
        let staleSnapshot = PlaybackSnapshot(status: .playing, track: staleTrack, position: 30.0, isSpotifyRunning: true)

        bridge.setOnFetchEntered { count in
            if count == 1 {
                enteredGate.open()
            }
        }
        bridge.setFetchHandler {
            await releaseSlowPoll.wait()
            return staleSnapshot
        }

        // Disable quick confirmation (long delay) so we strictly isolate the slow poll vs notification race.
        let monitor = makeFastMonitor(
            bridge: bridge,
            distributedCenter: distCenter,
            pollIntervalNs: 5_000_000_000,
            confirmDelayNs: 5_000_000_000
        )
        let collector = EventCollector()
        let consumer = collector.start(consuming: monitor.events())
        defer {
            releaseSlowPoll.open()
            monitor.stop()
            consumer.cancel()
        }

        // Wait until the slow initial poll is actively inside bridge.fetchSnapshot().
        await enteredGate.wait()

        // Newer track arrives via DistributedNotificationCenter while slow poll is still running.
        distCenter.post(
            name: SpotifyPlaybackMonitor.playbackStateNotification,
            object: nil,
            userInfo: [
                "Player State": "Playing",
                "Track ID": "spotify:track:new",
                "Name": "New Song",
                "Artist": "New Artist",
                "Album": "New Album",
                "Duration": NSNumber(value: 180_000),
                "Playback Position": NSNumber(value: 2.0)
            ]
        )

        let gotNewTrack = await collector.waitUntil { events, _ in
            events.contains { event in
                if case let .snapshot(snap) = event {
                    return snap.track?.id == "spotify:track:new"
                }
                return false
            }
        }
        XCTAssertTrue(gotNewTrack)

        // Now release the stale slow poll; it MUST be discarded because stateGeneration advanced!
        releaseSlowPoll.open()
        try? await Task.sleep(nanoseconds: 60_000_000)

        let emittedTrackIDs = collector.events.compactMap { event -> String? in
            if case let .snapshot(snap) = event { return snap.track?.id }
            return nil
        }
        XCTAssertEqual(emittedTrackIDs, ["spotify:track:new"], "Stale slow poll must NOT overwrite newer notification state")
    }

    func testStaleSlowPollDoesNotOverwriteSpotifyTermination() async {
        let bridge = MockSpotifyBridge()
        let workspaceCenter = NotificationCenter()

        let enteredGate = AsyncGate()
        let releaseSlowPoll = AsyncGate()

        let staleSnapshot = PlaybackSnapshot(
            status: .playing,
            track: makeTrack(id: "spotify:track:stale", name: "Stale Song"),
            position: 40.0,
            isSpotifyRunning: true
        )
        bridge.setOnFetchEntered { count in
            if count == 1 { enteredGate.open() }
        }
        bridge.setFetchHandler {
            await releaseSlowPoll.wait()
            return staleSnapshot
        }

        let monitor = makeFastMonitor(
            bridge: bridge,
            workspaceCenter: workspaceCenter,
            pollIntervalNs: 5_000_000_000
        )
        let collector = EventCollector()
        let consumer = collector.start(consuming: monitor.events())
        defer {
            releaseSlowPoll.open()
            monitor.stop()
            consumer.cancel()
        }

        await enteredGate.wait()

        // Spotify terminates while poll is in flight.
        workspaceCenter.post(
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            userInfo: ["bundleID": AppleEventSpotifyBridge.spotifyBundleIdentifier]
        )

        let gotIdle = await collector.waitUntil { events, _ in
            events.contains(.snapshot(.idle))
        }
        XCTAssertTrue(gotIdle)

        // Release slow poll -> must NOT resurrect playing state!
        releaseSlowPoll.open()
        try? await Task.sleep(nanoseconds: 60_000_000)

        XCTAssertEqual(collector.events, [.snapshot(.idle)])
    }

    func testOverlappingPollsCoalesceToSingleBridgeCall() async {
        let bridge = MockSpotifyBridge()
        let enteredGate = AsyncGate()
        let releaseGate = AsyncGate()
        let snapshot = PlaybackSnapshot(status: .playing, track: makeTrack(), position: 15.0, isSpotifyRunning: true)

        bridge.setOnFetchEntered { count in
            if count == 1 { enteredGate.open() }
        }
        bridge.setFetchHandler {
            await releaseGate.wait()
            return snapshot
        }

        let monitor = makeFastMonitor(bridge: bridge, pollIntervalNs: 5_000_000_000)
        let collector = EventCollector()
        let consumer = collector.start(consuming: monitor.events())
        defer {
            releaseGate.open()
            monitor.stop()
            consumer.cancel()
        }

        // Wait for initial sync poll to enter fetchSnapshot().
        await enteredGate.wait()

        // Fire multiple overlapping manual refreshes at the same stateGeneration.
        monitor.refreshNow()
        monitor.refreshNow()
        monitor.refreshNow()
        try? await Task.sleep(nanoseconds: 30_000_000)

        releaseGate.open()

        let gotSnapshot = await collector.waitUntil { events, _ in
            events.contains(.snapshot(snapshot))
        }
        XCTAssertTrue(gotSnapshot)
        try? await Task.sleep(nanoseconds: 40_000_000)

        XCTAssertEqual(bridge.fetchCount, 1, "Overlapping polls at the same generation must coalesce into a single bridge fetch")
        XCTAssertEqual(bridge.maxConcurrentFetches, 1, "Bridge must never experience overlapping concurrent fetchSnapshot calls")
    }

    func testEmptyTrackIDInDistributedNotificationDoesNotInheritPreviousPosition() async {
        let bridge = MockSpotifyBridge()
        let distCenter = NotificationCenter()

        let emptyIDTrack = Track(id: "", name: "First Local File", artist: "A", album: "", duration: 120)
        let initial = PlaybackSnapshot(status: .playing, track: emptyIDTrack, position: 45.0, isSpotifyRunning: true)
        bridge.setSnapshot(initial)

        let monitor = makeFastMonitor(
            bridge: bridge,
            distributedCenter: distCenter,
            pollIntervalNs: 5_000_000_000,
            confirmDelayNs: 5_000_000_000
        )
        let collector = EventCollector()
        let consumer = collector.start(consuming: monitor.events())
        defer {
            monitor.stop()
            consumer.cancel()
        }

        let gotInitial = await collector.waitUntil { events, _ in events.contains(.snapshot(initial)) }
        XCTAssertTrue(gotInitial)

        // Second notification ALSO has empty Track ID and omits Playback Position -> must NOT inherit 45.0s!
        distCenter.post(
            name: SpotifyPlaybackMonitor.playbackStateNotification,
            object: nil,
            userInfo: [
                "Player State": "Playing",
                "Track ID": "",
                "Name": "Second Local File",
                "Artist": "B",
                "Duration": NSNumber(value: 180_000)
            ]
        )

        let gotSecond = await collector.waitUntil { events, _ in
            events.contains { event in
                if case let .snapshot(snap) = event {
                    return snap.track?.name == "Second Local File"
                }
                return false
            }
        }
        XCTAssertTrue(gotSecond)

        let secondSnap = collector.events.compactMap { event -> PlaybackSnapshot? in
            if case let .snapshot(snap) = event, snap.track?.name == "Second Local File" { return snap }
            return nil
        }.first
        XCTAssertEqual(secondSnap?.position ?? -1, 0, accuracy: 0.001, "Empty trackID must not inherit previous empty-ID track's position")
    }

    func testPlaybackControlsErrorPropagationAndQuickConfirmation() async {
        let bridge = MockSpotifyBridge()
        let initial = PlaybackSnapshot(status: .playing, track: makeTrack(id: "t1", name: "Track 1"), position: 10.0, isSpotifyRunning: true)
        bridge.setSnapshot(initial)

        let monitor = makeFastMonitor(bridge: bridge, pollIntervalNs: 5_000_000_000, confirmDelayNs: 20_000_000)
        let collector = EventCollector()
        let consumer = collector.start(consuming: monitor.events())
        defer {
            monitor.stop()
            consumer.cancel()
        }

        let gotInitial = await collector.waitUntil { events, _ in events.contains(.snapshot(initial)) }
        XCTAssertTrue(gotInitial)

        // 1. playPause throws permissionDenied -> emits .permissionDenied and rethrows.
        bridge.setControlErrors(playPause: SpotifyBridgeError.automationPermissionDenied)
        do {
            try await monitor.playPause()
            XCTFail("Expected automationPermissionDenied")
        } catch let err as SpotifyBridgeError {
            XCTAssertEqual(err, .automationPermissionDenied)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let gotPermDenied = await collector.waitUntil { events, _ in events.contains(.permissionDenied) }
        XCTAssertTrue(gotPermDenied)

        // 2. nextTrack throws generic script error -> emits .bridgeError and rethrows.
        let nextError = SpotifyBridgeError.scriptExecutionFailed("Next track failed (-1712)")
        bridge.setControlErrors(nextTrack: nextError)
        do {
            try await monitor.nextTrack()
            XCTFail("Expected scriptExecutionFailed")
        } catch let err as SpotifyBridgeError {
            XCTAssertEqual(err, nextError)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let gotNextErr = await collector.waitUntil { events, _ in
            events.contains(.bridgeError(nextError.localizedDescription))
        }
        XCTAssertTrue(gotNextErr)

        // 3. previousTrack throws notRunning -> emits .bridgeError and rethrows.
        bridge.setControlErrors(previousTrack: SpotifyBridgeError.notRunning)
        do {
            try await monitor.previousTrack()
            XCTFail("Expected notRunning")
        } catch let err as SpotifyBridgeError {
            XCTAssertEqual(err, .notRunning)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let gotPrevErr = await collector.waitUntil { events, _ in
            events.contains(.bridgeError(SpotifyBridgeError.notRunning.localizedDescription))
        }
        XCTAssertTrue(gotPrevErr)

        // 4. playPause succeeds -> restores permission + triggers quick confirmation poll reflecting paused state!
        bridge.setControlErrors()
        let paused = PlaybackSnapshot(status: .paused, track: makeTrack(id: "t1", name: "Track 1"), position: 10.5, isSpotifyRunning: true)
        bridge.setSnapshot(paused)

        try? await monitor.playPause()

        let gotConfirmedPaused = await collector.waitUntil { events, _ in
            events.contains(.permissionRestored) && events.contains(.snapshot(paused))
        }
        XCTAssertTrue(gotConfirmedPaused)
        XCTAssertEqual(bridge.controlCalls, ["playPause", "nextTrack", "previousTrack", "playPause"])
    }

    func testStopFinishesAsyncStreamCleanly() async {
        let bridge = MockSpotifyBridge()
        let initial = PlaybackSnapshot(status: .playing, track: makeTrack(), position: 1.0, isSpotifyRunning: true)
        bridge.setSnapshot(initial)

        let monitor = makeFastMonitor(bridge: bridge, pollIntervalNs: 5_000_000_000)
        let collector = EventCollector()
        let consumer = collector.start(consuming: monitor.events())
        defer { consumer.cancel() }

        let gotInitial = await collector.waitUntil { events, _ in !events.isEmpty }
        XCTAssertTrue(gotInitial)

        monitor.stop()

        let streamEnded = await collector.waitUntil(timeoutSeconds: 2.0) { _, finished in finished }
        XCTAssertTrue(streamEnded, "Calling stop() must finish the AsyncStream so active for-await loops exit cleanly")
    }

    func testRestartingEventsFinishesOldStreamWithoutStoppingNewStream() async {
        let bridge = MockSpotifyBridge()
        let initial = PlaybackSnapshot(status: .playing, track: makeTrack(id: "t1"), position: 5.0, isSpotifyRunning: true)
        bridge.setSnapshot(initial)

        let monitor = makeFastMonitor(bridge: bridge, pollIntervalNs: 5_000_000_000)
        let collector1 = EventCollector()
        let consumer1 = collector1.start(consuming: monitor.events())
        defer { consumer1.cancel() }

        let got1 = await collector1.waitUntil { events, _ in !events.isEmpty }
        XCTAssertTrue(got1)

        // Start a second stream without manually calling stop() first.
        let updated = PlaybackSnapshot(status: .playing, track: makeTrack(id: "t2", name: "Track 2"), position: 1.0, isSpotifyRunning: true)
        bridge.setSnapshot(updated)

        let collector2 = EventCollector()
        let consumer2 = collector2.start(consuming: monitor.events())
        defer {
            monitor.stop()
            consumer2.cancel()
        }

        let firstFinished = await collector1.waitUntil { _, finished in finished }
        XCTAssertTrue(firstFinished, "Old stream should finish when a new stream starts")

        let got2 = await collector2.waitUntil { events, _ in events.contains(.snapshot(updated)) }
        XCTAssertTrue(got2, "New stream must remain active and receive snapshots despite old stream termination")
        XCTAssertFalse(collector2.isFinished)
    }

    func testDefaultPollIntervalsAndCoalescingTolerances() {
        let defaults = SpotifyPlaybackMonitor.PollIntervals.default

        XCTAssertEqual(defaults.playingActive.intervalNanoseconds, 1_500_000_000)
        XCTAssertEqual(defaults.playingActive.toleranceNanoseconds, 150_000_000)

        XCTAssertEqual(defaults.playingBackground.intervalNanoseconds, 3_000_000_000)
        XCTAssertEqual(defaults.playingBackground.toleranceNanoseconds, 300_000_000)

        XCTAssertEqual(defaults.pausedOrStopped.intervalNanoseconds, 10_000_000_000)
        XCTAssertEqual(defaults.pausedOrStopped.toleranceNanoseconds, 1_000_000_000)

        XCTAssertEqual(defaults.notRunning.intervalNanoseconds, 15_000_000_000)
        XCTAssertEqual(defaults.notRunning.toleranceNanoseconds, 1_500_000_000)

        XCTAssertEqual(defaults.permissionDenied.intervalNanoseconds, 30_000_000_000)
        XCTAssertEqual(defaults.permissionDenied.toleranceNanoseconds, 2_000_000_000)
    }

    func testBackgroundPlayingUsesSlowerIntervalThanFrontmostPlaying() async {
        let intervals = SpotifyPlaybackMonitor.PollIntervals(
            permissionDenied: .init(intervalNanoseconds: 2_500_000_000),
            notRunning: .init(intervalNanoseconds: 2_500_000_000),
            playingActive: .init(intervalNanoseconds: 25_000_000),
            playingBackground: .init(intervalNanoseconds: 2_500_000_000),
            pausedOrStopped: .init(intervalNanoseconds: 2_500_000_000)
        )
        let track = makeTrack()

        // 1. Background playback: uses slow playingBackground interval.
        let backgroundBridge = MockSpotifyBridge()
        let bgSnapshot = PlaybackSnapshot(status: .playing, track: track, position: 10.0, isSpotifyRunning: true)
        backgroundBridge.setSnapshot(bgSnapshot)

        let bgMonitor = makeAdaptiveMonitor(
            bridge: backgroundBridge,
            pollIntervals: intervals,
            initialIsSpotifyFrontmost: { false }
        )
        let bgCollector = EventCollector()
        let bgConsumer = bgCollector.start(consuming: bgMonitor.events())
        defer {
            bgMonitor.stop()
            bgConsumer.cancel()
        }

        let gotBgInitial = await bgCollector.waitUntil { events, _ in events.contains(.snapshot(bgSnapshot)) }
        XCTAssertTrue(gotBgInitial)

        let enteredBgSleep = await waitForCondition {
            bgMonitor.activeSleepSchedule == intervals.playingBackground
        }
        XCTAssertTrue(enteredBgSleep, "Background playback must enter playingBackground sleep schedule")
        XCTAssertEqual(bgMonitor.currentPollSchedule(), intervals.playingBackground)

        let bgCountAfterInitial = backgroundBridge.fetchCount
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(
            backgroundBridge.fetchCount,
            bgCountAfterInitial,
            "Background playback must not poll at active frequency"
        )

        // 2. Frontmost playback: uses snappy playingActive interval.
        let frontmostBridge = MockSpotifyBridge()
        let fgSnapshot = PlaybackSnapshot(status: .playing, track: track, position: 10.0, isSpotifyRunning: true)
        frontmostBridge.setSnapshot(fgSnapshot)

        let fgMonitor = makeAdaptiveMonitor(
            bridge: frontmostBridge,
            pollIntervals: intervals,
            initialIsSpotifyFrontmost: { true }
        )
        let fgCollector = EventCollector()
        let fgConsumer = fgCollector.start(consuming: fgMonitor.events())
        defer {
            fgMonitor.stop()
            fgConsumer.cancel()
        }

        let gotFgInitial = await fgCollector.waitUntil { events, _ in events.contains(.snapshot(fgSnapshot)) }
        XCTAssertTrue(gotFgInitial)
        XCTAssertEqual(fgMonitor.currentPollSchedule(), intervals.playingActive)

        let polledActively = await waitForCondition(timeoutSeconds: 2.0) {
            frontmostBridge.fetchCount >= 4
        }
        XCTAssertTrue(polledActively, "Frontmost playback must poll repeatedly at playingActive interval")
    }

    func testActivatingAndDeactivatingSpotifyAdaptsIntervalAndTriggersConfirmation() async {
        let intervals = SpotifyPlaybackMonitor.PollIntervals(
            permissionDenied: .init(intervalNanoseconds: 2_500_000_000),
            notRunning: .init(intervalNanoseconds: 2_500_000_000),
            playingActive: .init(intervalNanoseconds: 30_000_000),
            playingBackground: .init(intervalNanoseconds: 2_500_000_000),
            pausedOrStopped: .init(intervalNanoseconds: 2_500_000_000)
        )

        let bridge = MockSpotifyBridge()
        let workspaceCenter = NotificationCenter()
        let track = makeTrack()
        let initial = PlaybackSnapshot(status: .playing, track: track, position: 10.0, isSpotifyRunning: true)
        bridge.setSnapshot(initial)

        let monitor = makeAdaptiveMonitor(
            bridge: bridge,
            workspaceCenter: workspaceCenter,
            pollIntervals: intervals,
            boostDuration: 0.18,
            confirmDelayNs: 15_000_000,
            initialIsSpotifyFrontmost: { false }
        )
        let collector = EventCollector()
        let consumer = collector.start(consuming: monitor.events())
        defer {
            monitor.stop()
            consumer.cancel()
        }

        let gotInitial = await collector.waitUntil { events, _ in events.contains(.snapshot(initial)) }
        XCTAssertTrue(gotInitial)

        let inBackgroundSleep = await waitForCondition {
            monitor.activeSleepSchedule == intervals.playingBackground
        }
        XCTAssertTrue(inBackgroundSleep)

        // Switching between unrelated apps while Spotify stays in background must NOT wake or poll.
        let countBeforeUnrelated = bridge.fetchCount
        workspaceCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            userInfo: ["bundleID": "com.apple.Safari"]
        )
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(bridge.fetchCount, countBeforeUnrelated)
        XCTAssertEqual(monitor.activeSleepSchedule, intervals.playingBackground)

        // 1. Activate Spotify: switches immediately to playingActive and triggers confirmation poll.
        let afterActivate = PlaybackSnapshot(status: .playing, track: track, position: 60.0, isSpotifyRunning: true)
        bridge.setSnapshot(afterActivate)

        workspaceCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            userInfo: ["bundleID": AppleEventSpotifyBridge.spotifyBundleIdentifier]
        )

        XCTAssertEqual(monitor.currentPollSchedule(), intervals.playingActive)

        let gotActivateConfirm = await collector.waitUntil { events, _ in
            events.contains(.snapshot(afterActivate))
        }
        XCTAssertTrue(gotActivateConfirm, "Activating Spotify while playing must trigger a confirmation poll")

        let countAfterActivateConfirm = bridge.fetchCount
        let keptPollingActively = await waitForCondition(timeoutSeconds: 2.0) {
            bridge.fetchCount >= countAfterActivateConfirm + 2
        }
        XCTAssertTrue(keptPollingActively, "Activating Spotify must wake the background sleep and poll at playingActive")

        // 2. Deactivate Spotify (e.g. user scrubbed right before Cmd-Tabbing away):
        // triggers a confirmation poll, keeps boost briefly, then drops back to playingBackground.
        let scrubbedBeforeCmdTab = PlaybackSnapshot(status: .playing, track: track, position: 135.0, isSpotifyRunning: true)
        bridge.setSnapshot(scrubbedBeforeCmdTab)

        workspaceCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            userInfo: ["bundleID": "com.apple.Terminal"]
        )

        XCTAssertEqual(monitor.currentPollSchedule(), intervals.playingActive)

        let gotDeactivateConfirm = await collector.waitUntil { events, _ in
            events.contains(.snapshot(scrubbedBeforeCmdTab))
        }
        XCTAssertTrue(gotDeactivateConfirm, "Deactivating Spotify while playing must trigger a confirmation poll")

        // Wait for the boost window to expire and the poll loop to enter playingBackground sleep.
        let droppedToBackground = await waitForCondition(timeoutSeconds: 2.0) {
            monitor.currentPollSchedule() == intervals.playingBackground
                && monitor.activeSleepSchedule == intervals.playingBackground
        }
        XCTAssertTrue(droppedToBackground, "Polling must drop back to playingBackground once boost expires")

        let countInBackground = bridge.fetchCount
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(
            bridge.fetchCount,
            countInBackground,
            "After dropping back to playingBackground, monitor must stay on the slow background interval"
        )
    }

    func testDistributedNotificationAndControlCommandsBoostBackgroundPolling() async throws {
        let intervals = SpotifyPlaybackMonitor.PollIntervals(
            permissionDenied: .init(intervalNanoseconds: 2_500_000_000),
            notRunning: .init(intervalNanoseconds: 2_500_000_000),
            playingActive: .init(intervalNanoseconds: 30_000_000),
            playingBackground: .init(intervalNanoseconds: 2_500_000_000),
            pausedOrStopped: .init(intervalNanoseconds: 2_500_000_000)
        )

        let bridge = MockSpotifyBridge()
        let distCenter = NotificationCenter()
        let track = makeTrack(id: "spotify:track:boost1", name: "Track 1")
        let paused = PlaybackSnapshot(status: .paused, track: track, position: 15.0, isSpotifyRunning: true)
        bridge.setSnapshot(paused)

        let monitor = makeAdaptiveMonitor(
            bridge: bridge,
            distributedCenter: distCenter,
            pollIntervals: intervals,
            boostDuration: 0.18,
            confirmDelayNs: 15_000_000,
            initialIsSpotifyFrontmost: { false }
        )
        let collector = EventCollector()
        let consumer = collector.start(consuming: monitor.events())
        defer {
            monitor.stop()
            consumer.cancel()
        }

        let gotPaused = await collector.waitUntil { events, _ in events.contains(.snapshot(paused)) }
        XCTAssertTrue(gotPaused)
        let inPausedSleep = await waitForCondition { monitor.activeSleepSchedule == intervals.pausedOrStopped }
        XCTAssertTrue(inPausedSleep)

        // 1. Playback notification while in background wakes paused sleep into playingActive boost, then drops to background.
        let playingTrack = makeTrack(id: "spotify:track:boost2", name: "Track 2")
        let playing = PlaybackSnapshot(status: .playing, track: playingTrack, position: 1.0, isSpotifyRunning: true)
        bridge.setSnapshot(playing)

        distCenter.post(
            name: SpotifyPlaybackMonitor.playbackStateNotification,
            object: nil,
            userInfo: [
                "Player State": "Playing",
                "Track ID": playingTrack.id,
                "Name": playingTrack.name,
                "Artist": playingTrack.artist,
                "Album": playingTrack.album,
                "Duration": NSNumber(value: 200_000),
                "Playback Position": NSNumber(value: 1.0)
            ]
        )

        XCTAssertEqual(monitor.currentPollSchedule(), intervals.playingActive)
        let wokeToActive = await waitForCondition(timeoutSeconds: 2.0) {
            monitor.activeSleepSchedule == intervals.playingActive
        }
        XCTAssertTrue(wokeToActive, "Distributed notification must wake paused sleep into playingActive boost")

        let settledToBackground = await waitForCondition(timeoutSeconds: 2.0) {
            monitor.activeSleepSchedule == intervals.playingBackground
        }
        XCTAssertTrue(settledToBackground, "Boost from distributed notification must expire into playingBackground")

        // 2. Control command while playing in background re-boosts to playingActive, then drops back to playingBackground.
        try await monitor.nextTrack()
        XCTAssertEqual(monitor.currentPollSchedule(), intervals.playingActive)

        let boostedByControl = await waitForCondition(timeoutSeconds: 2.0) {
            monitor.activeSleepSchedule == intervals.playingActive
        }
        XCTAssertTrue(boostedByControl, "User control command must wake background sleep into playingActive boost")

        let returnedToBackground = await waitForCondition(timeoutSeconds: 2.0) {
            monitor.activeSleepSchedule == intervals.playingBackground
        }
        XCTAssertTrue(returnedToBackground, "Boost from control command must expire back to playingBackground")
    }

    func testDeactivatingSpotifyWhilePausedDoesNotTriggerConfirmation() async {
        let intervals = SpotifyPlaybackMonitor.PollIntervals(
            permissionDenied: .init(intervalNanoseconds: 2_500_000_000),
            notRunning: .init(intervalNanoseconds: 2_500_000_000),
            playingActive: .init(intervalNanoseconds: 30_000_000),
            playingBackground: .init(intervalNanoseconds: 2_500_000_000),
            pausedOrStopped: .init(intervalNanoseconds: 2_500_000_000)
        )

        let bridge = MockSpotifyBridge()
        let workspaceCenter = NotificationCenter()
        let paused = PlaybackSnapshot(status: .paused, track: makeTrack(), position: 22.0, isSpotifyRunning: true)
        bridge.setSnapshot(paused)

        let monitor = makeAdaptiveMonitor(
            bridge: bridge,
            workspaceCenter: workspaceCenter,
            pollIntervals: intervals,
            boostDuration: 0.18,
            confirmDelayNs: 15_000_000,
            initialIsSpotifyFrontmost: { true }
        )
        let collector = EventCollector()
        let consumer = collector.start(consuming: monitor.events())
        defer {
            monitor.stop()
            consumer.cancel()
        }

        let gotPaused = await collector.waitUntil { events, _ in events.contains(.snapshot(paused)) }
        XCTAssertTrue(gotPaused)
        let inPausedSleep = await waitForCondition { monitor.activeSleepSchedule == intervals.pausedOrStopped }
        XCTAssertTrue(inPausedSleep)

        let countBeforeDeactivate = bridge.fetchCount
        workspaceCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            userInfo: ["bundleID": "com.apple.Finder"]
        )

        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(bridge.fetchCount, countBeforeDeactivate, "Deactivating paused Spotify must not trigger confirmation polls")
        XCTAssertEqual(monitor.currentPollSchedule(), intervals.pausedOrStopped)
    }

    // MARK: - Bridge & Duration Normalization Tests

    func testNormalizeDurationAtZeroAndActivePositions() {
        // position == 0: milliseconds (>= 5_000) convert to seconds
        XCTAssertEqual(AppleEventSpotifyBridge.normalizeDuration(225_000, position: 0), 225.0, accuracy: 0.001)
        XCTAssertEqual(AppleEventSpotifyBridge.normalizeDuration(5_000, position: 0), 5.0, accuracy: 0.001)

        // position == 0: seconds (< 5_000) stay in seconds (no 0.225s bug!)
        XCTAssertEqual(AppleEventSpotifyBridge.normalizeDuration(225.0, position: 0), 225.0, accuracy: 0.001)
        XCTAssertEqual(AppleEventSpotifyBridge.normalizeDuration(4_999.0, position: 0), 4_999.0, accuracy: 0.001)

        // position > 1: normal ms and seconds fallback
        XCTAssertEqual(AppleEventSpotifyBridge.normalizeDuration(225_000, position: 40), 225.0, accuracy: 0.001)
        XCTAssertEqual(AppleEventSpotifyBridge.normalizeDuration(225.0, position: 40), 225.0, accuracy: 0.001)

        // position > 1: long podcast (>83m) already reported in seconds (>= 5_000) rescued by position sanity check
        XCTAssertEqual(AppleEventSpotifyBridge.normalizeDuration(7_200, position: 3_600), 7_200.0, accuracy: 0.001)

        // Edge cases: zero, negative, non-finite
        XCTAssertEqual(AppleEventSpotifyBridge.normalizeDuration(0, position: 0), 0)
        XCTAssertEqual(AppleEventSpotifyBridge.normalizeDuration(-100, position: 10), 0)
        XCTAssertEqual(AppleEventSpotifyBridge.normalizeDuration(.nan, position: 0), 0)
        XCTAssertEqual(AppleEventSpotifyBridge.normalizeDuration(.infinity, position: 0), 0)
    }

    func testBridgeTimestampsPositionAtRoundTripMidpoint() async throws {
        let client = MockAppleEventClient()
        client.setValue(.playbackStatus(.playing), for: .playerState)
        client.setValue(.string("spotify:track:mid"), for: .trackID)
        client.setValue(.string("Midpoint"), for: .trackName)
        client.setValue(.string("Artist"), for: .trackArtist)
        client.setValue(.string("Album"), for: .trackAlbum)
        client.setValue(.double(200), for: .trackDuration)
        client.setValue(.double(42.0), for: .playerPosition)

        let t0 = Date(timeIntervalSinceReferenceDate: 1_000)
        let clock = ScriptedClock([t0, t0.addingTimeInterval(0.08)])
        let bridge = AppleEventSpotifyBridge(client: client, runningPIDProvider: { 1 }, clock: clock.next)

        let snapshot = try await bridge.fetchSnapshot()
        XCTAssertEqual(snapshot.position, 42.0, accuracy: 0.0001)
        XCTAssertEqual(snapshot.capturedAt.timeIntervalSince(t0), 0.04, accuracy: 0.0001,
                       "Position must be timestamped at the midpoint of the Apple Event round trip")
        XCTAssertEqual(snapshot.positionUncertainty, 0.04, accuracy: 0.0001)
        XCTAssertEqual(client.queriedProperties.filter { $0 == .playerPosition }.count, 1)
    }

    func testBridgeResamplesSlowPositionReadAndKeepsTighterSample() async throws {
        let client = MockAppleEventClient()
        client.setValue(.playbackStatus(.playing), for: .playerState)
        client.setValue(.string("spotify:track:slow"), for: .trackID)
        client.setValue(.string("Slow"), for: .trackName)
        client.setValue(.string("Artist"), for: .trackArtist)
        client.setValue(.string("Album"), for: .trackAlbum)
        client.setValue(.double(200), for: .trackDuration)
        client.setValue(.double(10.0), for: .playerPosition)

        let t0 = Date(timeIntervalSinceReferenceDate: 2_000)
        // First read takes 0.5s (Spotify busy), second read 0.06s.
        let clock = ScriptedClock([
            t0, t0.addingTimeInterval(0.5),
            t0.addingTimeInterval(1.0), t0.addingTimeInterval(1.06)
        ])
        let bridge = AppleEventSpotifyBridge(client: client, runningPIDProvider: { 1 }, clock: clock.next)

        let snapshot = try await bridge.fetchSnapshot()
        XCTAssertEqual(client.queriedProperties.filter { $0 == .playerPosition }.count, 2)
        XCTAssertEqual(snapshot.capturedAt.timeIntervalSince(t0), 1.03, accuracy: 0.0001)
        XCTAssertEqual(snapshot.positionUncertainty, 0.03, accuracy: 0.0001)
    }

    func testBridgeKeepsFirstSampleWhenSlowReadRetryFails() async throws {
        let client = MockAppleEventClient()
        client.setValue(.playbackStatus(.playing), for: .playerState)
        client.setValue(.string("spotify:track:retry"), for: .trackID)
        client.setValue(.string("Retry"), for: .trackName)
        client.setValue(.string("Artist"), for: .trackArtist)
        client.setValue(.string("Album"), for: .trackAlbum)
        client.setValue(.double(200), for: .trackDuration)
        client.enqueue([.success(.double(30.0)), .failure(SpotifyBridgeError.scriptExecutionFailed("timed out"))], for: .playerPosition)

        let t0 = Date(timeIntervalSinceReferenceDate: 3_000)
        // First read takes 0.4s (slow, so it is retried); the retry times out.
        let clock = ScriptedClock([
            t0, t0.addingTimeInterval(0.4),
            t0.addingTimeInterval(0.5), t0.addingTimeInterval(2.0)
        ])
        let bridge = AppleEventSpotifyBridge(client: client, runningPIDProvider: { 1 }, clock: clock.next)

        let snapshot = try await bridge.fetchSnapshot()
        XCTAssertEqual(client.queriedProperties.filter { $0 == .playerPosition }.count, 2)
        XCTAssertEqual(snapshot.position, 30.0, accuracy: 0.0001)
        XCTAssertEqual(snapshot.capturedAt.timeIntervalSince(t0), 0.2, accuracy: 0.0001)
        XCTAssertEqual(snapshot.positionUncertainty, 0.2, accuracy: 0.0001)
    }

    func testBridgeTwoTierLightweightPollingAndNoArtwork() async throws {
        let client = MockAppleEventClient()
        client.setValue(.playbackStatus(.playing), for: .playerState)
        client.setValue(.string("spotify:track:abc"), for: .trackID)
        client.setValue(.string("First Track"), for: .trackName)
        client.setValue(.string("Artist One"), for: .trackArtist)
        client.setValue(.string("Album One"), for: .trackAlbum)
        client.setValue(.double(210_000), for: .trackDuration)
        client.setValue(.double(12.5), for: .playerPosition)

        let bridge = AppleEventSpotifyBridge(client: client, runningPIDProvider: { 12345 })

        // 1. First poll: cache miss -> full fetch (7 properties, NO artwork).
        let first = try await bridge.fetchSnapshot()
        XCTAssertEqual(first.status, .playing)
        XCTAssertEqual(first.track?.id, "spotify:track:abc")
        XCTAssertEqual(first.track?.name, "First Track")
        XCTAssertEqual(first.track?.artist, "Artist One")
        XCTAssertEqual(first.track?.album, "Album One")
        XCTAssertEqual(first.track?.duration ?? 0, 210.0, accuracy: 0.001)
        XCTAssertEqual(first.position, 12.5, accuracy: 0.001)
        XCTAssertEqual(
            client.queriedProperties,
            [.playerState, .trackID, .trackName, .trackArtist, .trackAlbum, .trackDuration, .playerPosition]
        )

        // 2. Second poll for same track ID: cache hit -> lightweight 3-property poll only!
        client.resetLog()
        client.setValue(.double(14.0), for: .playerPosition)
        let second = try await bridge.fetchSnapshot()
        XCTAssertEqual(second.track, first.track)
        XCTAssertEqual(second.position, 14.0, accuracy: 0.001)
        XCTAssertEqual(client.queriedProperties, [.playerState, .trackID, .playerPosition])

        // 3. Track ID changes -> full 7-property fetch again.
        client.resetLog()
        client.setValue(.string("spotify:track:def"), for: .trackID)
        client.setValue(.string("Second Track"), for: .trackName)
        client.setValue(.string("Artist Two"), for: .trackArtist)
        client.setValue(.string("Album Two"), for: .trackAlbum)
        client.setValue(.double(180_000), for: .trackDuration)
        client.setValue(.double(0.5), for: .playerPosition)
        let third = try await bridge.fetchSnapshot()
        XCTAssertEqual(third.track?.id, "spotify:track:def")
        XCTAssertEqual(third.track?.name, "Second Track")
        XCTAssertEqual(
            client.queriedProperties,
            [.playerState, .trackID, .trackName, .trackArtist, .trackAlbum, .trackDuration, .playerPosition]
        )

        // 4. Empty track ID must never match cached track and always fetches full metadata.
        client.resetLog()
        client.setValue(.string(""), for: .trackID)
        client.setValue(.string("Local Unindexed"), for: .trackName)
        let fourth = try await bridge.fetchSnapshot()
        XCTAssertEqual(fourth.track?.id, "")
        XCTAssertEqual(fourth.track?.name, "Local Unindexed")
        XCTAssertEqual(
            client.queriedProperties,
            [.playerState, .trackID, .trackName, .trackArtist, .trackAlbum, .trackDuration, .playerPosition]
        )

        // 5. Stopped state queries ONLY playerState (1 Apple Event).
        client.resetLog()
        client.setValue(.playbackStatus(.stopped), for: .playerState)
        let stopped = try await bridge.fetchSnapshot()
        XCTAssertEqual(stopped.status, .stopped)
        XCTAssertNil(stopped.track)
        XCTAssertEqual(client.queriedProperties, [.playerState])
    }

    func testBridgeFetchSnapshotWithLastKnownTrackHintUsesFastPath() async throws {
        let client = MockAppleEventClient()
        client.setValue(.playbackStatus(.playing), for: .playerState)
        client.setValue(.string("spotify:track:hint"), for: .trackID)
        client.setValue(.double(33.0), for: .playerPosition)

        let bridge = AppleEventSpotifyBridge(client: client, runningPIDProvider: { 999 })
        let hint = Track(
            id: "spotify:track:hint",
            name: "Hinted Track",
            artist: "Hinted Artist",
            album: "Hinted Album",
            duration: 195.0
        )

        let snapshot = try await bridge.fetchSnapshot(lastKnownTrack: hint)
        XCTAssertEqual(snapshot.track?.id, "spotify:track:hint")
        XCTAssertEqual(snapshot.track?.name, "Hinted Track")
        XCTAssertEqual(snapshot.position, 33.0, accuracy: 0.001)
        XCTAssertEqual(client.queriedProperties, [.playerState, .trackID, .playerPosition])
    }

    func testBridgeControlCommandsAndNotRunningGuard() async throws {
        let client = MockAppleEventClient()
        let running = OSAllocatedUnfairLock(initialState: false)
        let bridge = AppleEventSpotifyBridge(
            client: client,
            runningPIDProvider: { running.withLock { $0 ? 42 : nil } }
        )

        // When Spotify is not running: fetchSnapshot returns .idle, controls throw .notRunning, zero events sent.
        let idle = try await bridge.fetchSnapshot()
        XCTAssertEqual(idle, .idle)

        do {
            try await bridge.playPause()
            XCTFail("Expected .notRunning")
        } catch let err as SpotifyBridgeError {
            XCTAssertEqual(err, .notRunning)
        }
        XCTAssertTrue(client.sentCommands.isEmpty)
        XCTAssertTrue(client.queriedProperties.isEmpty)

        // When Spotify is running: commands dispatch cleanly.
        running.withLock { $0 = true }
        try await bridge.playPause()
        try await bridge.nextTrack()
        try await bridge.previousTrack()
        XCTAssertEqual(client.sentCommands, [.playPause, .nextTrack, .previousTrack])
    }

    func testOSStatusErrorMapping() {
        XCTAssertEqual(
            AppleEventSpotifyBridge.mapOSStatus(OSStatus(errAEEventNotPermitted)),
            .automationPermissionDenied
        )
        XCTAssertEqual(
            AppleEventSpotifyBridge.mapOSStatus(OSStatus(procNotFound)),
            .notRunning
        )
        XCTAssertEqual(
            AppleEventSpotifyBridge.mapOSStatus(OSStatus(connectionInvalid)),
            .notRunning
        )
        if case let .scriptExecutionFailed(msg) = AppleEventSpotifyBridge.mapOSStatus(OSStatus(errAETimeout)) {
            XCTAssertTrue(msg.contains("-1712"))
        } else {
            XCTFail("Expected scriptExecutionFailed for errAETimeout")
        }
    }

    func testPlaybackSnapshotSanitizesNonFinitePosition() {
        let nanSnap = PlaybackSnapshot(status: .playing, track: makeTrack(), position: .nan)
        XCTAssertEqual(nanSnap.position, 0)

        let negSnap = PlaybackSnapshot(status: .playing, track: makeTrack(), position: -5)
        XCTAssertEqual(negSnap.position, 0)
    }

    func testAllSpotifyAppleScriptsCompileCleanly() throws {
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: "/Applications/Spotify.app"),
            "Spotify not installed"
        )

        XCTAssertFalse(AppleEventSpotifyBridge.allScriptSources.isEmpty)
        for source in AppleEventSpotifyBridge.allScriptSources {
            XCTAssertTrue(
                source.contains("with timeout of 2 seconds"),
                "Every Spotify AppleScript must enforce an explicit timeout: \(source)"
            )
            XCTAssertFalse(
                source.localizedCaseInsensitiveContains("artwork url"),
                "Spotify AppleScript must not fetch unused artwork url: \(source)"
            )

            let script = NSAppleScript(source: source)
            XCTAssertNotNil(script)
            var compileError: NSDictionary?
            let compiled = script?.compileAndReturnError(&compileError) ?? false
            XCTAssertTrue(compiled, "AppleScript failed to compile: \(String(describing: compileError))")
        }
    }

    // MARK: - Helper

    private func waitForCondition(
        timeoutSeconds: Double = 2.0,
        _ condition: @escaping @Sendable () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }
}


/// Returns pre-scripted timestamps in order, then keeps returning the last one.
private final class ScriptedClock: Sendable {
    private let state: OSAllocatedUnfairLock<[Date]>

    init(_ dates: [Date]) {
        state = OSAllocatedUnfairLock(initialState: dates)
    }

    var next: @Sendable () -> Date {
        { [state] in
            state.withLock { dates in
                dates.count > 1 ? dates.removeFirst() : dates[0]
            }
        }
    }
}
