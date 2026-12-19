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
/// 2. Tracks Spotify launch, termination, foreground activation, and system/display wake via `NSWorkspace`.
/// 3. Periodically performs adaptive low-power drift / seek correction via `SpotifyBridgeProtocol`
///    using coalesced `ContinuousClock` sleeps, and silently probes Automation permission recovery
///    without triggering TCC prompts.
public final class SpotifyPlaybackMonitor: @unchecked Sendable {
    public static let playbackStateNotification = Notification.Name("com.spotify.client.PlaybackStateChanged")

    /// Measured positions that differ from the interpolated estimate by at least this much (plus the
    /// measurement's own round-trip uncertainty) are emitted as a fresh snapshot.
    ///
    /// Kept small on purpose: right after a track change, seek or resume, Spotify reports a stalled
    /// position for about half a second and then catches up, so an anchor taken in that window is
    /// tens of milliseconds off. Measured on device, such an anchor left lyrics ~40ms late for a whole
    /// song under the old 0.12s threshold. The display estimator absorbs small corrections invisibly
    /// (forward: imperceptible jump; backward: slewed), and the uncertainty term keeps timestamp noise
    /// from triggering emissions, so the next regular poll can safely fix such an anchor.
    public static let driftResyncThreshold: TimeInterval = 0.025
    /// Upper bound on how much a slow measurement may widen the drift threshold, so a busy Spotify
    /// cannot hide real drift or a short seek behind its own reply latency.
    static let maximumUncertaintyAllowance: TimeInterval = 0.1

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
        var wakeObserver: NSObjectProtocol?
        var screenWakeObserver: NSObjectProtocol?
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
        let wakeObserver: NSObjectProtocol?
        let screenWakeObserver: NSObjectProtocol?
        let continuation: AsyncStream<PlaybackMonitorEvent>.Continuation?
    }

    private let bridge: any SpotifyBridgeProtocol
    private let distributedCenter: NotificationCenter
    private let workspaceCenter: NotificationCenter
    private let pollIntervals: PollIntervals
    private let boostDuration: TimeInterval
    private let quickConfirmDelayNanoseconds: UInt64
    private let notificationConfirmDelayNanoseconds: UInt64
    private let trackStartFollowUpConfirmDelayNanoseconds: UInt64
    private let launchConfirmDelayNanoseconds: UInt64
    private let workspaceSpotifyMatcher: @Sendable (Notification) -> Bool
    private let initialIsSpotifyFrontmost: @Sendable () -> Bool
    private let nowProvider: @Sendable () -> Date

    private let lock = NSLock()
    private var state = MutableState()

    public convenience init(bridge: any SpotifyBridgeProtocol = AppleEventSpotifyBridge()) {
        self.init(
            bridge: bridge,
            distributedCenter: DistributedNotificationCenter.default(),
            workspaceCenter: NSWorkspace.shared.notificationCenter,
            pollIntervals: .default,
            boostDuration: 6.0,
            quickConfirmDelayNanoseconds: 180_000_000,
            notificationConfirmDelayNanoseconds: 200_000_000,
            trackStartFollowUpConfirmDelayNanoseconds: 700_000_000,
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
        trackStartFollowUpConfirmDelayNanoseconds: UInt64 = 700_000_000,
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
        self.trackStartFollowUpConfirmDelayNanoseconds = trackStartFollowUpConfirmDelayNanoseconds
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

    public func seek(to position: TimeInterval) async throws {
        let clamped = position.isFinite ? max(0, position) : 0
        try await performControlCommand { try await bridge.seek(to: clamped) }
    }

    private func performControlCommand(_ operation: () async throws -> Void) async throws {
        do {
            try await operation()

            let now = nowProvider()
            mutateState(now: now) { events in
                clearReportedErrorLocked(into: &events)
                extendBoostLocked(at: now)
            }
            scheduleQuickConfirmation()
        } catch SpotifyBridgeError.automationPermissionDenied {
            mutateState(now: nowProvider()) { events in
                state.isPermissionDenied = true
                state.lastEmittedError = nil
                events.append(.permissionDenied)
            }
            throw SpotifyBridgeError.automationPermissionDenied
        } catch {
            let message = error.localizedDescription
            mutateState(now: nowProvider(), reconcilesSchedule: false) { events in
                state.lastEmittedError = message
                events.append(.bridgeError(message))
            }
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
            self.bridge.invalidateProcessCache()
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

        let wakeObs = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleSystemWake()
        }

        let screenWakeObs = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleSystemWake()
        }

        let sync = Task { [weak self] in
            guard let self else { return }
            await self.pollBridge(forceEmit: true)

            while !Task.isCancelled {
                let outcome = await self.sleepForNextPoll(session: mySession)
                switch outcome {
                case .elapsed:
                    if Task.isCancelled { break }
                    let isPermissionDenied = self.lock.withLock { self.state.isPermissionDenied }
                    if isPermissionDenied {
                        if self.bridge.checkAutomationPermissionSilently() == true {
                            await self.pollBridge(forceEmit: true)
                        }
                    } else {
                        await self.pollBridge(forceEmit: false)
                    }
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
            state.wakeObserver = wakeObs
            state.screenWakeObserver = screenWakeObs
            state.syncTask = sync
            return true
        }

        if !installed {
            sync.cancel()
            distributedCenter.removeObserver(distObs)
            workspaceCenter.removeObserver(launchObs)
            workspaceCenter.removeObserver(terminateObs)
            workspaceCenter.removeObserver(activateObs)
            workspaceCenter.removeObserver(wakeObs)
            workspaceCenter.removeObserver(screenWakeObs)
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
                wakeObserver: state.wakeObserver,
                screenWakeObserver: state.screenWakeObserver,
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
            state.wakeObserver = nil
            state.screenWakeObserver = nil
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
        if let observer = resources.wakeObserver {
            workspaceCenter.removeObserver(observer)
        }
        if let observer = resources.screenWakeObserver {
            workspaceCenter.removeObserver(observer)
        }

        resources.continuation?.finish()
    }

    private func handleSpotifyTerminated() {
        bridge.invalidateProcessCache()
        let staleConfirmation = mutateState(now: nowProvider()) { events -> Task<Void, Never>? in
            guard state.continuation != nil else { return nil }

            state.stateGeneration &+= 1
            let confirmTask = state.pendingConfirmTask
            state.pendingConfirmTask = nil
            state.isSpotifyFrontmost = false
            state.boostUntil = nil

            if state.lastEmittedError != nil {
                state.lastEmittedError = nil
                events.append(.bridgeError(nil))
            }
            state.latestSnapshot = .idle
            events.append(.snapshot(.idle))
            return confirmTask
        }
        staleConfirmation?.cancel()
    }

    private func handleSystemWake() {
        let now = nowProvider()
        let wakePlan = mutateState(now: now) { _ -> (isActive: Bool, isPermissionDenied: Bool, staleConfirm: Task<Void, Never>?) in
            guard state.continuation != nil else {
                return (false, false, nil)
            }
            let confirmTask = state.pendingConfirmTask
            state.pendingConfirmTask = nil
            let denied = state.isPermissionDenied
            if !denied {
                state.stateGeneration &+= 1
                if state.latestSnapshot.isSpotifyRunning && state.latestSnapshot.status == .playing {
                    extendBoostLocked(at: now)
                }
            }
            return (true, denied, confirmTask)
        }
        wakePlan.staleConfirm?.cancel()
        guard wakePlan.isActive else { return }

        bridge.invalidateProcessCache()

        Task { [weak self] in
            guard let self else { return }
            if wakePlan.isPermissionDenied {
                if self.bridge.checkAutomationPermissionSilently() == true {
                    await self.pollBridge(forceEmit: true)
                }
                return
            }
            await self.pollBridge(forceEmit: true)
        }
    }

    private func handleApplicationActivated(_ notification: Notification) {
        let isNowSpotify = workspaceSpotifyMatcher(notification)
        let now = nowProvider()

        let activationPlan = mutateState(now: now) { _ -> (shouldConfirm: Bool, shouldProbePermission: Bool) in
            guard state.continuation != nil else {
                return (false, false)
            }

            if state.isPermissionDenied {
                state.isSpotifyFrontmost = isNowSpotify
                return (false, isNowSpotify)
            }

            guard state.isSpotifyFrontmost != isNowSpotify else {
                return (false, false)
            }

            state.isSpotifyFrontmost = isNowSpotify
            let isPlaying = state.latestSnapshot.isSpotifyRunning && state.latestSnapshot.status == .playing

            // Background -> Frontmost: start a boost window so the poll loop switches to playingActive
            // immediately. Frontmost -> Background: if playing, briefly boost so a scrub right before
            // Cmd-Tabbing away is caught. Either way, confirm the position once while playing.
            if isNowSpotify || isPlaying {
                extendBoostLocked(at: now)
            }
            return (isPlaying, false)
        }

        if activationPlan.shouldProbePermission {
            Task { [weak self] in
                guard let self else { return }
                if self.bridge.checkAutomationPermissionSilently() == true {
                    await self.pollBridge(forceEmit: true)
                }
            }
        } else if activationPlan.shouldConfirm {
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

        enum NotificationConfirmPlan {
            case none
            case single
            case trackStartDual
        }

        let confirmPlan = mutateState(now: now) { events -> NotificationConfirmPlan in
            guard state.continuation != nil else {
                return .none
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
                events.append(.snapshot(stopped))
                return .none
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

            let durationSeconds = AppleEventSpotifyBridge.normalizeDuration(rawDuration, position: position)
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
            events.append(.snapshot(updated))
            return (status == .playing && position < 0.5) ? .trackStartDual : .single
        }

        switch confirmPlan {
        case .none:
            break
        case .single:
            // Confirm exact playback position shortly after a notification event.
            scheduleQuickConfirmation(delayNanoseconds: notificationConfirmDelayNanoseconds)
        case .trackStartDual:
            // New track start: confirm at 200ms and again at 700ms so Spotify's ~500ms initial
            // position stall is re-anchored immediately instead of waiting for a regular poll.
            scheduleQuickConfirmation(
                delayNanoseconds: notificationConfirmDelayNanoseconds,
                followUpDelayNanoseconds: trackStartFollowUpConfirmDelayNanoseconds
            )
        }
    }

    private func scheduleQuickConfirmation(
        delayNanoseconds: UInt64? = nil,
        followUpDelayNanoseconds: UInt64? = nil
    ) {
        let firstDelay = delayNanoseconds ?? quickConfirmDelayNanoseconds
        let session: UInt64? = lock.withLock {
            guard state.continuation != nil else { return nil }
            return state.sessionID
        }
        guard let session else { return }

        let newTask = Task { [weak self] in
            let clock = ContinuousClock()
            let startInstant = clock.now
            if firstDelay > 0 {
                try? await clock.sleep(
                    for: .nanoseconds(firstDelay),
                    tolerance: .nanoseconds(0)
                )
            }
            guard !Task.isCancelled else { return }
            await self?.pollBridge(forceEmit: false)

            if let followUpDelay = followUpDelayNanoseconds, followUpDelay > firstDelay {
                guard let self, !Task.isCancelled else { return }
                let stillPlaying = self.lock.withLock { self.state.latestSnapshot.status == .playing }
                guard stillPlaying else { return }

                let followUpDeadline = startInstant.advanced(by: .nanoseconds(followUpDelay))
                if clock.now < followUpDeadline {
                    try? await clock.sleep(
                        until: followUpDeadline,
                        tolerance: .nanoseconds(0)
                    )
                }
                guard !Task.isCancelled else { return }
                await self.pollBridge(forceEmit: false)
            }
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
            mutateState(now: nowProvider()) { events in
                guard state.sessionID == startSession, state.stateGeneration == startGen else { return }
                markSpotifyNotRunningLocked(into: &events)
            }
            return
        }

        let lastTrack: Track? = lock.withLock {
            state.latestSnapshot.isSpotifyRunning ? state.latestSnapshot.track : nil
        }

        do {
            let measured = try await bridge.fetchSnapshot(lastKnownTrack: lastTrack)
            guard !Task.isCancelled else { return }

            let shouldScheduleTrackStartFollowUp = mutateState(now: nowProvider()) { events -> Bool in
                guard state.sessionID == startSession else { return false }
                clearReportedErrorLocked(into: &events)

                // Discard stale poll snapshot if a newer notification or termination occurred while polling.
                guard state.stateGeneration == startGen else { return false }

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
                    threshold: Self.driftResyncThreshold
                        + min(measured.positionUncertainty, Self.maximumUncertaintyAllowance)
                )

                if state.inFlightPollForceEmit || trackChanged || statusChanged || drifted {
                    state.latestSnapshot = measured
                    if !measured.isSpotifyRunning {
                        state.isSpotifyFrontmost = false
                        state.boostUntil = nil
                    }
                    events.append(.snapshot(measured))
                }

                return trackChanged
                    && previous.track != nil
                    && measured.status == .playing
                    && measured.position < 0.5
                    && state.pendingConfirmTask == nil
            }

            if shouldScheduleTrackStartFollowUp, trackStartFollowUpConfirmDelayNanoseconds > 0 {
                scheduleQuickConfirmation(delayNanoseconds: trackStartFollowUpConfirmDelayNanoseconds)
            }
        } catch SpotifyBridgeError.automationPermissionDenied {
            mutateState(now: nowProvider()) { events in
                guard state.sessionID == startSession else { return }
                let alreadyDenied = state.isPermissionDenied
                state.isPermissionDenied = true
                state.lastEmittedError = nil
                if !alreadyDenied || state.inFlightPollForceEmit {
                    events.append(.permissionDenied)
                }
            }
        } catch SpotifyBridgeError.notRunning {
            mutateState(now: nowProvider()) { events in
                guard state.sessionID == startSession, state.stateGeneration == startGen else { return }
                markSpotifyNotRunningLocked(into: &events)
            }
        } catch {
            let message = error.localizedDescription
            mutateState(now: nowProvider(), reconcilesSchedule: false) { events in
                guard state.sessionID == startSession, state.stateGeneration == startGen else { return }
                let changed = state.lastEmittedError != message
                state.lastEmittedError = message
                if changed || state.inFlightPollForceEmit {
                    events.append(.bridgeError(message))
                }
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

    /// Runs `body` on the state under the lock. Then, outside the lock, cancels a poll sleep whose
    /// schedule no longer matches the state (unless `reconcilesSchedule` is false, for mutations that
    /// cannot affect the schedule) and yields the events `body` collected, in order.
    @discardableResult
    private func mutateState<Result>(
        now: Date,
        reconcilesSchedule: Bool = true,
        _ body: (_ events: inout [PlaybackMonitorEvent]) -> Result
    ) -> Result {
        var events: [PlaybackMonitorEvent] = []
        let (result, continuation, staleSleep) = lock.withLock { () -> (
            Result,
            AsyncStream<PlaybackMonitorEvent>.Continuation?,
            Task<Void, Never>?
        ) in
            let result = body(&events)
            let staleSleep = reconcilesSchedule ? wakePollLoopIfScheduleChangedLocked(now: now) : nil
            return (result, state.continuation, staleSleep)
        }
        staleSleep?.cancel()
        for event in events {
            continuation?.yield(event)
        }
        return result
    }

    /// A successful bridge interaction proves earlier permission/bridge errors are resolved.
    private func clearReportedErrorLocked(into events: inout [PlaybackMonitorEvent]) {
        if state.isPermissionDenied {
            state.isPermissionDenied = false
            state.lastEmittedError = nil
            events.append(.permissionRestored)
        } else if state.lastEmittedError != nil {
            state.lastEmittedError = nil
            events.append(.bridgeError(nil))
        }
    }

    private func markSpotifyNotRunningLocked(into events: inout [PlaybackMonitorEvent]) {
        if state.lastEmittedError != nil {
            state.lastEmittedError = nil
            events.append(.bridgeError(nil))
        }
        if state.inFlightPollForceEmit || state.latestSnapshot.isSpotifyRunning {
            state.latestSnapshot = .idle
            state.isSpotifyFrontmost = false
            state.boostUntil = nil
            events.append(.snapshot(.idle))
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
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == AppleEventSpotifyBridge.spotifyBundleIdentifier
    }

    private static func isSpotifyWorkspaceNotification(_ notification: Notification) -> Bool {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return false
        }
        return app.bundleIdentifier == AppleEventSpotifyBridge.spotifyBundleIdentifier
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
