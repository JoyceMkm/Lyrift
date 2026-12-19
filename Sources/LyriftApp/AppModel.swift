import AppKit
import Foundation
import LyriftCore
import Observation
import OSLog

public enum LyricsLoadState: Equatable, Sendable {
    case idle
    case loading
    case loaded(LyricsDocument, fromCache: Bool)
    case notFound
    case failed(String)
    case notApplicable

    public var document: LyricsDocument? {
        if case let .loaded(doc, _) = self {
            return doc
        }
        return nil
    }
}

public struct HUDToast: Equatable, Sendable {
    public let id: UUID
    public let symbolName: String?
    public let text: String

    public init(id: UUID = UUID(), symbolName: String? = nil, text: String) {
        self.id = id
        self.symbolName = symbolName
        self.text = text
    }
}

@MainActor
@Observable
public final class AppModel {
    private static let logger = Logger(subsystem: "com.lyrift.app", category: "AppModel")

    public static let defaultSettingsSaveDebounceNanoseconds: UInt64 = 250_000_000
    public static let defaultOffsetSaveDebounceNanoseconds: UInt64 = 300_000_000
    public static let defaultInitialUpdateCheckDelayNanoseconds: UInt64 = 4_000_000_000
    public static let defaultPeriodicUpdateCheckIntervalNanoseconds: UInt64 = 24 * 60 * 60 * 1_000_000_000

    public var settings: AppSettings {
        didSet {
            guard oldValue != settings else { return }

            let wasTracking = Self.computeShouldTrackLiveLyrics(
                settings: oldValue,
                snapshot: snapshot,
                isSettingsWindowOpen: isSettingsWindowOpen,
                settingsForceOverlayPreview: settingsForceOverlayPreview,
                isFullLyricsWindowOpen: isFullLyricsWindowOpen
            )
            let isVisible = isBaseOverlayVisible
            let isTracking = shouldTrackLiveLyrics

            scheduleDebouncedSettingsSave()
            onSettingsChanged?(settings)

            if oldValue.providerPreference != settings.providerPreference,
               let track = snapshot.track,
               track.isMusicTrack,
               lyricsState.document?.isUserSelected != true
            {
                fetchLyrics(for: track, forceRefresh: false, keepsCurrentLyrics: true)
            }

            if oldValue.autoCheckUpdates != settings.autoCheckUpdates, isStarted {
                updates.setAutomaticChecks(enabled: settings.autoCheckUpdates, isLaunch: false)
            }

            if oldValue.globalHotkeysEnabled != settings.globalHotkeysEnabled {
                syncGlobalHotkeys()
            }

            if !isVisible && isOptionKeyPressed {
                isOptionKeyPressed = false
            }

            if !settings.fadeOnMouseHover && isCursorDodging {
                isCursorDodging = false
            }
            clearCursorDodgingIfNeeded()

            let globalOffsetChanged = oldValue.globalLyricsOffset != settings.globalLyricsOffset
            if (!wasTracking && isTracking) || globalOffsetChanged {
                recomputeCurrentFrame(force: true)
            } else if wasTracking && !isTracking {
                stopRenderTimer()
            }

            if oldValue.showInMenuBar != settings.showInMenuBar
                || oldValue.menuBarLyricsMaxWidth != settings.menuBarLyricsMaxWidth
                || oldValue.isOverlayVisible != settings.isOverlayVisible
                || oldValue.isClickThroughLocked != settings.isClickThroughLocked
            {
                onMenuBarLyricsChanged?()
            }
        }
    }

    public private(set) var snapshot: PlaybackSnapshot = .idle {
        didSet {
            if oldValue != snapshot {
                onMenuBarLyricsChanged?()
            }
        }
    }
    public private(set) var lyricsState: LyricsLoadState = .idle {
        didSet {
            if oldValue != lyricsState {
                onMenuBarLyricsChanged?()
            }
        }
    }
    public private(set) var currentFrame: SyncedLyricsFrame = .empty {
        didSet {
            if oldValue != currentFrame {
                onMenuBarLyricsChanged?()
            }
        }
    }
    public private(set) var userOffset: TimeInterval = 0
    public private(set) var hudToast: HUDToast?
    public private(set) var isAutomationPermissionDenied = false
    public private(set) var lastBridgeError: String?
    public private(set) var cachedTrackCount = 0
    public private(set) var launchAtLoginStatus: LaunchAtLoginStatus
    public private(set) var lastLaunchAtLoginError: String?
    public private(set) var candidateSearchResults: [LyricsSearchCandidate] = []
    public private(set) var isSearchingCandidates = false
    public private(set) var applyingCandidateID: String?
    public private(set) var candidateSearchError: String?

    public var isLaunchAtLoginEnabled: Bool {
        launchAtLoginStatus == .enabled
    }

    public var isOptionKeyPressed = false {
        didSet {
            if oldValue != isOptionKeyPressed {
                clearCursorDodgingIfNeeded()
                onInteractionModeChanged?()
            }
        }
    }

    public var isCursorDodging: Bool = false {
        didSet {
            if isCursorDodging && (isInteractiveMode || !isBaseOverlayVisible) {
                isCursorDodging = false
            }
        }
    }

    public var settingsForceOverlayPreview: Bool = true {
        didSet {
            guard oldValue != settingsForceOverlayPreview else { return }
            let wasTracking = Self.computeShouldTrackLiveLyrics(
                settings: settings,
                snapshot: snapshot,
                isSettingsWindowOpen: isSettingsWindowOpen,
                settingsForceOverlayPreview: oldValue,
                isFullLyricsWindowOpen: isFullLyricsWindowOpen
            )
            let isVisible = isBaseOverlayVisible
            let isTracking = shouldTrackLiveLyrics

            if !isVisible && isOptionKeyPressed {
                isOptionKeyPressed = false
            }
            clearCursorDodgingIfNeeded()

            if !wasTracking && isTracking {
                recomputeCurrentFrame(force: true)
            } else if wasTracking && !isTracking {
                stopRenderTimer()
            }

            onOverlayVisibilityNeeded?()
        }
    }

    public var isSettingsWindowOpen = false {
        didSet {
            guard oldValue != isSettingsWindowOpen else { return }
            let wasTracking = Self.computeShouldTrackLiveLyrics(
                settings: settings,
                snapshot: snapshot,
                isSettingsWindowOpen: oldValue,
                settingsForceOverlayPreview: settingsForceOverlayPreview,
                isFullLyricsWindowOpen: isFullLyricsWindowOpen
            )
            let isVisible = isBaseOverlayVisible
            let isTracking = shouldTrackLiveLyrics

            if !isVisible && isOptionKeyPressed {
                isOptionKeyPressed = false
            }
            clearCursorDodgingIfNeeded()

            if !wasTracking && isTracking {
                recomputeCurrentFrame(force: true)
            } else if wasTracking && !isTracking {
                stopRenderTimer()
            }

            if isSettingsWindowOpen {
                refreshLaunchAtLoginStatus()
            }

            onOverlayVisibilityNeeded?()
        }
    }

    public var isFullLyricsWindowOpen: Bool = false {
        didSet {
            guard oldValue != isFullLyricsWindowOpen else { return }
            let wasTracking = Self.computeShouldTrackLiveLyrics(
                settings: settings,
                snapshot: snapshot,
                isSettingsWindowOpen: isSettingsWindowOpen,
                settingsForceOverlayPreview: settingsForceOverlayPreview,
                isFullLyricsWindowOpen: oldValue
            )
            let isTracking = shouldTrackLiveLyrics

            if !wasTracking && isTracking {
                recomputeCurrentFrame(force: true)
            } else if wasTracking && !isTracking {
                stopRenderTimer()
            }
        }
    }

    /// Whether the overlay should be displayed independent of temporary `⌥` Option interaction.
    /// Holding `⌥` must NEVER force-show the overlay when Spotify is closed/stopped or overlay is hidden.
    public var isBaseOverlayVisible: Bool {
        Self.computeBaseOverlayVisible(
            settings: settings,
            snapshot: snapshot,
            isSettingsWindowOpen: isSettingsWindowOpen,
            settingsForceOverlayPreview: settingsForceOverlayPreview
        )
    }

    public var isInteractiveMode: Bool {
        !settings.isClickThroughLocked || (isOptionKeyPressed && isBaseOverlayVisible)
    }

    public var shouldDisplayOverlay: Bool {
        isBaseOverlayVisible
    }

    public var shouldTrackLiveLyrics: Bool {
        shouldDisplayOverlay || settings.showInMenuBar || isFullLyricsWindowOpen
    }

    public var currentMenuBarLyricText: String? {
        guard snapshot.isSpotifyRunning,
              snapshot.status != .stopped,
              snapshot.track?.isMusicTrack == true,
              lyricsState.document?.kind == .synced,
              let text = currentFrame.currentLine?.text
        else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public var effectiveLyricsOffset: TimeInterval {
        userOffset + settings.globalLyricsOffset + LyricsSyncEngine.defaultDisplayLeadTime
    }

    public var canAdjustTimingOffsetInUI: Bool {
        snapshot.track?.isMusicTrack == true && lyricsState.document?.kind == .synced
    }

    public var canExportCurrentLRC: Bool {
        lyricsState.document?.lines.isEmpty == false
    }

    public func estimatedPlaybackPosition(at date: Date? = nil) -> TimeInterval {
        positionEstimator.position(at: date ?? now())
    }

    public func estimatedEffectiveLyricsTime(at date: Date? = nil) -> TimeInterval {
        estimatedPlaybackPosition(at: date) + effectiveLyricsOffset
    }

    /// Callbacks wired by `AppDelegate` to synchronize `NSPanel`, menu bar, and secondary windows.
    public var onSettingsChanged: ((AppSettings) -> Void)?
    public var onInteractionModeChanged: (() -> Void)?
    public var onOverlayVisibilityNeeded: (() -> Void)?
    public var onResetOverlayPosition: (() -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onMenuBarLyricsChanged: (() -> Void)?
    public var onOpenFullLyrics: (() -> Void)?
    public var onOpenOnboarding: (() -> Void)?

    /// Exposed internally for deterministic event-driven timer verification in unit tests.
    internal var isRenderTimerScheduled: Bool { renderTimer != nil }
    internal private(set) var scheduledRenderTimerInterval: TimeInterval?

    private struct PendingOffsetSave {
        let offset: TimeInterval
        let track: Track
    }

    private let updates: UpdateController
    private let monitor: SpotifyPlaybackMonitor
    private let lyricsService: LyricsService
    private let networkMonitor: any NetworkPathMonitoring
    private let launchAtLoginService: any LaunchAtLoginControlling
    private let hotkeyService: (any GlobalHotkeyControlling)?
    private let userDefaults: UserDefaults
    private let settingsSaveDebounceNanoseconds: UInt64
    private let offsetSaveDebounceNanoseconds: UInt64
    private let now: @Sendable () -> Date
    private let openURL: @MainActor (URL) -> Void

    private var isStarted = false
    private var monitorTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var candidateSearchTask: Task<Void, Never>?
    private var cacheCountTask: Task<Void, Never>?
    private var settingsSaveTask: Task<Void, Never>?
    private var offsetDebounceTask: Task<Void, Never>?
    private var offsetSaveTask: Task<Void, Never>?
    private var hudToastTask: Task<Void, Never>?
    private var playbackControlTask: Task<Void, Never>?
    private var pendingOffsetSave: PendingOffsetSave?
    private var hasPendingSettingsSave = false
    private var renderTimer: Timer?
    private var positionEstimator = PlaybackPositionEstimator()
    private var activeTrackKey: String?
    private var candidateSearchGeneration: UInt64 = 0
    /// The most recent manual lyrics choice; each new choice waits for it so choices are saved and
    /// shown in click order, even when the picker was closed and reopened in between.
    private var latestCandidateApply: Task<Bool, Never>?
    private var offsetRevision: UInt64 = 0
    private var hasResolvedOffsetForActiveTrack = false
    private var lastNetworkSatisfied: Bool?
    /// The lyrics on screen are cached ones shown because no provider could be reached.
    private var isShowingOfflineFallback = false

    public init(
        monitor: SpotifyPlaybackMonitor = SpotifyPlaybackMonitor(),
        lyricsService: LyricsService = LyricsService(),
        updateService: UpdateService = UpdateService(),
        updateInstaller: UpdateInstaller = UpdateInstaller(),
        networkMonitor: any NetworkPathMonitoring = NWNetworkPathMonitor(),
        launchAtLoginService: any LaunchAtLoginControlling = SystemLaunchAtLoginService(),
        hotkeyService: (any GlobalHotkeyControlling)? = nil,
        userDefaults: UserDefaults = .standard,
        settingsSaveDebounceNanoseconds: UInt64 = AppModel.defaultSettingsSaveDebounceNanoseconds,
        offsetSaveDebounceNanoseconds: UInt64 = AppModel.defaultOffsetSaveDebounceNanoseconds,
        initialUpdateCheckDelayNanoseconds: UInt64 = AppModel.defaultInitialUpdateCheckDelayNanoseconds,
        periodicUpdateCheckIntervalNanoseconds: UInt64 = AppModel.defaultPeriodicUpdateCheckIntervalNanoseconds,
        now: @escaping @Sendable () -> Date = { PlaybackClock.now() },
        currentVersionProvider: @escaping @Sendable () -> SemanticVersion = AppModel.defaultBundleVersion,
        updateTargetAppURL: URL = Bundle.main.bundleURL,
        terminateApp: @escaping @MainActor () -> Void = { NSApplication.shared.terminate(nil) },
        openURL: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        self.userDefaults = userDefaults
        self.settings = AppSettings.load(from: userDefaults)
        self.monitor = monitor
        self.lyricsService = lyricsService
        self.updates = UpdateController(
            service: updateService,
            installer: updateInstaller,
            currentVersionProvider: currentVersionProvider,
            targetAppURL: updateTargetAppURL,
            initialCheckDelayNanoseconds: initialUpdateCheckDelayNanoseconds,
            checkIntervalNanoseconds: periodicUpdateCheckIntervalNanoseconds,
            terminateApp: terminateApp,
            openURL: openURL
        )
        self.networkMonitor = networkMonitor
        self.launchAtLoginService = launchAtLoginService
        self.launchAtLoginStatus = launchAtLoginService.status()
        self.hotkeyService = hotkeyService
        self.settingsSaveDebounceNanoseconds = settingsSaveDebounceNanoseconds
        self.offsetSaveDebounceNanoseconds = offsetSaveDebounceNanoseconds
        self.now = now
        self.openURL = openURL
    }

    public nonisolated static func defaultBundleVersion() -> SemanticVersion {
        SemanticVersion(parsing: LyriftBuildInfo.version())
            ?? SemanticVersion(parsing: LyriftBuildInfo.fallbackVersion)
            ?? SemanticVersion(major: 0, minor: 0, patch: 0)
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        monitorTask = Task { [weak self] in
            guard let self else { return }
            let stream = self.monitor.events()
            for await event in stream {
                if Task.isCancelled { break }
                self.handleMonitorEvent(event)
            }
        }

        networkMonitor.start { [weak self] isSatisfied in
            Task { @MainActor [weak self] in
                self?.handleNetworkPathChange(isSatisfied: isSatisfied)
            }
        }

        cacheCountTask = Task { [weak self] in
            await self?.refreshCacheCount()
        }

        updates.setAutomaticChecks(enabled: settings.autoCheckUpdates, isLaunch: true)
        syncGlobalHotkeys()
    }

    public func stop() {
        isStarted = false

        monitorTask?.cancel()
        monitorTask = nil
        lyricsTask?.cancel()
        lyricsTask = nil
        clearCandidateSearch()
        dismissHUDToast()
        updates.stop()
        cacheCountTask?.cancel()
        cacheCountTask = nil

        hotkeyService?.unregisterAll()
        networkMonitor.stop()
        lastNetworkSatisfied = nil

        if isCursorDodging {
            isCursorDodging = false
        }

        flushPendingOffsetSave()
        flushPendingSettingsSave()
        stopRenderTimer()
        monitor.stop()
    }

    // MARK: - Transient HUD Toast

    public func showHUDToast(
        symbolName: String? = nil,
        text: String,
        durationNanoseconds: UInt64 = 1_400_000_000
    ) {
        hudToastTask?.cancel()
        let toast = HUDToast(id: UUID(), symbolName: symbolName, text: text)
        hudToast = toast
        hudToastTask = Task { [weak self] in
            if durationNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: durationNanoseconds)
            }
            guard !Task.isCancelled, let self else { return }
            if self.hudToast?.id == toast.id {
                self.hudToast = nil
                self.hudToastTask = nil
            }
        }
    }

    public func dismissHUDToast() {
        hudToastTask?.cancel()
        hudToastTask = nil
        if hudToast != nil {
            hudToast = nil
        }
    }

    // MARK: - Global Hotkeys

    private func syncGlobalHotkeys() {
        guard let hotkeyService else { return }
        guard isStarted, settings.globalHotkeysEnabled else {
            hotkeyService.unregisterAll()
            return
        }
        hotkeyService.setEnabled(true, bindings: GlobalHotkeyAction.defaultBindings) { [weak self] action in
            self?.handleGlobalHotkey(action)
        }
    }

    public func handleGlobalHotkey(_ action: GlobalHotkeyAction) {
        switch action {
        case .toggleOverlay:
            settings.isOverlayVisible.toggle()
            showHUDToast(
                symbolName: settings.isOverlayVisible ? "eye.fill" : "eye.slash.fill",
                text: settings.isOverlayVisible
                    ? "\(L10n.MenuBar.tileLyricsVisible) · \(L10n.MenuBar.tileLyricsOn)"
                    : "\(L10n.MenuBar.tileLyricsVisible) · \(L10n.MenuBar.tileLyricsOff)"
            )
        case .toggleClickThrough:
            settings.isClickThroughLocked.toggle()
            showHUDToast(
                symbolName: settings.isClickThroughLocked ? "lock.fill" : "lock.open.fill",
                text: settings.isClickThroughLocked
                    ? L10n.MenuBar.tileLocked
                    : L10n.MenuBar.tileUnlocked
            )
        case .decreaseOffset:
            guard snapshot.track?.isMusicTrack == true else { return }
            adjustOffset(by: -Self.fineOffsetStep)
            showHUDToast(
                symbolName: "clock.arrow.2.circlepath",
                text: "\(L10n.MenuBar.syncOffset) \(LyricsFormatting.formattedOffset(userOffset))"
            )
        case .increaseOffset:
            guard snapshot.track?.isMusicTrack == true else { return }
            adjustOffset(by: Self.fineOffsetStep)
            showHUDToast(
                symbolName: "clock.arrow.2.circlepath",
                text: "\(L10n.MenuBar.syncOffset) \(LyricsFormatting.formattedOffset(userOffset))"
            )
        case .resetOffset:
            guard snapshot.track?.isMusicTrack == true else { return }
            resetOffset()
            showHUDToast(
                symbolName: "clock.arrow.2.circlepath",
                text: "\(L10n.MenuBar.syncOffset) \(LyricsFormatting.formattedOffset(userOffset))"
            )
        case .openFullLyrics:
            openFullLyricsWindow()
            showHUDToast(
                symbolName: "text.alignleft",
                text: L10n.MenuBar.fullLyricsButton
            )
        }
    }

    // MARK: - Settings Persistence

    public func flushPendingSettingsSave() {
        settingsSaveTask?.cancel()
        settingsSaveTask = nil
        guard hasPendingSettingsSave else { return }
        hasPendingSettingsSave = false
        settings.save(to: userDefaults)
    }

    private func scheduleDebouncedSettingsSave() {
        hasPendingSettingsSave = true
        settingsSaveTask?.cancel()
        let delay = settingsSaveDebounceNanoseconds
        settingsSaveTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled else { return }
            self?.flushPendingSettingsSave()
        }
    }

    // MARK: - Playback Controls

    public func playPause() {
        performPlaybackControl("playPause") { [monitor] in
            try await monitor.playPause()
        }
    }

    public func nextTrack() {
        performPlaybackControl("nextTrack") { [monitor] in
            try await monitor.nextTrack()
        }
    }

    public func previousTrack() {
        performPlaybackControl("previousTrack") { [monitor] in
            try await monitor.previousTrack()
        }
    }

    public func seek(to positionSeconds: TimeInterval) {
        let finite = positionSeconds.isFinite ? positionSeconds : 0
        var clamped = max(0, finite)
        if let duration = snapshot.track?.duration, duration > 0 {
            clamped = min(duration, clamped)
        }

        if snapshot.isSpotifyRunning, let track = snapshot.track {
            let timestamp = now()
            let optimistic = PlaybackSnapshot(
                status: snapshot.status,
                track: track,
                position: clamped,
                capturedAt: timestamp,
                isSpotifyRunning: snapshot.isSpotifyRunning,
                positionUncertainty: 0
            )
            snapshot = optimistic
            positionEstimator = PlaybackPositionEstimator(snapshot: optimistic)
            recomputeCurrentFrame(force: true)
        }

        let targetPosition = clamped
        performPlaybackControl("seek") { [monitor] in
            try await monitor.seek(to: targetPosition)
        }
    }

    public func dismissBridgeError() {
        if lastBridgeError != nil {
            lastBridgeError = nil
        }
    }

    private func performPlaybackControl(
        _ actionName: String,
        operation: @escaping @Sendable () async throws -> Void
    ) {
        let previousTask = playbackControlTask
        playbackControlTask = Task { [weak self] in
            _ = await previousTask?.value
            do {
                try await operation()
                guard let self else { return }
                if self.isAutomationPermissionDenied {
                    self.isAutomationPermissionDenied = false
                }
                if self.lastBridgeError != nil {
                    self.lastBridgeError = nil
                }
            } catch SpotifyBridgeError.automationPermissionDenied {
                Self.logger.error("Playback control '\(actionName, privacy: .public)' denied by Automation permission")
                self?.isAutomationPermissionDenied = true
                self?.lastBridgeError = nil
            } catch {
                Self.logger.error("Playback control '\(actionName, privacy: .public)' failed: \(error.localizedDescription, privacy: .public)")
                self?.lastBridgeError = error.localizedDescription
            }
        }
    }

    public func retryAutomationPermission() {
        monitor.refreshNow()
    }

    public func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            openURL(url)
        }
    }

    // MARK: - Lyrics & Offset Actions

    public func reloadCurrentLyrics() {
        guard let track = snapshot.track else { return }
        guard track.isMusicTrack else {
            lyricsTask?.cancel()
            lyricsTask = nil
            lyricsState = .notApplicable
            currentFrame = .empty
            stopRenderTimer()
            return
        }
        guard lyricsState.document?.isUserSelected == true else {
            fetchLyrics(for: track, forceRefresh: true)
            return
        }

        // Re-matching a manual choice means going back to automatic matching.
        let expectedTrackKey = track.cacheKey
        lyricsTask?.cancel()
        lyricsState = .loading
        stopRenderTimer()
        lyricsTask = Task { [weak self] in
            guard let self else { return }
            await self.lyricsService.clearUserSelection(for: track)
            guard !Task.isCancelled, self.activeTrackKey == expectedTrackKey else { return }
            self.fetchLyrics(for: track, forceRefresh: true)
        }
    }

    // MARK: - Manual Lyrics Search & Candidate Selection

    public func defaultCandidateSearchQuery() -> String {
        guard let track = snapshot.track else { return "" }
        let title = track.cleanedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = track.primaryArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        return [title, artist]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public func searchLyricsCandidates(query: String) {
        candidateSearchTask?.cancel()
        candidateSearchTask = nil
        candidateSearchGeneration &+= 1

        guard let track = snapshot.track, track.isMusicTrack else {
            if !candidateSearchResults.isEmpty { candidateSearchResults = [] }
            if isSearchingCandidates { isSearchingCandidates = false }
            if candidateSearchError != nil { candidateSearchError = nil }
            return
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if !candidateSearchResults.isEmpty { candidateSearchResults = [] }
            if isSearchingCandidates { isSearchingCandidates = false }
            if candidateSearchError != nil { candidateSearchError = nil }
            return
        }

        isSearchingCandidates = true
        candidateSearchError = nil

        let expectedTrackKey = track.cacheKey
        let expectedGeneration = candidateSearchGeneration
        let preference = settings.providerPreference

        candidateSearchTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.lyricsService.searchCandidates(
                query: trimmed,
                for: track,
                preference: preference
            )
            guard !Task.isCancelled,
                  self.candidateSearchGeneration == expectedGeneration,
                  self.activeTrackKey == expectedTrackKey
            else {
                return
            }

            self.isSearchingCandidates = false
            self.candidateSearchResults = outcome.candidates
            self.candidateSearchError = outcome.errorMessage
            self.candidateSearchTask = nil
        }
    }

    public func applyLyricsCandidate(_ candidate: LyricsSearchCandidate) async -> Bool {
        guard let track = snapshot.track, track.isMusicTrack else {
            return false
        }
        guard applyingCandidateID == nil else {
            return false
        }

        applyingCandidateID = candidate.id
        candidateSearchError = nil

        let context = CandidateApplyContext(
            track: track,
            searchGeneration: candidateSearchGeneration,
            offsetRevision: offsetRevision,
            shouldLoadSavedOffset: !hasResolvedOffsetForActiveTrack
        )
        let previousApply = latestCandidateApply
        let apply = Task { [weak self] () -> Bool in
            _ = await previousApply?.value
            guard let self else { return false }
            return await self.performCandidateApply(candidate, context: context)
        }
        latestCandidateApply = apply
        return await withTaskCancellationHandler {
            await apply.value
        } onCancel: {
            apply.cancel()
        }
    }

    /// State captured when the user clicked a candidate, before the choice waits for earlier ones.
    private struct CandidateApplyContext {
        let track: Track
        let searchGeneration: UInt64
        let offsetRevision: UInt64
        let shouldLoadSavedOffset: Bool
    }

    private func performCandidateApply(_ candidate: LyricsSearchCandidate, context: CandidateApplyContext) async -> Bool {
        let track = context.track
        let expectedTrackKey = track.cacheKey
        let expectedGeneration = context.searchGeneration
        let capturedOffsetRevision = context.offsetRevision
        let shouldLoadSavedOffset = context.shouldLoadSavedOffset

        // The automatic lookup keeps running until the chosen lyrics are ready, so a choice that
        // fails or is abandoned can never leave the lyrics stuck in `.loading`.
        do {
            let loadedOffset: TimeInterval?
            let document: LyricsDocument

            if shouldLoadSavedOffset {
                let priorOffsetSave = offsetSaveTask
                async let savedOffset: TimeInterval = {
                    _ = await priorOffsetSave?.value
                    return await lyricsService.loadUserOffset(for: track)
                }()
                async let selectedDoc = lyricsService.selectCandidate(candidate, for: track)
                let (offset, selected) = try await (savedOffset, selectedDoc)
                loadedOffset = offset
                document = selected
            } else {
                loadedOffset = nil
                document = try await lyricsService.selectCandidate(candidate, for: track)
            }

            if applyingCandidateID == candidate.id {
                applyingCandidateID = nil
            }
            // The choice is already saved for `track`. Closing the picker does not undo it;
            // only a track change makes it irrelevant to what is on screen.
            guard activeTrackKey == expectedTrackKey else {
                return false
            }

            lyricsTask?.cancel()
            lyricsTask = nil

            if let loadedOffset, offsetRevision == capturedOffsetRevision {
                userOffset = loadedOffset
                hasResolvedOffsetForActiveTrack = true
            }

            isShowingOfflineFallback = false
            lyricsState = .loaded(document, fromCache: false)
            recomputeCurrentFrame(force: true)
            await refreshCacheCount()
            return true
        } catch {
            if applyingCandidateID == candidate.id {
                applyingCandidateID = nil
            }
            if error is CancellationError {
                return false
            }
            guard activeTrackKey == expectedTrackKey,
                  candidateSearchGeneration == expectedGeneration
            else {
                return false
            }

            Self.logger.error(
                "Failed to apply lyrics candidate '\(candidate.id, privacy: .public)': \(error.localizedDescription, privacy: .public)"
            )
            let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            candidateSearchError = message.isEmpty ? L10n.LyricsPicker.applyError : message
            return false
        }
    }

    public func clearCandidateSearch() {
        candidateSearchTask?.cancel()
        candidateSearchTask = nil
        candidateSearchGeneration &+= 1
        if !candidateSearchResults.isEmpty {
            candidateSearchResults = []
        }
        if isSearchingCandidates {
            isSearchingCandidates = false
        }
        if applyingCandidateID != nil {
            applyingCandidateID = nil
        }
        if candidateSearchError != nil {
            candidateSearchError = nil
        }
    }

    /// Offset change for one click on the offset stepper: 0.1s, or 0.5s while ⇧ is held.
    public static let fineOffsetStep: TimeInterval = 0.1
    public static let coarseOffsetStep: TimeInterval = 0.5

    public static func offsetStep(for modifiers: NSEvent.ModifierFlags) -> TimeInterval {
        modifiers.contains(.shift) ? coarseOffsetStep : fineOffsetStep
    }

    public func adjustOffset(by delta: TimeInterval) {
        guard let track = snapshot.track, track.isMusicTrack else { return }
        let updated = ((userOffset + delta) * 100).rounded() / 100
        userOffset = min(15, max(-15, updated))
        offsetRevision &+= 1
        hasResolvedOffsetForActiveTrack = true
        recomputeCurrentFrame(force: true)
        persistUserOffset(userOffset, for: track)
    }

    public func resetOffset() {
        guard let track = snapshot.track, track.isMusicTrack else { return }
        userOffset = 0
        offsetRevision &+= 1
        hasResolvedOffsetForActiveTrack = true
        recomputeCurrentFrame(force: true)
        persistUserOffset(0, for: track)
    }

    private func persistUserOffset(_ offset: TimeInterval, for track: Track) {
        if let existing = pendingOffsetSave, existing.track.cacheKey != track.cacheKey {
            flushPendingOffsetSave()
        }
        pendingOffsetSave = PendingOffsetSave(offset: offset, track: track)
        offsetDebounceTask?.cancel()
        let delay = offsetSaveDebounceNanoseconds
        offsetDebounceTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled else { return }
            self?.flushPendingOffsetSave()
        }
    }

    public func flushPendingOffsetSave() {
        offsetDebounceTask?.cancel()
        offsetDebounceTask = nil
        guard let pending = pendingOffsetSave else { return }
        pendingOffsetSave = nil
        let previousTask = offsetSaveTask
        offsetSaveTask = Task { [lyricsService] in
            _ = await previousTask?.value
            await lyricsService.saveUserOffset(pending.offset, for: pending.track)
        }
    }

    @discardableResult
    public func importLocalLRC(from fileURL: URL) async -> Bool {
        guard let track = snapshot.track, track.isMusicTrack else {
            return false
        }

        let expectedTrackKey = track.cacheKey
        let capturedOffsetRevision = offsetRevision
        let shouldLoadSavedOffset = !hasResolvedOffsetForActiveTrack

        let didAccess = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let data = try Data(contentsOf: fileURL)
            let rawText = LRCParser.decodeText(from: data)
            let doc = try await lyricsService.importLocalLRC(rawText, for: track)
            guard activeTrackKey == expectedTrackKey else {
                return false
            }

            lyricsTask?.cancel()
            lyricsTask = nil

            if shouldLoadSavedOffset {
                _ = await offsetSaveTask?.value
                let savedOffset = await lyricsService.loadUserOffset(for: track)
                guard activeTrackKey == expectedTrackKey else {
                    return false
                }
                if offsetRevision == capturedOffsetRevision {
                    userOffset = savedOffset
                    hasResolvedOffsetForActiveTrack = true
                }
            }

            isShowingOfflineFallback = false
            lyricsState = .loaded(doc, fromCache: false)
            recomputeCurrentFrame(force: true)
            await refreshCacheCount()
            showHUDToast(symbolName: "doc.text.fill", text: L10n.FullLyrics.importedToast)
            return true
        } catch {
            Self.logger.error("Failed to import local LRC from \(fileURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            showHUDToast(symbolName: "exclamationmark.triangle.fill", text: L10n.FullLyrics.importFailed)
            return false
        }
    }

    @discardableResult
    public func exportCurrentLRC(to destinationURL: URL) -> Bool {
        guard let document = lyricsState.document, !document.lines.isEmpty else {
            return false
        }
        let lrcText = lyricsService.exportLRC(document)
        guard !lrcText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }

        let didAccess = destinationURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                destinationURL.stopAccessingSecurityScopedResource()
            }
        }

        do {
            try Data(lrcText.utf8).write(to: destinationURL, options: .atomic)
            showHUDToast(symbolName: "square.and.arrow.up", text: L10n.FullLyrics.exportedToast)
            return true
        } catch {
            Self.logger.error("Failed to export LRC to \(destinationURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            showHUDToast(symbolName: "exclamationmark.triangle.fill", text: L10n.FullLyrics.exportFailed)
            return false
        }
    }

    public func clearLyricsCache() {
        Task { [weak self] in
            guard let self else { return }
            await self.lyricsService.clearCache()
            await self.refreshCacheCount()
            if let track = self.snapshot.track, track.isMusicTrack {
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

    public func openFullLyricsWindow() {
        onOpenFullLyrics?()
    }

    public func openOnboardingWindow() {
        onOpenOnboarding?()
    }

    public func completeOnboarding() {
        settings.hasCompletedOnboarding = true
        flushPendingSettingsSave()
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

    // MARK: - Style Presets & Launch at Login

    public func applyStylePreset(_ preset: LyricsStylePreset) {
        settings.apply(preset: preset)
    }

    public func restoreDefaultAppearance() {
        settings.restoreDefaultAppearance()
    }

    public func refreshLaunchAtLoginStatus() {
        let updated = launchAtLoginService.status()
        // Observation notifies on every assignment, so only write real changes.
        if launchAtLoginStatus != updated {
            launchAtLoginStatus = updated
        }
        if updated == .enabled, lastLaunchAtLoginError != nil {
            lastLaunchAtLoginError = nil
        }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        lastLaunchAtLoginError = nil
        do {
            launchAtLoginStatus = try launchAtLoginService.setEnabled(enabled)
        } catch {
            Self.logger.error(
                "Failed to set Launch at Login to \(enabled, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            lastLaunchAtLoginError = error.localizedDescription
            launchAtLoginStatus = launchAtLoginService.status()
        }
    }

    public func openLoginItemsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            openURL(url)
        }
    }

    // MARK: - Software Update

    public var updateState: UpdateUIState { updates.state }
    public var currentVersion: SemanticVersion { updates.currentVersion }

    public func checkForUpdates(silent: Bool = false) {
        updates.check(silent: silent)
    }

    public func installUpdate(_ release: ReleaseInfo) {
        updates.install(release)
    }

    public func dismissUpdateError() {
        updates.dismissError()
    }

    public func openReleasePage(_ url: URL) {
        openURL(url)
    }

    public func openReleasesPage() {
        openURL(updates.releasesPageURL)
    }

    // MARK: - Internal State Machine

    private func handleNetworkPathChange(isSatisfied: Bool) {
        let wasSatisfied = lastNetworkSatisfied
        lastNetworkSatisfied = isSatisfied

        var needsRetry = isShowingOfflineFallback
        if case .failed = lyricsState {
            needsRetry = true
        }
        guard isSatisfied,
              wasSatisfied == false,
              needsRetry,
              let track = snapshot.track,
              track.isMusicTrack
        else {
            return
        }

        Self.logger.info("Network connectivity restored; retrying lyrics fetch for '\(track.name, privacy: .private)'")
        fetchLyrics(for: track, forceRefresh: false, keepsCurrentLyrics: isShowingOfflineFallback)
    }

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
            let nextTrackKey = newSnapshot.track?.cacheKey
            if nextTrackKey != previousTrackKey {
                flushPendingOffsetSave()
            }

            snapshot = newSnapshot
            positionEstimator.update(with: newSnapshot, at: now())

            if !isBaseOverlayVisible && isOptionKeyPressed {
                isOptionKeyPressed = false
            }
            clearCursorDodgingIfNeeded()

            if let track = newSnapshot.track {
                let newKey = track.cacheKey
                if newKey != previousTrackKey {
                    activeTrackKey = newKey
                    clearCandidateSearch()
                    currentFrame = .empty
                    userOffset = 0
                    offsetRevision &+= 1
                    hasResolvedOffsetForActiveTrack = false

                    if track.isMusicTrack {
                        fetchLyrics(for: track, forceRefresh: false)
                    } else {
                        lyricsTask?.cancel()
                        lyricsTask = nil
                        lyricsState = .notApplicable
                        stopRenderTimer()
                    }
                } else {
                    recomputeCurrentFrame(force: newSnapshot.status != .playing)
                }
            } else {
                activeTrackKey = nil
                clearCandidateSearch()
                lyricsTask?.cancel()
                lyricsTask = nil
                lyricsState = .idle
                currentFrame = .empty
                userOffset = 0
                offsetRevision &+= 1
                hasResolvedOffsetForActiveTrack = false
                stopRenderTimer()
            }

            onOverlayVisibilityNeeded?()
        }
    }

    /// - Parameter keepsCurrentLyrics: Leaves the lyrics on screen until the lookup has an answer.
    private func fetchLyrics(for track: Track, forceRefresh: Bool, keepsCurrentLyrics: Bool = false) {
        lyricsTask?.cancel()
        isShowingOfflineFallback = false

        guard track.isMusicTrack else {
            lyricsTask = nil
            lyricsState = .notApplicable
            currentFrame = .empty
            stopRenderTimer()
            return
        }

        if !keepsCurrentLyrics {
            lyricsState = .loading
            stopRenderTimer()
        }

        let preference = settings.providerPreference
        let capturedOffsetRevision = offsetRevision
        let shouldLoadSavedOffset = !hasResolvedOffsetForActiveTrack
        let expectedTrackKey = track.cacheKey
        let priorOffsetSave = offsetSaveTask

        lyricsTask = Task { [weak self] in
            guard let self else { return }

            if shouldLoadSavedOffset {
                _ = await priorOffsetSave?.value
                let savedOffset = await self.lyricsService.loadUserOffset(for: track)
                guard !Task.isCancelled, self.activeTrackKey == expectedTrackKey else { return }
                if self.offsetRevision == capturedOffsetRevision {
                    self.userOffset = savedOffset
                    self.hasResolvedOffsetForActiveTrack = true
                }
            }

            let result = await self.lyricsService.fetchLyrics(
                for: track,
                preference: preference,
                forceRefresh: forceRefresh,
                showMeanwhile: { [weak self] cached in
                    await self?.showCachedLyricsWhileSearching(cached, expectedTrackKey: expectedTrackKey)
                }
            )
            guard !Task.isCancelled, self.activeTrackKey == expectedTrackKey else { return }

            self.isShowingOfflineFallback = result.isOfflineFallback
            switch result.status {
            case let .found(doc, fromCache):
                self.lyricsState = .loaded(doc, fromCache: fromCache)
            case .notFound:
                self.lyricsState = .notFound
            case let .failed(message):
                self.lyricsState = .failed(message)
            }

            self.recomputeCurrentFrame(force: true)
            await self.refreshCacheCount()
        }
    }

    private func showCachedLyricsWhileSearching(_ document: LyricsDocument, expectedTrackKey: String) {
        guard !Task.isCancelled, activeTrackKey == expectedTrackKey else { return }
        lyricsState = .loaded(document, fromCache: true)
        recomputeCurrentFrame(force: true)
    }

    private func recomputeCurrentFrame(force: Bool) {
        guard let document = lyricsState.document else {
            if currentFrame != .empty {
                currentFrame = .empty
            }
            stopRenderTimer()
            return
        }

        let currentTime = now()
        let position = positionEstimator.position(at: currentTime)
        let nextFrame = LyricsSyncEngine.resolve(
            document: document,
            at: position,
            userOffset: effectiveLyricsOffset,
            trackDuration: snapshot.track?.duration ?? 0
        )

        if force
            || nextFrame.currentIndex != currentFrame.currentIndex
            || nextFrame.currentLine != currentFrame.currentLine
            || nextFrame.nextLine != currentFrame.nextLine
            || nextFrame.nextTransitionTime != currentFrame.nextTransitionTime
        {
            currentFrame = nextFrame
        }

        scheduleNextTransitionTimer(
            at: currentTime,
            nextTransitionTime: nextFrame.nextTransitionTime
        )
    }

    private func scheduleNextTransitionTimer(
        at currentTime: Date,
        nextTransitionTime: TimeInterval?
    ) {
        stopRenderTimer()

        guard snapshot.status == .playing,
              shouldTrackLiveLyrics,
              lyricsState.document?.kind == .synced,
              let nextTransitionTime,
              let timeUntilTransition = positionEstimator.timeUntil(position: nextTransitionTime, from: currentTime)
        else {
            return
        }

        let delay = max(0.015, timeUntilTransition)
        scheduledRenderTimerInterval = delay

        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.renderTimer = nil
                self.scheduledRenderTimerInterval = nil
                self.recomputeCurrentFrame(force: false)
            }
        }
        timer.tolerance = 0.015
        RunLoop.main.add(timer, forMode: .common)
        renderTimer = timer
    }

    private func stopRenderTimer() {
        renderTimer?.invalidate()
        renderTimer = nil
        scheduledRenderTimerInterval = nil
    }

    private func clearCursorDodgingIfNeeded() {
        if isCursorDodging && (isInteractiveMode || !isBaseOverlayVisible) {
            isCursorDodging = false
        }
    }

    private static func computeShouldTrackLiveLyrics(
        settings: AppSettings,
        snapshot: PlaybackSnapshot,
        isSettingsWindowOpen: Bool,
        settingsForceOverlayPreview: Bool,
        isFullLyricsWindowOpen: Bool
    ) -> Bool {
        computeBaseOverlayVisible(
            settings: settings,
            snapshot: snapshot,
            isSettingsWindowOpen: isSettingsWindowOpen,
            settingsForceOverlayPreview: settingsForceOverlayPreview
        ) || settings.showInMenuBar || isFullLyricsWindowOpen
    }

    private static func computeBaseOverlayVisible(
        settings: AppSettings,
        snapshot: PlaybackSnapshot,
        isSettingsWindowOpen: Bool,
        settingsForceOverlayPreview: Bool
    ) -> Bool {
        if isSettingsWindowOpen && settingsForceOverlayPreview {
            return true
        }
        guard settings.isOverlayVisible else { return false }
        if !settings.isClickThroughLocked {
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
}
