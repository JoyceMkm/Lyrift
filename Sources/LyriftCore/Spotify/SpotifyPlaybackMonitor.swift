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

    private let bridge: any SpotifyBridgeProtocol
    private let lock = NSLock()

    private var distributedObserver: NSObjectProtocol?
    private var launchObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var syncTask: Task<Void, Never>?
    private var pendingConfirmTask: Task<Void, Never>?
    private var continuation: AsyncStream<PlaybackMonitorEvent>.Continuation?

    private var latestSnapshot: PlaybackSnapshot = .idle
    private var isPermissionDenied = false

    public init(bridge: any SpotifyBridgeProtocol = AppleScriptSpotifyBridge()) {
        self.bridge = bridge
    }

    deinit {
        stop()
    }

    public func events() -> AsyncStream<PlaybackMonitorEvent> {
        AsyncStream { continuation in
            self.start(continuation: continuation)
            continuation.onTermination = { [weak self] _ in
                self?.stop()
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
        try await bridge.playPause()
        scheduleQuickConfirmation()
    }

    public func nextTrack() async throws {
        try await bridge.nextTrack()
        scheduleQuickConfirmation()
    }

    public func previousTrack() async throws {
        try await bridge.previousTrack()
        scheduleQuickConfirmation()
    }

    private func start(continuation: AsyncStream<PlaybackMonitorEvent>.Continuation) {
        stop()

        lock.withLock {
            self.continuation = continuation
        }

        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.playbackStateNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            self?.handleDistributedNotification(notification)
        }

        let workspaceNC = NSWorkspace.shared.notificationCenter
        launchObserver = workspaceNC.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard Self.isSpotifyWorkspaceNotification(notification) else { return }
            self?.scheduleQuickConfirmation(delayNanoseconds: 600_000_000)
        }

        terminateObserver = workspaceNC.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard Self.isSpotifyWorkspaceNotification(notification) else { return }
            self?.emitSnapshot(.idle)
        }

        syncTask = Task { [weak self] in
            guard let self else { return }
            await self.pollBridge(forceEmit: true)

            while !Task.isCancelled {
                let interval: UInt64 = self.currentPollIntervalNanoseconds()
                try? await Task.sleep(nanoseconds: interval)
                if Task.isCancelled { break }
                await self.pollBridge(forceEmit: false)
            }
        }
    }

    public func stop() {
        syncTask?.cancel()
        syncTask = nil
        pendingConfirmTask?.cancel()
        pendingConfirmTask = nil

        if let distributedObserver {
            DistributedNotificationCenter.default().removeObserver(distributedObserver)
            self.distributedObserver = nil
        }
        let workspaceNC = NSWorkspace.shared.notificationCenter
        if let launchObserver {
            workspaceNC.removeObserver(launchObserver)
            self.launchObserver = nil
        }
        if let terminateObserver {
            workspaceNC.removeObserver(terminateObserver)
            self.terminateObserver = nil
        }

        lock.withLock {
            continuation = nil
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

        if status == .stopped {
            emitSnapshot(
                PlaybackSnapshot(status: .stopped, track: nil, position: 0, capturedAt: now, isSpotifyRunning: true)
            )
            return
        }

        let trackID = (userInfo["Track ID"] as? String) ?? ""
        let name = (userInfo["Name"] as? String) ?? ""
        let artist = (userInfo["Artist"] as? String) ?? ""
        let album = (userInfo["Album"] as? String) ?? ""
        let rawDuration = (userInfo["Duration"] as? NSNumber)?.doubleValue ?? 0
        let positionNumber = userInfo["Playback Position"] as? NSNumber

        let previous = lock.withLock { latestSnapshot }

        let position: TimeInterval
        if let pos = positionNumber?.doubleValue {
            position = pos
        } else if previous.track?.id == trackID {
            position = previous.interpolatedPosition(at: now)
        } else {
            position = 0
        }

        let durationSeconds = AppleScriptSpotifyBridge.normalizeDuration(rawDuration, position: position)
        let preservedArtwork = (previous.track?.id == trackID) ? previous.track?.artworkURL : nil

        let track = Track(
            id: trackID,
            name: name,
            artist: artist,
            album: album,
            duration: durationSeconds,
            artworkURL: preservedArtwork
        )

        let snapshot = PlaybackSnapshot(
            status: status,
            track: track,
            position: position,
            capturedAt: now,
            isSpotifyRunning: true
        )

        emitSnapshot(snapshot)

        // Confirm exact playback position and artwork URL shortly after a notification event.
        scheduleQuickConfirmation(delayNanoseconds: 200_000_000)
    }

    private func scheduleQuickConfirmation(delayNanoseconds: UInt64 = 180_000_000) {
        pendingConfirmTask?.cancel()
        pendingConfirmTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled else { return }
            await self?.pollBridge(forceEmit: false)
        }
    }

    private func pollBridge(forceEmit: Bool) async {
        guard bridge.isSpotifyRunning() else {
            let wasRunning = lock.withLock { latestSnapshot.isSpotifyRunning }
            if forceEmit || wasRunning {
                emitSnapshot(.idle)
            }
            return
        }

        // If user denied Automation permission, avoid repeated background polling until manual refresh.
        let denied = lock.withLock { isPermissionDenied }
        if denied && !forceEmit {
            return
        }

        do {
            let measured = try await bridge.fetchSnapshot()

            let (wasDenied, previous) = lock.withLock { () -> (Bool, PlaybackSnapshot) in
                let oldDenied = isPermissionDenied
                isPermissionDenied = false
                return (oldDenied, latestSnapshot)
            }

            if wasDenied {
                emit(.permissionRestored)
            }
            emit(.bridgeError(nil))

            let trackChanged = previous.track?.id != measured.track?.id
                || previous.track?.name != measured.track?.name
                || previous.track?.artworkURL != measured.track?.artworkURL
            let statusChanged = previous.status != measured.status
                || previous.isSpotifyRunning != measured.isSpotifyRunning
            let estimatedNow = previous.interpolatedPosition(at: measured.capturedAt)
            let drifted = LyricsSyncEngine.shouldResync(
                estimatedPosition: estimatedNow,
                measuredPosition: measured.position,
                threshold: 0.35
            )

            if forceEmit || trackChanged || statusChanged || drifted {
                emitSnapshot(measured)
            }
        } catch SpotifyBridgeError.automationPermissionDenied {
            let alreadyDenied = lock.withLock { () -> Bool in
                let old = isPermissionDenied
                isPermissionDenied = true
                return old
            }
            if !alreadyDenied || forceEmit {
                emit(.permissionDenied)
            }
        } catch SpotifyBridgeError.notRunning {
            emit(.bridgeError(nil))
            emitSnapshot(.idle)
        } catch {
            emit(.bridgeError(error.localizedDescription))
        }
    }

    private func currentPollIntervalNanoseconds() -> UInt64 {
        let (snap, denied) = lock.withLock { (latestSnapshot, isPermissionDenied) }

        if denied {
            return 10_000_000_000 // 10s idle sleep while waiting for manual permission retry
        }
        if !snap.isSpotifyRunning {
            return 5_000_000_000 // 5s when Spotify is closed
        }
        if snap.status == .playing {
            return 1_500_000_000 // 1.5s lightweight drift / seek check while playing
        }
        return 3_500_000_000 // 3.5s when paused/stopped
    }

    private func emitSnapshot(_ snapshot: PlaybackSnapshot) {
        let cont = lock.withLock { () -> AsyncStream<PlaybackMonitorEvent>.Continuation? in
            latestSnapshot = snapshot
            return continuation
        }
        cont?.yield(.snapshot(snapshot))
    }

    private func emit(_ event: PlaybackMonitorEvent) {
        let cont = lock.withLock { continuation }
        cont?.yield(event)
    }

    private static func isSpotifyWorkspaceNotification(_ notification: Notification) -> Bool {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return false
        }
        return app.bundleIdentifier == AppleScriptSpotifyBridge.spotifyBundleIdentifier
    }
}
