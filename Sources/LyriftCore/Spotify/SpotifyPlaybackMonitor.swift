import AppKit
import Foundation

public enum PlaybackMonitorEvent: Equatable, Sendable {
    case snapshot(PlaybackSnapshot)
    case permissionDenied
    case permissionRestored
    case bridgeError(String?)
}

/// Hybrid Spotify playback monitor:
/// 1. Reacts instantaneously to `com.spotify.client.PlaybackStateChanged` via `DistributedNotificationCenter`.
///    The observer is registered with `.deliverImmediately`: AppKit suspends distributed notification
///    delivery while an app is inactive, and a menu bar app is almost never active, so the default
///    (coalescing) registration would only deliver a stale notification once the user opens the menu.
/// 2. Tracks Spotify launch, termination, and foreground activation via `NSWorkspace`.
/// 3. Periodically performs adaptive low-power drift / seek correction via `SpotifyBridgeProtocol`
///    using coalesced `ContinuousClock` sleeps.
public final class SpotifyPlaybackMonitor: @unchecked Sendable {
    public static let playbackStateNotification = Notification.Name("com.spotify.client.PlaybackStateChanged")

    /// Measured positions that differ from the interpolated estimate by at least this much (plus the
    /// measurement's own round-trip uncertainty) are emitted as a fresh snapshot.
    public static let driftResyncThreshold: TimeInterval = 0.12

    struct PollSchedule: Equatable, Sendable {
        let intervalNanoseconds: UInt64
        let toleranceNanoseconds: UInt64

        init(intervalNanoseconds: UInt64, toleranceNanoseconds: UInt64 = 0) {
            self.intervalNanoseconds = intervalNanoseconds
            self.toleranceNanoseconds = toleranceNanoseconds
        }
    }

    struct PollIntervals: Equatable, Sendable {
        let permissionDenied: PollSchedule
        let notRunning: PollSchedule
        let playingActive: PollSchedule
        let playingBackground: PollSchedule
        let pausedOrStopped: PollSchedule

        static let `default` = PollIntervals(
            permissionDenied: PollSchedule(
                intervalNanoseconds: 30_000_000_000,   // 30s idle sleep while waiting for manual permission retry
                toleranceNanoseconds: 2_000_000_000    // 2000ms coalescing tolerance
            ),
            notRunning: PollSchedule(
                intervalNanoseconds: 15_000_000_000,   // 15s when Spotify is closed (didLaunch wakes immediately)
                toleranceNanoseconds: 1_500_000_000    // 1500ms coalescing tolerance
            ),
            playingActive: PollSchedule(
                intervalNanoseconds: 1_500_000_000,    // 1.5s snappy seek/drift check while frontmost or boosted
                toleranceNanoseconds: 150_000_000      // 150ms coalescing tolerance
            ),
            playingBackground: PollSchedule(
                intervalNanoseconds: 3_000_000_000,    // 3s drift/seek check while Spotify is in background
                toleranceNanoseconds: 300_000_000      // 300ms coalescing tolerance
            ),
            pausedOrStopped: PollSchedule(
                intervalNanoseconds: 10_000_000_000,   // 10s when paused/stopped (DistributedNotification wakes on play)
                toleranceNanoseconds: 1_000_000_000    // 1000ms coalescing tolerance
            )
        )
    }

    private enum SleepOutcome {
        case elapsed
        case rescheduled
        case cancelled
    }

    private struct MutableState {
        var sessionID: UInt64 = 0
        var distributedObserver: NSObjectProtocol?
        var launchObserver: NSObjectProtocol?
        var terminateObserver: NSObjectProtocol?
        var activateObserver: NSObjectProtocol?
        var syncTask: Task<Void, Never>?
        var activeSleepTask: Task<Void, Never>?
        var activeSleepID: UInt64 = 0
        var activeSleepSchedule: PollSchedule?
        var activeSleepRescheduled: Bool = false
        var pendingConfirmTask: Task<Void, Never>?
        var inFlightPollTask: Task<Void, Never>?
        var inFlightPollID: UInt64 = 0
        var inFlightPollGeneration: UInt64 = 0
        var inFlightPollForceEmit: Bool = false
        var continuation: AsyncStream<PlaybackMonitorEvent>.Continuation?

        var latestSnapshot: PlaybackSnapshot = .idle
        var isPermissionDenied: Bool = false
        var lastEmittedError: String?
        var stateGeneration: UInt64 = 0

        var isSpotifyFrontmost: Bool = false
        var boostUntil: Date?
    }

    private struct StopResources {
        let syncTask: Task<Void, Never>?
        let activeSleepTask: Task<Void, Never>?
        let pendingConfirmTask: Task<Void, Never>?
        let inFlightPollTask: Task<Void, Never>?
        let distributedObserver: NSObjectProtocol?
        let launchObserver: NSObjectProtocol?
        let terminateObserver: NSObjectProtocol?
        let activateObserver: NSObjectProtocol?
        let continuation: AsyncStream<PlaybackMonitorEvent>.Continuation?
    }

    private let bridge: any SpotifyBridgeProtocol
    private let distributedCenter: NotificationCenter
    private let workspaceCenter: NotificationCenter
    private let pollIntervals: PollIntervals
    private let boostDuration: TimeInterval
    private let quickConfirmDelayNanoseconds: UInt64
    private let notificationConfirmDelayNanoseconds: UInt64
    private let launchConfirmDelayNanoseconds: UInt64
    private let workspaceSpotifyMatcher: @Sendable (Notification) -> Bool
    private let initialIsSpotifyFrontmost: @Sendable () -> Bool
    private let nowProvider: @Sendable () -> Date

    private let lock = NSLock()
    private var state = MutableState()

    public convenience init(bridge: any SpotifyBridgeProtocol = AppleScriptSpotifyBridge()) {
        self.init(
            bridge: bridge,
            distributedCenter: DistributedNotificationCenter.default(),
            workspaceCenter: NSWorkspace.shared.notificationCenter,
            pollIntervals: .default,
            boostDuration: 6.0,
            quickConfirmDelayNanoseconds: 180_000_000,
            notificationConfirmDelayNanoseconds: 200_000_000,
            launchConfirmDelayNanoseconds: 600_000_000,
            workspaceSpotifyMatcher: Self.isSpotifyWorkspaceNotification,
            initialIsSpotifyFrontmost: Self.defaultIsSpotifyFrontmost
        )
    }

    init(
        bridge: any SpotifyBridgeProtocol,
        distributedCenter: NotificationCenter,
        workspaceCenter: NotificationCenter,
        pollIntervals: PollIntervals = .default,
        boostDuration: TimeInterval = 6.0,
        quickConfirmDelayNanoseconds: UInt64 = 180_000_000,
        notificationConfirmDelayNanoseconds: UInt64 = 200_000_000,
        launchConfirmDelayNanoseconds: UInt64 = 600_000_000,
        workspaceSpotifyMatcher: @escaping @Sendable (Notification) -> Bool = SpotifyPlaybackMonitor.isSpotifyWorkspaceNotification,
        initialIsSpotifyFrontmost: @escaping @Sendable () -> Bool = SpotifyPlaybackMonitor.defaultIsSpotifyFrontmost,
        nowProvider: @escaping @Sendable () -> Date = PlaybackClock.now
    ) {
        self.bridge = bridge
        self.distributedCenter = distributedCenter
        self.workspaceCenter = workspaceCenter
        self.pollIntervals = pollIntervals
        self.boostDuration = boostDuration
        self.quickConfirmDelayNanoseconds = quickConfirmDelayNanoseconds
        self.notificationConfirmDelayNanoseconds = notificationConfirmDelayNanoseconds
        self.launchConfirmDelayNanoseconds = launchConfirmDelayNanoseconds
        self.workspaceSpotifyMatcher = workspaceSpotifyMatcher
        self.initialIsSpotifyFrontmost = initialIsSpotifyFrontmost
        self.nowProvider = nowProvider
    }

    deinit {
        stop()
    }

    public func events() -> AsyncStream<PlaybackMonitorEvent> {
        AsyncStream { continuation in
            let sessionID = self.start(continuation: continuation)
            continuation.onTermination = { [weak self] _ in
                self?.stop(ifSession: sessionID)
            }
        }
    }

    /// Forces an immediate resync with Spotify (e.g., after the user grants Automation permission).
    public func refreshNow() {
        Task { [weak self] in
            await self?.pollBridge(forceEmit: true)
        }
    }

    public func playPause() async throws {
        try await performControlCommand { try await bridge.playPause() }
    }

    public func nextTrack() async throws {
        try await performControlCommand { try await bridge.nextTrack() }
    }

    public func previousTrack() async throws {
        try await performControlCommand { try await bridge.previousTrack() }
    }

    private func performControlCommand(_ operation: () async throws -> Void) async throws {
        do {
            try await operation()

            let now = nowProvider()
            let (cont, eventsToEmit, sleepToCancel) = lock.withLock { () -> (
                AsyncStream<PlaybackMonitorEvent>.Continuation?,
                [PlaybackMonitorEvent],
                Task<Void, Never>?
            ) in
                var toEmit: [PlaybackMonitorEvent] = []
                if state.isPermissionDenied {
                    state.isPermissionDenied = false
                    state.lastEmittedError = nil
                    toEmit.append(.permissionRestored)
                } else if state.lastEmittedError != nil {
                    state.lastEmittedError = nil
                    toEmit.append(.bridgeError(nil))
                }
                extendBoostLocked(at: now)
                let sleepTask = wakePollLoopIfScheduleChangedLocked(now: now)
                return (state.continuation, toEmit, sleepTask)
            }
            sleepToCancel?.cancel()
            for event in eventsToEmit {
                cont?.yield(event)
            }

            scheduleQuickConfirmation()
        } catch SpotifyBridgeError.automationPermissionDenied {
            let now = nowProvider()
            let (cont, sleepToCancel) = lock.withLock { () -> (
                AsyncStream<PlaybackMonitorEvent>.Continuation?,
                Task<Void, Never>?
            ) in
                state.isPermissionDenied = true
                state.lastEmittedError = nil
                let sleepTask = wakePollLoopIfScheduleChangedLocked(now: now)
                return (state.continuation, sleepTask)
            }
            sleepToCancel?.cancel()
            cont?.yield(.permissionDenied)
            throw SpotifyBridgeError.automationPermissionDenied
        } catch {
            let message = error.localizedDescription
            let cont = lock.withLock { () -> AsyncStream<PlaybackMonitorEvent>.Continuation? in
                state.lastEmittedError = message
                return state.continuation
            }
            cont?.yield(.bridgeError(message))
            throw error
        }
    }

    @discardableResult
    private func start(continuation: AsyncStream<PlaybackMonitorEvent>.Continuation) -> UInt64 {
        stop(ifSession: nil)

        let initialFrontmost = initialIsSpotifyFrontmost()

        let mySession: UInt64 = lock.withLock {
            state.sessionID &+= 1
            state.continuation = continuation
            state.latestSnapshot = .idle
            state.isPermissionDenied = false
            state.lastEmittedError = nil
            state.stateGeneration &+= 1
            state.isSpotifyFrontmost = initialFrontmost
            state.boostUntil = nil
            return state.sessionID
        }

        let distObs = Self.addPlaybackStateObserver(to: distributedCenter) { [weak self] notification in
            self?.handleDistributedNotification(notification)
        }

        let launchObs = workspaceCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let self, self.workspaceSpotifyMatcher(notification) else { return }
            self.scheduleQuickConfirmation(delayNanoseconds: self.launchConfirmDelayNanoseconds)
        }

        let terminateObs = workspaceCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let self, self.workspaceSpotifyMatcher(notification) else { return }
            self.handleSpotifyTerminated()
        }

        let activateObs = workspaceCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            self?.handleApplicationActivated(notification)
        }

        let sync = Task { [weak self] in
            guard let self else { return }
            await self.pollBridge(forceEmit: true)

            while !Task.isCancelled {
                let outcome = await self.sleepForNextPoll(session: mySession)
                switch outcome {
                case .elapsed:
                    if Task.isCancelled { break }
                    await self.pollBridge(forceEmit: false)
                case .rescheduled:
                    continue
                case .cancelled:
                    return
                }
            }
        }

        let installed: Bool = lock.withLock {
            guard state.sessionID == mySession else {
                return false
            }
            state.distributedObserver = distObs
            state.launchObserver = launchObs
            state.terminateObserver = terminateObs
            state.activateObserver = activateObs
            state.syncTask = sync
            return true
        }

        if !installed {
            sync.cancel()
            distributedCenter.removeObserver(distObs)
            workspaceCenter.removeObserver(launchObs)
            workspaceCenter.removeObserver(terminateObs)
            workspaceCenter.removeObserver(activateObs)
        }

        return mySession
    }

    public func stop() {
        stop(ifSession: nil)
    }

    private func stop(ifSession expectedSession: UInt64?) {
        let resources: StopResources? = lock.withLock {
            if let expectedSession, state.sessionID != expectedSession {
                return nil
            }
            state.sessionID &+= 1
            let captured = StopResources(
                syncTask: state.syncTask,
                activeSleepTask: state.activeSleepTask,
                pendingConfirmTask: state.pendingConfirmTask,
                inFlightPollTask: state.inFlightPollTask,
                distributedObserver: state.distributedObserver,
                launchObserver: state.launchObserver,
                terminateObserver: state.terminateObserver,
                activateObserver: state.activateObserver,
                continuation: state.continuation
            )
            state.syncTask = nil
            state.activeSleepTask = nil
            state.activeSleepSchedule = nil
            state.activeSleepRescheduled = false
            state.pendingConfirmTask = nil
            state.inFlightPollTask = nil
            state.inFlightPollForceEmit = false
            state.distributedObserver = nil
            state.launchObserver = nil
            state.terminateObserver = nil
            state.activateObserver = nil
            state.continuation = nil
            state.isSpotifyFrontmost = false
            state.boostUntil = nil
            return captured
        }

        guard let resources else { return }

        resources.syncTask?.cancel()
        resources.activeSleepTask?.cancel()
        resources.pendingConfirmTask?.cancel()
        resources.inFlightPollTask?.cancel()

        if let observer = resources.distributedObserver {
            distributedCenter.removeObserver(observer)
        }
        if let observer = resources.launchObserver {
            workspaceCenter.removeObserver(observer)
        }
        if let observer = resources.terminateObserver {
            workspaceCenter.removeObserver(observer)
        }
        if let observer = resources.activateObserver {
            workspaceCenter.removeObserver(observer)
        }

        resources.continuation?.finish()
    }

    private func handleSpotifyTerminated() {
        let now = nowProvider()
        let (cont, eventsToEmit, oldConfirm, sleepToCancel) = lock.withLock { () -> (
            AsyncStream<PlaybackMonitorEvent>.Continuation?,
            [PlaybackMonitorEvent],
            Task<Void, Never>?,
            Task<Void, Never>?
        ) in
            guard state.continuation != nil else { return (nil, [], nil, nil) }

            state.stateGeneration &+= 1
            let confirmTask = state.pendingConfirmTask
            state.pendingConfirmTask = nil
            state.isSpotifyFrontmost = false
            state.boostUntil = nil

            var toEmit: [PlaybackMonitorEvent] = []
            if state.lastEmittedError != nil {
                state.lastEmittedError = nil
                toEmit.append(.bridgeError(nil))
            }
            state.latestSnapshot = .idle
            toEmit.append(.snapshot(.idle))
            let sleepTask = wakePollLoopIfScheduleChangedLocked(now: now)
            return (state.continuation, toEmit, confirmTask, sleepTask)
        }

        oldConfirm?.cancel()
        sleepToCancel?.cancel()
        for event in eventsToEmit {
            cont?.yield(event)
        }
    }

    private func handleApplicationActivated(_ notification: Notification) {
        let isNowSpotify = workspaceSpotifyMatcher(notification)
        let now = nowProvider()

        let (shouldConfirm, sleepToCancel) = lock.withLock { () -> (Bool, Task<Void, Never>?) in
            guard state.continuation != nil else {
                return (false, nil)
            }

            let wasFrontmost = state.isSpotifyFrontmost
            guard wasFrontmost != isNowSpotify else {
                return (false, nil)
            }

            state.isSpotifyFrontmost = isNowSpotify
            let isPlaying = state.latestSnapshot.isSpotifyRunning && state.latestSnapshot.status == .playing

            if isNowSpotify {
                // Background -> Frontmost: start boost window; if playing, confirm promptly
                // and wake any long background sleep to switch immediately to playingActive.
                extendBoostLocked(at: now)
                let sleepTask = wakePollLoopIfScheduleChangedLocked(now: now)
                return (isPlaying && !state.isPermissionDenied, sleepTask)
            } else {
                // Frontmost -> Background: if playing, briefly boost + confirm position once
                // so a scrub right before Cmd-Tabbing away is caught immediately.
                if isPlaying {
                    extendBoostLocked(at: now)
                }
                let sleepTask = wakePollLoopIfScheduleChangedLocked(now: now)
                return (isPlaying && !state.isPermissionDenied, sleepTask)
            }
        }

        sleepToCancel?.cancel()
        if shouldConfirm {
            scheduleQuickConfirmation()
        }
    }

    private func handleDistributedNotification(_ notification: Notification) {
        guard let userInfo = notification.userInfo else { return }

        let now = nowProvider()
        let stateRaw = (userInfo["Player State"] as? String ?? "").lowercased()
        let status: PlaybackStatus
        switch stateRaw {
        case "playing": status = .playing
        case "paused": status = .paused
        default: status = .stopped
        }

        let trackID = (userInfo["Track ID"] as? String) ?? ""
        let name = (userInfo["Name"] as? String) ?? ""
        let artist = (userInfo["Artist"] as? String) ?? ""
        let album = (userInfo["Album"] as? String) ?? ""
        let rawDuration = (userInfo["Duration"] as? NSNumber)?.doubleValue ?? 0
        let positionNumber = userInfo["Playback Position"] as? NSNumber

        let (cont, snapshot, shouldConfirm, sleepToCancel) = lock.withLock { () -> (
            AsyncStream<PlaybackMonitorEvent>.Continuation?,
            PlaybackSnapshot,
            Bool,
            Task<Void, Never>?
        ) in
            guard state.continuation != nil else {
                return (nil, .idle, false, nil)
            }

            state.stateGeneration &+= 1

            if status == .stopped || (name.isEmpty && trackID.isEmpty) {
                let stopped = PlaybackSnapshot(
                    status: .stopped,
                    track: nil,
                    position: 0,
                    capturedAt: now,
                    isSpotifyRunning: true
                )
                state.latestSnapshot = stopped
                let sleepTask = wakePollLoopIfScheduleChangedLocked(now: now)
                return (state.continuation, stopped, false, sleepTask)
            }

            let previous = state.latestSnapshot
            let position: TimeInterval
            if let pos = positionNumber?.doubleValue, pos.isFinite {
                position = max(0, pos)
            } else if !trackID.isEmpty && previous.track?.id == trackID {
                position = previous.interpolatedPosition(at: now)
            } else {
                position = 0
            }

            let durationSeconds = AppleScriptSpotifyBridge.normalizeDuration(rawDuration, position: position)
            let track = Track(
                id: trackID,
                name: name,
                artist: artist,
                album: album,
                duration: durationSeconds
            )

            let updated = PlaybackSnapshot(
                status: status,
                track: track,
                position: position,
                capturedAt: now,
                isSpotifyRunning: true
            )
            state.latestSnapshot = updated
            extendBoostLocked(at: now)
            let sleepTask = wakePollLoopIfScheduleChangedLocked(now: now)
            return (state.continuation, updated, true, sleepTask)
        }

        sleepToCancel?.cancel()
        guard let cont else { return }
        cont.yield(.snapshot(snapshot))

        if shouldConfirm {
            // Confirm exact playback position shortly after a notification event.
            scheduleQuickConfirmation(delayNanoseconds: notificationConfirmDelayNanoseconds)
        }
    }

    private func scheduleQuickConfirmation(delayNanoseconds: UInt64? = nil) {
        let delay = delayNanoseconds ?? quickConfirmDelayNanoseconds
        let session: UInt64? = lock.withLock {
            guard state.continuation != nil else { return nil }
            return state.sessionID
        }
        guard let session else { return }

        let newTask = Task { [weak self] in
            if delay > 0 {
                try? await ContinuousClock().sleep(
                    for: .nanoseconds(delay),
                    tolerance: .nanoseconds(0)
                )
            }
            guard !Task.isCancelled else { return }
            await self?.pollBridge(forceEmit: false)
        }

        let taskToCancel: Task<Void, Never>? = lock.withLock {
            guard state.sessionID == session, state.continuation != nil else {
                return newTask
            }
            let old = state.pendingConfirmTask
            state.pendingConfirmTask = newTask
            return old
        }
        taskToCancel?.cancel()
    }

    private func pollBridge(forceEmit: Bool) async {
        while !Task.isCancelled {
            enum PollAction {
                case skip
                case joinExisting(Task<Void, Never>)
                case waitThenRetry(Task<Void, Never>)
                case runNew(Task<Void, Never>)
            }

            let action: PollAction = lock.withLock {
                guard state.continuation != nil else {
                    return .skip
                }
                // If user denied Automation permission, avoid repeated background polling until manual refresh.
                if state.isPermissionDenied && !forceEmit {
                    return .skip
                }

                if let existing = state.inFlightPollTask {
                    if state.inFlightPollGeneration == state.stateGeneration {
                        if forceEmit {
                            state.inFlightPollForceEmit = true
                        }
                        return .joinExisting(existing)
                    } else {
                        // In-flight poll predates a newer notification/termination and will discard its result.
                        // Wait for it to finish so we do not pile up overlapping bridge calls, then poll cleanly.
                        return .waitThenRetry(existing)
                    }
                }

                let startSession = state.sessionID
                let startGen = state.stateGeneration
                state.inFlightPollID &+= 1
                let pollID = state.inFlightPollID
                state.inFlightPollGeneration = startGen
                state.inFlightPollForceEmit = forceEmit

                let task = Task<Void, Never> { [weak self] in
                    guard let self else { return }
                    await self.executeSinglePoll(
                        pollID: pollID,
                        startSession: startSession,
                        startGen: startGen
                    )
                }
                state.inFlightPollTask = task
                return .runNew(task)
            }

            switch action {
            case .skip:
                return
            case .joinExisting(let task), .runNew(let task):
                await task.value
                return
            case .waitThenRetry(let task):
                await task.value
                continue
            }
        }
    }

    private func executeSinglePoll(
        pollID: UInt64,
        startSession: UInt64,
        startGen: UInt64
    ) async {
        defer {
            lock.withLock {
                if state.inFlightPollID == pollID {
                    state.inFlightPollTask = nil
                    state.inFlightPollForceEmit = false
                }
            }
        }

        guard !Task.isCancelled else { return }

        guard bridge.isSpotifyRunning() else {
            let now = nowProvider()
            let (cont, eventsToEmit, sleepToCancel) = lock.withLock { () -> (
                AsyncStream<PlaybackMonitorEvent>.Continuation?,
                [PlaybackMonitorEvent],
                Task<Void, Never>?
            ) in
                guard state.sessionID == startSession, state.stateGeneration == startGen else {
                    return (nil, [], nil)
                }
                var toEmit: [PlaybackMonitorEvent] = []
                if state.lastEmittedError != nil {
                    state.lastEmittedError = nil
                    toEmit.append(.bridgeError(nil))
                }
                if state.inFlightPollForceEmit || state.latestSnapshot.isSpotifyRunning {
                    state.latestSnapshot = .idle
                    state.isSpotifyFrontmost = false
                    state.boostUntil = nil
                    toEmit.append(.snapshot(.idle))
                }
                let sleepTask = wakePollLoopIfScheduleChangedLocked(now: now)
                return (state.continuation, toEmit, sleepTask)
            }
            sleepToCancel?.cancel()
            for event in eventsToEmit {
                cont?.yield(event)
            }
            return
        }

        do {
            let measured = try await bridge.fetchSnapshot()
            guard !Task.isCancelled else { return }

            let now = nowProvider()
            let (cont, eventsToEmit, sleepToCancel) = lock.withLock { () -> (
                AsyncStream<PlaybackMonitorEvent>.Continuation?,
                [PlaybackMonitorEvent],
                Task<Void, Never>?
            ) in
                guard state.sessionID == startSession else {
                    return (nil, [], nil)
                }

                var toEmit: [PlaybackMonitorEvent] = []
                if state.isPermissionDenied {
                    state.isPermissionDenied = false
                    state.lastEmittedError = nil
                    toEmit.append(.permissionRestored)
                } else if state.lastEmittedError != nil {
                    state.lastEmittedError = nil
                    toEmit.append(.bridgeError(nil))
                }

                // Discard stale poll snapshot if a newer notification or termination occurred while polling.
                guard state.stateGeneration == startGen else {
                    let sleepTask = wakePollLoopIfScheduleChangedLocked(now: now)
                    return (state.continuation, toEmit, sleepTask)
                }

                let previous = state.latestSnapshot
                let trackChanged = previous.track?.id != measured.track?.id
                    || previous.track?.name != measured.track?.name
                    || previous.track?.artist != measured.track?.artist
                    || abs((previous.track?.duration ?? 0) - (measured.track?.duration ?? 0)) > 1.0
                let statusChanged = previous.status != measured.status
                    || previous.isSpotifyRunning != measured.isSpotifyRunning
                let estimatedNow = previous.interpolatedPosition(at: measured.capturedAt)
                let drifted = LyricsSyncEngine.shouldResync(
                    estimatedPosition: estimatedNow,
                    measuredPosition: measured.position,
                    threshold: Self.driftResyncThreshold + measured.positionUncertainty
                )

                if state.inFlightPollForceEmit || trackChanged || statusChanged || drifted {
                    state.latestSnapshot = measured
                    if !measured.isSpotifyRunning {
                        state.isSpotifyFrontmost = false
                        state.boostUntil = nil
                    }
                    toEmit.append(.snapshot(measured))
                }

                let sleepTask = wakePollLoopIfScheduleChangedLocked(now: now)
                return (state.continuation, toEmit, sleepTask)
            }

            sleepToCancel?.cancel()
            for event in eventsToEmit {
                cont?.yield(event)
            }
        } catch SpotifyBridgeError.automationPermissionDenied {
            let now = nowProvider()
            let (cont, shouldEmit, sleepToCancel) = lock.withLock { () -> (
                AsyncStream<PlaybackMonitorEvent>.Continuation?,
                Bool,
                Task<Void, Never>?
            ) in
                guard state.sessionID == startSession else {
                    return (nil, false, nil)
                }
                let alreadyDenied = state.isPermissionDenied
                state.isPermissionDenied = true
                state.lastEmittedError = nil
                let sleepTask = wakePollLoopIfScheduleChangedLocked(now: now)
                return (state.continuation, !alreadyDenied || state.inFlightPollForceEmit, sleepTask)
            }
            sleepToCancel?.cancel()
            if shouldEmit {
                cont?.yield(.permissionDenied)
            }
        } catch SpotifyBridgeError.notRunning {
            let now = nowProvider()
            let (cont, eventsToEmit, sleepToCancel) = lock.withLock { () -> (
                AsyncStream<PlaybackMonitorEvent>.Continuation?,
                [PlaybackMonitorEvent],
                Task<Void, Never>?
            ) in
                guard state.sessionID == startSession, state.stateGeneration == startGen else {
                    return (nil, [], nil)
                }
                var toEmit: [PlaybackMonitorEvent] = []
                if state.lastEmittedError != nil {
                    state.lastEmittedError = nil
                    toEmit.append(.bridgeError(nil))
                }
                if state.inFlightPollForceEmit || state.latestSnapshot.isSpotifyRunning {
                    state.latestSnapshot = .idle
                    state.isSpotifyFrontmost = false
                    state.boostUntil = nil
                    toEmit.append(.snapshot(.idle))
                }
                let sleepTask = wakePollLoopIfScheduleChangedLocked(now: now)
                return (state.continuation, toEmit, sleepTask)
            }
            sleepToCancel?.cancel()
            for event in eventsToEmit {
                cont?.yield(event)
            }
        } catch {
            let message = error.localizedDescription
            let (cont, shouldEmit) = lock.withLock { () -> (AsyncStream<PlaybackMonitorEvent>.Continuation?, Bool) in
                guard state.sessionID == startSession, state.stateGeneration == startGen else {
                    return (nil, false)
                }
                let changed = state.lastEmittedError != message
                state.lastEmittedError = message
                return (state.continuation, changed || state.inFlightPollForceEmit)
            }
            if shouldEmit {
                cont?.yield(.bridgeError(message))
            }
        }
    }

    private func sleepForNextPoll(session: UInt64) async -> SleepOutcome {
        let now = nowProvider()
        let sleepSetup: (id: UInt64, task: Task<Void, Never>)? = lock.withLock {
            guard !Task.isCancelled, state.sessionID == session, state.continuation != nil else {
                return nil
            }
            let schedule = currentPollScheduleLocked(now: now)
            state.activeSleepID &+= 1
            let sleepID = state.activeSleepID
            state.activeSleepSchedule = schedule
            state.activeSleepRescheduled = false

            let sleepTask = Task<Void, Never> {
                try? await ContinuousClock().sleep(
                    for: .nanoseconds(schedule.intervalNanoseconds),
                    tolerance: .nanoseconds(schedule.toleranceNanoseconds)
                )
            }
            state.activeSleepTask = sleepTask
            return (sleepID, sleepTask)
        }

        guard let (sleepID, sleepTask) = sleepSetup else {
            return .cancelled
        }

        await withTaskCancellationHandler {
            await sleepTask.value
        } onCancel: {
            sleepTask.cancel()
        }

        return lock.withLock {
            let wasRescheduled = (state.activeSleepID == sleepID) && state.activeSleepRescheduled
            if state.activeSleepID == sleepID {
                state.activeSleepTask = nil
                state.activeSleepSchedule = nil
                state.activeSleepRescheduled = false
            }
            if Task.isCancelled || state.sessionID != session || state.continuation == nil {
                return .cancelled
            }
            return wasRescheduled ? .rescheduled : .elapsed
        }
    }

    private func extendBoostLocked(at now: Date) {
        guard boostDuration > 0 else { return }
        let target = now.addingTimeInterval(boostDuration)
        if let existing = state.boostUntil, existing >= target {
            return
        }
        state.boostUntil = target
    }

    private func wakePollLoopIfScheduleChangedLocked(now: Date) -> Task<Void, Never>? {
        guard let activeSchedule = state.activeSleepSchedule,
              let sleepTask = state.activeSleepTask else {
            return nil
        }
        let desiredSchedule = currentPollScheduleLocked(now: now)
        guard desiredSchedule != activeSchedule else {
            return nil
        }
        state.activeSleepRescheduled = true
        state.activeSleepTask = nil
        state.activeSleepSchedule = nil
        return sleepTask
    }

    func currentPollSchedule(at date: Date? = nil) -> PollSchedule {
        let now = date ?? nowProvider()
        return lock.withLock { currentPollScheduleLocked(now: now) }
    }

    var activeSleepSchedule: PollSchedule? {
        lock.withLock { state.activeSleepSchedule }
    }

    private func currentPollScheduleLocked(now: Date) -> PollSchedule {
        if state.isPermissionDenied {
            return pollIntervals.permissionDenied
        }
        if !state.latestSnapshot.isSpotifyRunning {
            return pollIntervals.notRunning
        }
        if state.latestSnapshot.status == .playing {
            let isBoosted = state.boostUntil.map { now < $0 } ?? false
            if state.isSpotifyFrontmost || isBoosted {
                return pollIntervals.playingActive
            }
            return pollIntervals.playingBackground
        }
        return pollIntervals.pausedOrStopped
    }

    /// Registers for Spotify's playback notification. A real `DistributedNotificationCenter` gets a
    /// `.deliverImmediately` registration (see the type documentation); test centers use the block API.
    private static func addPlaybackStateObserver(
        to center: NotificationCenter,
        handler: @escaping @Sendable (Notification) -> Void
    ) -> NSObjectProtocol {
        guard let distributed = center as? DistributedNotificationCenter else {
            return center.addObserver(forName: playbackStateNotification, object: nil, queue: nil, using: handler)
        }
        let trampoline = NotificationTrampoline(handler: handler)
        distributed.addObserver(
            trampoline,
            selector: #selector(NotificationTrampoline.receive(_:)),
            name: playbackStateNotification,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        return trampoline
    }

    private static func defaultIsSpotifyFrontmost() -> Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == AppleScriptSpotifyBridge.spotifyBundleIdentifier
    }

    private static func isSpotifyWorkspaceNotification(_ notification: Notification) -> Bool {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return false
        }
        return app.bundleIdentifier == AppleScriptSpotifyBridge.spotifyBundleIdentifier
    }
}

/// Selector target for `DistributedNotificationCenter`, whose suspension-behavior API has no block variant.
private final class NotificationTrampoline: NSObject, Sendable {
    private let handler: @Sendable (Notification) -> Void

    init(handler: @escaping @Sendable (Notification) -> Void) {
        self.handler = handler
    }

    @objc func receive(_ notification: Notification) {
        handler(notification)
    }
}
