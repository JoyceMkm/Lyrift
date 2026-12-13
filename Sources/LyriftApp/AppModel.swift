import AppKit
import Foundation
import LyriftCore
import Observation

public enum LyricsLoadState: Equatable {
    case idle
    case loading
    case loaded(LyricsDocument, fromCache: Bool)
    case notFound

    var document: LyricsDocument? {
        if case let .loaded(doc, _) = self {
            return doc
        }
        return nil
    }
}

public enum UpdateUIState: Equatable {
    case idle
    case checking
    case upToDate(String)
    case available(ReleaseInfo)
    case installing(ReleaseInfo, UpdateInstallStage)
    case failed(String)
}

@MainActor
@Observable
public final class AppModel {
    public var settings: AppSettings {
        didSet {
            settings.save()
            onSettingsChanged?(settings)
            if oldValue.providerPreference != settings.providerPreference, let track = snapshot.track {
                fetchLyrics(for: track, forceRefresh: true)
            }
        }
    }

    public private(set) var snapshot: PlaybackSnapshot = .idle
    public private(set) var lyricsState: LyricsLoadState = .idle
    public private(set) var currentFrame: SyncedLyricsFrame = .empty
    public private(set) var userOffset: TimeInterval = 0
    public private(set) var isAutomationPermissionDenied = false
    public private(set) var lastBridgeError: String?
    public private(set) var cachedTrackCount = 0
    public private(set) var updateState: UpdateUIState = .idle

    public var currentVersion: SemanticVersion {
        let raw = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        return SemanticVersion(parsing: raw) ?? SemanticVersion(major: 0, minor: 1, patch: 0)
    }
    public var isOptionKeyPressed = false {
        didSet {
            if oldValue != isOptionKeyPressed {
                onInteractionModeChanged?()
            }
        }
    }
    public var isSettingsWindowOpen = false {
        didSet {
            if oldValue != isSettingsWindowOpen {
                onOverlayVisibilityNeeded?()
            }
        }
    }

    public var isInteractiveMode: Bool {
        !settings.isClickThroughLocked || isOptionKeyPressed
    }

    public var shouldDisplayOverlay: Bool {
        if isSettingsWindowOpen {
            return true
        }
        guard settings.isOverlayVisible else { return false }
        if isInteractiveMode {
            return true
        }
        guard snapshot.isSpotifyRunning, snapshot.track != nil else {
            return false
        }
        switch snapshot.status {
        case .playing:
            return true
        case .paused:
            return !settings.hideWhenPaused
        case .stopped:
            return false
        }
    }

    /// Callbacks wired by `AppDelegate` to synchronize `NSPanel` window behavior.
    public var onSettingsChanged: ((AppSettings) -> Void)?
    public var onInteractionModeChanged: (() -> Void)?
    public var onOverlayVisibilityNeeded: (() -> Void)?
    public var onResetOverlayPosition: (() -> Void)?
    public var onOpenSettings: (() -> Void)?

    private let monitor: SpotifyPlaybackMonitor
    private let lyricsService: LyricsService
    private let updateService: UpdateService
    private let updateInstaller: UpdateInstaller

    private var monitorTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var updateTask: Task<Void, Never>?
    private var renderTimer: Timer?
    private var activeTrackKey: String?

    public init(
        monitor: SpotifyPlaybackMonitor = SpotifyPlaybackMonitor(),
        lyricsService: LyricsService = LyricsService(),
        updateService: UpdateService = UpdateService(),
        updateInstaller: UpdateInstaller = UpdateInstaller()
    ) {
        self.settings = AppSettings.load()
        self.monitor = monitor
        self.lyricsService = lyricsService
        self.updateService = updateService
        self.updateInstaller = updateInstaller
    }

    public func start() {
        guard monitorTask == nil else { return }

        monitorTask = Task { [weak self] in
            guard let self else { return }
            let stream = self.monitor.events()
            for await event in stream {
                if Task.isCancelled { break }
                self.handleMonitorEvent(event)
            }
        }

        Task { [weak self] in
            await self?.refreshCacheCount()
        }

        if settings.autoCheckUpdates {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled else { return }
                self?.checkForUpdates(silent: true)
            }
        }
    }

    public func stop() {
        monitorTask?.cancel()
        monitorTask = nil
        lyricsTask?.cancel()
        lyricsTask = nil
        updateTask?.cancel()
        updateTask = nil
        stopRenderTimer()
        monitor.stop()
    }

    // MARK: - Playback Controls

    public func playPause() {
        Task { try? await monitor.playPause() }
    }

    public func nextTrack() {
        Task { try? await monitor.nextTrack() }
    }

    public func previousTrack() {
        Task { try? await monitor.previousTrack() }
    }

    public func retryAutomationPermission() {
        monitor.refreshNow()
    }

    public func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Lyrics & Offset Actions

    public func reloadCurrentLyrics() {
        guard let track = snapshot.track else { return }
        fetchLyrics(for: track, forceRefresh: true)
    }

    public func adjustOffset(by delta: TimeInterval) {
        guard let track = snapshot.track else { return }
        let updated = ((userOffset + delta) * 100).rounded() / 100
        userOffset = min(15, max(-15, updated))
        recomputeCurrentFrame(force: true)
        Task { [lyricsService, userOffset] in
            await lyricsService.saveUserOffset(userOffset, for: track)
        }
    }

    public func resetOffset() {
        guard let track = snapshot.track else { return }
        userOffset = 0
        recomputeCurrentFrame(force: true)
        Task { [lyricsService] in
            await lyricsService.saveUserOffset(0, for: track)
        }
    }

    public func clearLyricsCache() {
        Task { [weak self] in
            guard let self else { return }
            await self.lyricsService.clearCache()
            await self.refreshCacheCount()
            if let track = self.snapshot.track {
                self.fetchLyrics(for: track, forceRefresh: true)
            }
        }
    }

    public func refreshCacheCount() async {
        cachedTrackCount = await lyricsService.cachedTrackCount()
    }

    public func resetOverlayPosition() {
        onResetOverlayPosition?()
    }

    public func openSettingsWindow() {
        onOpenSettings?()
    }

    public func increaseFontSize(by step: Double = 2) {
        settings.fontSize = min(AppSettings.maxFontSize, settings.fontSize + step)
    }

    public func decreaseFontSize(by step: Double = 2) {
        settings.fontSize = max(AppSettings.minFontSize, settings.fontSize - step)
    }

    public func resetFontSize() {
        settings.fontSize = AppSettings.defaultFontSize
    }

    // MARK: - Software Update

    public func checkForUpdates(silent: Bool = false) {
        if case .installing = updateState { return }
        updateTask?.cancel()

        if !silent {
            updateState = .checking
        }

        let current = currentVersion
        let repo = settings.updateRepository
        updateTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.updateService.checkForUpdates(
                    currentVersion: current,
                    repository: repo
                )
                guard !Task.isCancelled else { return }
                switch result {
                case .updateAvailable(let release):
                    self.updateState = .available(release)
                case .upToDate(_, let latest):
                    if !silent {
                        self.updateState = .upToDate("v\(latest.description)")
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                if !silent {
                    self.updateState = .failed(error.localizedDescription)
                }
            }
        }
    }

    public func installUpdate(_ release: ReleaseInfo) {
        updateTask?.cancel()
        updateState = .installing(release, .downloading(progress: 0))

        updateTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.updateInstaller.installUpdate(release: release) { [weak self] stage in
                    Task { @MainActor [weak self] in
                        self?.updateState = .installing(release, stage)
                    }
                }
                // Detached swap helper is now waiting for this process to exit.
                NSApplication.shared.terminate(nil)
            } catch {
                guard !Task.isCancelled else { return }
                self.updateState = .failed(error.localizedDescription)
            }
        }
    }

    public func openReleasePage(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    // MARK: - Internal State Machine

    private func handleMonitorEvent(_ event: PlaybackMonitorEvent) {
        switch event {
        case .permissionDenied:
            isAutomationPermissionDenied = true
            lastBridgeError = nil
        case .permissionRestored:
            isAutomationPermissionDenied = false
            lastBridgeError = nil
        case .bridgeError(let message):
            lastBridgeError = message
        case .snapshot(let newSnapshot):
            let previousTrackKey = activeTrackKey
            snapshot = newSnapshot

            if let track = newSnapshot.track {
                let newKey = track.cacheKey
                if newKey != previousTrackKey {
                    activeTrackKey = newKey
                    currentFrame = .empty
                    userOffset = 0
                    fetchLyrics(for: track, forceRefresh: false)
                } else {
                    recomputeCurrentFrame(force: false)
                }
            } else {
                activeTrackKey = nil
                lyricsTask?.cancel()
                lyricsState = .idle
                currentFrame = .empty
                userOffset = 0
            }

            if newSnapshot.status == .playing {
                startRenderTimer()
            } else {
                stopRenderTimer()
                recomputeCurrentFrame(force: true)
            }

            onOverlayVisibilityNeeded?()
        }
    }

    private func fetchLyrics(for track: Track, forceRefresh: Bool) {
        lyricsTask?.cancel()
        lyricsState = .loading
        let preference = settings.providerPreference

        lyricsTask = Task { [weak self] in
            guard let self else { return }
            async let savedOffset = self.lyricsService.loadUserOffset(for: track)
            async let fetchResult = self.lyricsService.fetchLyrics(
                for: track,
                preference: preference,
                forceRefresh: forceRefresh
            )

            let (offset, result) = await (savedOffset, fetchResult)
            guard !Task.isCancelled, self.activeTrackKey == track.cacheKey else { return }

            self.userOffset = offset
            if let doc = result.document {
                self.lyricsState = .loaded(doc, fromCache: result.fromCache)
            } else {
                self.lyricsState = .notFound
            }
            self.recomputeCurrentFrame(force: true)
            await self.refreshCacheCount()
        }
    }

    private func startRenderTimer() {
        guard renderTimer == nil else { return }
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.recomputeCurrentFrame(force: false)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        renderTimer = timer
    }

    private func stopRenderTimer() {
        renderTimer?.invalidate()
        renderTimer = nil
    }

    private func recomputeCurrentFrame(force: Bool) {
        guard let document = lyricsState.document else {
            if currentFrame != .empty {
                currentFrame = .empty
            }
            return
        }

        let position = snapshot.interpolatedPosition()
        let nextFrame = LyricsSyncEngine.resolve(
            document: document,
            at: position,
            userOffset: userOffset,
            trackDuration: snapshot.track?.duration ?? 0
        )

        // Only mutate observable frame when active/next line actually changes (near-0% idle SwiftUI redraws).
        if force
            || nextFrame.currentIndex != currentFrame.currentIndex
            || nextFrame.currentLine != currentFrame.currentLine
            || nextFrame.nextLine != currentFrame.nextLine
        {
            currentFrame = nextFrame
        }
    }
}
