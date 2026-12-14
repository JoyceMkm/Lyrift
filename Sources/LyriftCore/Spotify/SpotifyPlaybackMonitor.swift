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
/// 2. Tracks Spotify launch / termination via `NSWorkspace`.
/// 3. Periodically performs lightweight drift / seek correction via `SpotifyBridgeProtocol`.
public final class SpotifyPlaybackMonitor: @unchecked Sendable {
    public static let playbackStateNotification = Notification.Name("com.spotify.client.PlaybackStateChanged")

    struct PollIntervals: Sendable {
        let permissionDenied: UInt64
        let notRunning: UInt64
        let playing: UInt64
        let pausedOrStopped: UInt64

        static let `default` = PollIntervals(
            permissionDenied: 10_000_000_000, // 10s idle sleep while waiting for manual permission retry
            notRunning: 5_000_000_000,        // 5s when Spotify is closed
            playing: 1_500_000_000,           // 1.5s lightweight drift / seek check while playing
            pausedOrStopped: 3_500_000_000    // 3.5s when paused/stopped
        )
    }

    private struct MutableState {
        var sessionID: UInt64 = 0
        var distributedObserver: NSObjectProtocol?
        var launchObserver: NSObjectProtocol?
        var terminateObserver: NSObjectProtocol?
        var syncTask: Task<Void, Never>?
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
    }

    private struct StopResources {
        let syncTask: Task<Void, Never>?
        let pendingConfirmTask: Task<Void, Never>?
        let inFlightPollTask: Task<Void, Never>?
        let distributedObserver: NSObjectProtocol?
        let launchObserver: NSObjectProtocol?
        let terminateObserver: NSObjectProtocol?
        let continuation: AsyncStream<PlaybackMonitorEvent>.Continuation?
    }

    private let bridge: any SpotifyBridgeProtocol
    private let distributedCenter: NotificationCenter
    private let workspaceCenter: NotificationCenter
    private let pollIntervals: PollIntervals
    private let quickConfirmDelayNanoseconds: UInt64
    private let notificationConfirmDelayNanoseconds: UInt64
    private let launchConfirmDelayNanoseconds: UInt64
    private let workspaceSpotifyMatcher: @Sendable (Notification) -> Bool

    private let lock = NSLock()
    private var state = MutableState()

    public convenience init(bridge: any SpotifyBridgeProtocol = AppleScriptSpotifyBridge()) {
        self.init(
            bridge: bridge,
            distributedCenter: DistributedNotificationCenter.default(),
            workspaceCenter: NSWorkspace.shared.notificationCenter,
            pollIntervals: .default,
            quickConfirmDelayNanoseconds: 180_000_000,
            notificationConfirmDelayNanoseconds: 200_000_000,
            launchConfirmDelayNanoseconds: 600_000_000,
            workspaceSpotifyMatcher: Self.isSpotifyWorkspaceNotification
        )
    }

    init(
        bridge: any SpotifyBridgeProtocol,
        distributedCenter: NotificationCenter,
        workspaceCenter: NotificationCenter,
        pollIntervals: PollIntervals = .default,
        quickConfirmDelayNanoseconds: UInt64 = 180_000_000,
        notificationConfirmDelayNanoseconds: UInt64 = 200_000_000,
        launchConfirmDelayNanoseconds: UInt64 = 600_000_000,
        workspaceSpotifyMatcher: @escaping @Sendable (Notification) -> Bool = SpotifyPlaybackMonitor.isSpotifyWorkspaceNotification
    ) {
        self.bridge = bridge
        self.distributedCenter = distributedCenter
        self.workspaceCenter = workspaceCenter
        self.pollIntervals = pollIntervals
        self.quickConfirmDelayNanoseconds = quickConfirmDelayNanoseconds
        self.notificationConfirmDelayNanoseconds = notificationConfirmDelayNanoseconds
        self.launchConfirmDelayNanoseconds = launchConfirmDelayNanoseconds
        self.workspaceSpotifyMatcher = workspaceSpotifyMatcher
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

            let (cont, eventsToEmit) = lock.withLock { () -> (
                AsyncStream<PlaybackMonitorEvent>.Continuation?,
                [PlaybackMonitorEvent]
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
                return (state.continuation, toEmit)
            }
            for event in eventsToEmit {
                cont?.yield(event)
            }

            scheduleQuickConfirmation()
        } catch SpotifyBridgeError.automationPermissionDenied {
            let cont = lock.withLock { () -> AsyncStream<PlaybackMonitorEvent>.Continuation? in
                state.isPermissionDenied = true
                state.lastEmittedError = nil
                return state.continuation
            }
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

        let mySession: UInt64 = lock.withLock {
            state.sessionID &+= 1
            state.continuation = continuation
            state.latestSnapshot = .idle
            state.isPermissionDenied = false
            state.lastEmittedError = nil
            state.stateGeneration &+= 1
            return state.sessionID
        }

        let distObs = distributedCenter.addObserver(
            forName: Self.playbackStateNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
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

        let sync = Task { [weak self] in
            guard let self else { return }
            await self.pollBridge(forceEmit: true)

            while !Task.isCancelled {
                let interval = self.currentPollIntervalNanoseconds()
                try? await Task.sleep(nanoseconds: interval)
                if Task.isCancelled { break }
                await self.pollBridge(forceEmit: false)
            }
        }

        let installed: Bool = lock.withLock {
            guard state.sessionID == mySession else {
                return false
            }
            state.distributedObserver = distObs
            state.launchObserver = launchObs
            state.terminateObserver = terminateObs
            state.syncTask = sync
            return true
        }

        if !installed {
            sync.cancel()
            distributedCenter.removeObserver(distObs)
            workspaceCenter.removeObserver(launchObs)
            workspaceCenter.removeObserver(terminateObs)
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
                pendingConfirmTask: state.pendingConfirmTask,
                inFlightPollTask: state.inFlightPollTask,
                distributedObserver: state.distributedObserver,
                launchObserver: state.launchObserver,
                terminateObserver: state.terminateObserver,
                continuation: state.continuation
            )
            state.syncTask = nil
            state.pendingConfirmTask = nil
            state.inFlightPollTask = nil
            state.inFlightPollForceEmit = false
            state.distributedObserver = nil
            state.launchObserver = nil
            state.terminateObserver = nil
            state.continuation = nil
            return captured
        }

        guard let resources else { return }

        resources.syncTask?.cancel()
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

        resources.continuation?.finish()
    }

    private func handleSpotifyTerminated() {
        let (cont, eventsToEmit, oldConfirm) = lock.withLock { () -> (
            AsyncStream<PlaybackMonitorEvent>.Continuation?,
            [PlaybackMonitorEvent],
            Task<Void, Never>?
        ) in
            guard state.continuation != nil else { return (nil, [], nil) }

            state.stateGeneration &+= 1
            let confirmTask = state.pendingConfirmTask
            state.pendingConfirmTask = nil

            var toEmit: [PlaybackMonitorEvent] = []
            if state.lastEmittedError != nil {
                state.lastEmittedError = nil
                toEmit.append(.bridgeError(nil))
            }
            state.latestSnapshot = .idle
            toEmit.append(.snapshot(.idle))
            return (state.continuation, toEmit, confirmTask)
        }

        oldConfirm?.cancel()
        for event in eventsToEmit {
            cont?.yield(event)
        }
    }

    private func handleDistributedNotification(_ notification: Notification) {
        guard let userInfo = notification.userInfo else { return }

        let now = Date()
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

        let (cont, snapshot, shouldConfirm) = lock.withLock { () -> (
            AsyncStream<PlaybackMonitorEvent>.Continuation?,
            PlaybackSnapshot,
            Bool
        ) in
            guard state.continuation != nil else {
                return (nil, .idle, false)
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
                return (state.continuation, stopped, false)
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
                duration: durationSeconds,
                artworkURL: nil
            )

            let updated = PlaybackSnapshot(
                status: status,
                track: track,
                position: position,
                capturedAt: now,
                isSpotifyRunning: true
            )
            state.latestSnapshot = updated
            return (state.continuation, updated, true)
        }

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
                try? await Task.sleep(nanoseconds: delay)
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
            let (cont, eventsToEmit) = lock.withLock { () -> (
                AsyncStream<PlaybackMonitorEvent>.Continuation?,
                [PlaybackMonitorEvent]
            ) in
                guard state.sessionID == startSession, state.stateGeneration == startGen else {
                    return (nil, [])
                }
                var toEmit: [PlaybackMonitorEvent] = []
                if state.lastEmittedError != nil {
                    state.lastEmittedError = nil
                    toEmit.append(.bridgeError(nil))
                }
                if state.inFlightPollForceEmit || state.latestSnapshot.isSpotifyRunning {
                    state.latestSnapshot = .idle
                    toEmit.append(.snapshot(.idle))
                }
                return (state.continuation, toEmit)
            }
            for event in eventsToEmit {
                cont?.yield(event)
            }
            return
        }

        do {
            let measured = try await bridge.fetchSnapshot()
            guard !Task.isCancelled else { return }

            let (cont, eventsToEmit) = lock.withLock { () -> (
                AsyncStream<PlaybackMonitorEvent>.Continuation?,
                [PlaybackMonitorEvent]
            ) in
                guard state.sessionID == startSession else {
                    return (nil, [])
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
                    return (state.continuation, toEmit)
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
                    threshold: 0.35
                )

                if state.inFlightPollForceEmit || trackChanged || statusChanged || drifted {
                    state.latestSnapshot = measured
                    toEmit.append(.snapshot(measured))
                }

                return (state.continuation, toEmit)
            }

            for event in eventsToEmit {
                cont?.yield(event)
            }
        } catch SpotifyBridgeError.automationPermissionDenied {
            let (cont, shouldEmit) = lock.withLock { () -> (AsyncStream<PlaybackMonitorEvent>.Continuation?, Bool) in
                guard state.sessionID == startSession else {
                    return (nil, false)
                }
                let alreadyDenied = state.isPermissionDenied
                state.isPermissionDenied = true
                state.lastEmittedError = nil
                return (state.continuation, !alreadyDenied || state.inFlightPollForceEmit)
            }
            if shouldEmit {
                cont?.yield(.permissionDenied)
            }
        } catch SpotifyBridgeError.notRunning {
            let (cont, eventsToEmit) = lock.withLock { () -> (
                AsyncStream<PlaybackMonitorEvent>.Continuation?,
                [PlaybackMonitorEvent]
            ) in
                guard state.sessionID == startSession, state.stateGeneration == startGen else {
                    return (nil, [])
                }
                var toEmit: [PlaybackMonitorEvent] = []
                if state.lastEmittedError != nil {
                    state.lastEmittedError = nil
                    toEmit.append(.bridgeError(nil))
                }
                if state.inFlightPollForceEmit || state.latestSnapshot.isSpotifyRunning {
                    state.latestSnapshot = .idle
                    toEmit.append(.snapshot(.idle))
                }
                return (state.continuation, toEmit)
            }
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

    private func currentPollIntervalNanoseconds() -> UInt64 {
        let (snap, denied) = lock.withLock { (state.latestSnapshot, state.isPermissionDenied) }

        if denied {
            return pollIntervals.permissionDenied
        }
        if !snap.isSpotifyRunning {
            return pollIntervals.notRunning
        }
        if snap.status == .playing {
            return pollIntervals.playing
        }
        return pollIntervals.pausedOrStopped
    }

    private static func isSpotifyWorkspaceNotification(_ notification: Notification) -> Bool {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return false
        }
        return app.bundleIdentifier == AppleScriptSpotifyBridge.spotifyBundleIdentifier
    }
}
