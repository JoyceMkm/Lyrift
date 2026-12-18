import AppKit
import Foundation
import LyriftCore
import Network
import Observation
import os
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

public enum UpdateUIState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(String)
    case available(ReleaseInfo)
    case installing(ReleaseInfo, UpdateInstallStage)
    case failed(String)
}

/// Injectable network connectivity observer used for auto-retrying failed lyrics fetches on reconnect.
public protocol NetworkPathMonitoring: AnyObject, Sendable {
    func start(onStatusChange: @escaping @Sendable (Bool) -> Void)
    func stop()
}

/// Live `NWPathMonitor` implementation on a dedicated utility queue.
public final class NWNetworkPathMonitor: NetworkPathMonitoring, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.lyrift.network.pathmonitor", qos: .utility)
    private let monitorLock = OSAllocatedUnfairLock<NWPathMonitor?>(initialState: nil)

    public init() {}

    public func start(onStatusChange: @escaping @Sendable (Bool) -> Void) {
        let newMonitor = NWPathMonitor()
        newMonitor.pathUpdateHandler = { path in
            onStatusChange(path.status == .satisfied)
        }

        let previous = monitorLock.withLock { current -> NWPathMonitor? in
            let old = current
            current = newMonitor
            return old
        }
        previous?.cancel()
        newMonitor.start(queue: queue)
    }

    public func stop() {
        let existing = monitorLock.withLock { current -> NWPathMonitor? in
            let old = current
            current = nil
            return old
        }
        existing?.cancel()
    }
}

private struct UpdateCheckRequest {
    let id: UInt64
    var isSilent: Bool
}

@MainActor
@Observable
public final class AppModel {
    private static let logger = Logger(subsystem: "com.lyrift.app", category: "AppModel")

    public static let defaultSettingsSaveDebounceNanoseconds: UInt64 = 250_000_000
    public static let defaultInitialUpdateCheckDelayNanoseconds: UInt64 = 4_000_000_000
    public static let defaultPeriodicUpdateCheckIntervalNanoseconds: UInt64 = 24 * 60 * 60 * 1_000_000_000

    public var settings: AppSettings {
        didSet {
            guard oldValue != settings else { return }

            let wasVisible = Self.computeBaseOverlayVisible(
                settings: oldValue,
                snapshot: snapshot,
                isSettingsWindowOpen: isSettingsWindowOpen
            )
            let isVisible = isBaseOverlayVisible

            scheduleDebouncedSettingsSave()
            onSettingsChanged?(settings)

            if oldValue.providerPreference != settings.providerPreference,
               let track = snapshot.track,
               track.isMusicTrack,
               lyricsState.document?.isUserSelected != true
            {
                fetchLyrics(for: track, forceRefresh: true)
            }

            if oldValue.autoCheckUpdates != settings.autoCheckUpdates, isStarted {
                reschedulePeriodicUpdateChecks(immediateLaunchDelay: false)
            }

            if !isVisible && isOptionKeyPressed {
                isOptionKeyPressed = false
            }

            if !wasVisible && isVisible {
                recomputeCurrentFrame(force: true)
            } else if wasVisible && !isVisible {
                stopRenderTimer()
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
    public private(set) var lastCheckedReleaseURL: URL?
    public private(set) var launchAtLoginStatus: LaunchAtLoginStatus
    public private(set) var lastLaunchAtLoginError: String?
    public private(set) var candidateSearchResults: [LyricsSearchCandidate] = []
    public private(set) var isSearchingCandidates = false
    public private(set) var applyingCandidateID: String?
    public private(set) var candidateSearchError: String?

    public var isLaunchAtLoginEnabled: Bool {
        launchAtLoginStatus == .enabled
    }

    public var currentVersion: SemanticVersion {
        currentVersionProvider()
    }

    public var releasesPageURL: URL {
        lastCheckedReleaseURL ?? UpdateService.defaultReleasesURL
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
            guard oldValue != isSettingsWindowOpen else { return }
            let wasVisible = Self.computeBaseOverlayVisible(
                settings: settings,
                snapshot: snapshot,
                isSettingsWindowOpen: oldValue
            )
            let isVisible = isBaseOverlayVisible

            if !isVisible && isOptionKeyPressed {
                isOptionKeyPressed = false
            }

            if !wasVisible && isVisible {
                recomputeCurrentFrame(force: true)
            } else if wasVisible && !isVisible {
                stopRenderTimer()
            }

            if isSettingsWindowOpen {
                refreshLaunchAtLoginStatus()
            }

            onOverlayVisibilityNeeded?()
        }
    }

    /// Whether the overlay should be displayed independent of temporary `⌥` Option interaction.
    /// Holding `⌥` must NEVER force-show the overlay when Spotify is closed/stopped or overlay is hidden.
    public var isBaseOverlayVisible: Bool {
        Self.computeBaseOverlayVisible(
            settings: settings,
            snapshot: snapshot,
            isSettingsWindowOpen: isSettingsWindowOpen
        )
    }

    public var isInteractiveMode: Bool {
        !settings.isClickThroughLocked || (isOptionKeyPressed && isBaseOverlayVisible)
    }

    public var shouldDisplayOverlay: Bool {
        isBaseOverlayVisible
    }

    /// Callbacks wired by `AppDelegate` to synchronize `NSPanel` window behavior.
    public var onSettingsChanged: ((AppSettings) -> Void)?
    public var onInteractionModeChanged: (() -> Void)?
    public var onOverlayVisibilityNeeded: (() -> Void)?
    public var onResetOverlayPosition: (() -> Void)?
    public var onOpenSettings: (() -> Void)?

    /// Exposed internally for deterministic event-driven timer verification in unit tests.
    internal var isRenderTimerScheduled: Bool { renderTimer != nil }
    internal private(set) var scheduledRenderTimerInterval: TimeInterval?

    private let monitor: SpotifyPlaybackMonitor
    private let lyricsService: LyricsService
    private let updateService: UpdateService
    private let updateInstaller: UpdateInstaller
    private let networkMonitor: any NetworkPathMonitoring
    private let launchAtLoginService: any LaunchAtLoginControlling
    private let userDefaults: UserDefaults
    private let settingsSaveDebounceNanoseconds: UInt64
    private let initialUpdateCheckDelayNanoseconds: UInt64
    private let periodicUpdateCheckIntervalNanoseconds: UInt64
    private let now: @Sendable () -> Date
    private let currentVersionProvider: @Sendable () -> SemanticVersion
    private let updateTargetAppURL: URL
    private let terminateApp: @MainActor () -> Void
    private let openURL: @MainActor (URL) -> Void

    private var isStarted = false
    private var monitorTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var candidateSearchTask: Task<Void, Never>?
    private var updateTask: Task<Void, Never>?
    private var periodicUpdateTask: Task<Void, Never>?
    private var cacheCountTask: Task<Void, Never>?
    private var settingsSaveTask: Task<Void, Never>?
    private var offsetSaveTask: Task<Void, Never>?
    private var hasPendingSettingsSave = false
    private var renderTimer: Timer?
    private var positionEstimator = PlaybackPositionEstimator()
    private var activeTrackKey: String?
    private var inFlightUpdateCheck: UpdateCheckRequest?
    private var updateCheckCounter: UInt64 = 0
    private var candidateSearchGeneration: UInt64 = 0
    /// The most recent manual lyrics choice; each new choice waits for it so choices are saved and
    /// shown in click order, even when the picker was closed and reopened in between.
    private var latestCandidateApply: Task<Bool, Never>?
    private var offsetRevision: UInt64 = 0
    private var hasResolvedOffsetForActiveTrack = false
    private var lastNetworkSatisfied: Bool?

    public init(
        monitor: SpotifyPlaybackMonitor = SpotifyPlaybackMonitor(),
        lyricsService: LyricsService = LyricsService(),
        updateService: UpdateService = UpdateService(),
        updateInstaller: UpdateInstaller = UpdateInstaller(),
        networkMonitor: any NetworkPathMonitoring = NWNetworkPathMonitor(),
        launchAtLoginService: any LaunchAtLoginControlling = SystemLaunchAtLoginService(),
        userDefaults: UserDefaults = .standard,
        settingsSaveDebounceNanoseconds: UInt64 = AppModel.defaultSettingsSaveDebounceNanoseconds,
        initialUpdateCheckDelayNanoseconds: UInt64 = AppModel.defaultInitialUpdateCheckDelayNanoseconds,
        periodicUpdateCheckIntervalNanoseconds: UInt64 = AppModel.defaultPeriodicUpdateCheckIntervalNanoseconds,
        now: @escaping @Sendable () -> Date = PlaybackClock.now,
        currentVersionProvider: @escaping @Sendable () -> SemanticVersion = AppModel.defaultBundleVersion,
        updateTargetAppURL: URL = Bundle.main.bundleURL,
        terminateApp: @escaping @MainActor () -> Void = { NSApplication.shared.terminate(nil) },
        openURL: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        self.userDefaults = userDefaults
        self.settings = AppSettings.load(from: userDefaults)
        self.monitor = monitor
        self.lyricsService = lyricsService
        self.updateService = updateService
        self.updateInstaller = updateInstaller
        self.networkMonitor = networkMonitor
        self.launchAtLoginService = launchAtLoginService
        self.launchAtLoginStatus = launchAtLoginService.status()
        self.settingsSaveDebounceNanoseconds = settingsSaveDebounceNanoseconds
        self.initialUpdateCheckDelayNanoseconds = initialUpdateCheckDelayNanoseconds
        self.periodicUpdateCheckIntervalNanoseconds = periodicUpdateCheckIntervalNanoseconds
        self.now = now
        self.currentVersionProvider = currentVersionProvider
        self.updateTargetAppURL = updateTargetAppURL
        self.terminateApp = terminateApp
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

        reschedulePeriodicUpdateChecks(immediateLaunchDelay: true)
    }

    public func stop() {
        isStarted = false

        monitorTask?.cancel()
        monitorTask = nil
        lyricsTask?.cancel()
        lyricsTask = nil
        clearCandidateSearch()
        updateTask?.cancel()
        updateTask = nil
        inFlightUpdateCheck = nil
        periodicUpdateTask?.cancel()
        periodicUpdateTask = nil
        cacheCountTask?.cancel()
        cacheCountTask = nil

        networkMonitor.stop()
        lastNetworkSatisfied = nil

        flushPendingSettingsSave()
        stopRenderTimer()
        monitor.stop()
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

    private func performPlaybackControl(
        _ actionName: String,
        operation: @escaping @Sendable () async throws -> Void
    ) {
        Task { [weak self] in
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
                async let savedOffset = lyricsService.loadUserOffset(for: track)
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
        let previousTask = offsetSaveTask
        offsetSaveTask = Task { [lyricsService] in
            _ = await previousTask?.value
            await lyricsService.saveUserOffset(offset, for: track)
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

    public func checkForUpdates(silent: Bool = false) {
        if case .installing = updateState { return }

        if var inFlight = inFlightUpdateCheck {
            // Never restart a check that is already running: a background check must not cancel the
            // one the user started, and a user check simply takes over the running background one.
            if !silent && inFlight.isSilent {
                inFlight.isSilent = false
                inFlightUpdateCheck = inFlight
                updateState = .checking
            }
            return
        }

        updateTask?.cancel()
        updateCheckCounter &+= 1
        let checkID = updateCheckCounter
        inFlightUpdateCheck = UpdateCheckRequest(id: checkID, isSilent: silent)

        if !silent {
            updateState = .checking
        }

        let current = currentVersion
        updateTask = Task { [weak self] in
            guard let self else { return }
            let outcome: Result<UpdateCheckResult, Error>
            do {
                outcome = .success(try await self.updateService.checkForUpdates(
                    currentVersion: current,
                    repository: UpdateService.defaultRepository
                ))
            } catch {
                outcome = .failure(error)
            }

            guard let request = self.inFlightUpdateCheck, request.id == checkID else { return }
            self.inFlightUpdateCheck = nil
            guard !Task.isCancelled else { return }

            switch outcome {
            case .success(.updateAvailable(let release)):
                self.lastCheckedReleaseURL = release.htmlURL
                self.updateState = .available(release)
            case .success(.upToDate(_, let latest)):
                if !request.isSilent {
                    self.updateState = .upToDate("v\(latest.description)")
                }
            case .failure(let error):
                Self.logger.error("Update check failed: \(error.localizedDescription, privacy: .public)")
                if !request.isSilent {
                    self.updateState = .failed(error.localizedDescription)
                }
            }
        }
    }

    public func installUpdate(_ release: ReleaseInfo) {
        if case .installing = updateState { return }
        lastCheckedReleaseURL = release.htmlURL

        guard release.canAutoInstall else {
            openReleasePage(release.htmlURL)
            return
        }

        updateTask?.cancel()
        inFlightUpdateCheck = nil
        updateState = .installing(release, .downloading(progress: 0))

        let targetAppURL = updateTargetAppURL
        updateTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.updateInstaller.installUpdate(
                    release: release,
                    targetAppURL: targetAppURL
                ) { [weak self] stage in
                    Task { @MainActor [weak self] in
                        self?.updateState = .installing(release, stage)
                    }
                }
                guard !Task.isCancelled else { return }
                // Detached swap helper is now waiting for this process to exit.
                self.terminateApp()
            } catch {
                guard !Task.isCancelled else { return }
                Self.logger.error("Update installation failed: \(error.localizedDescription, privacy: .public)")
                self.updateState = .failed(error.localizedDescription)
            }
        }
    }

    public func dismissUpdateError() {
        if case .failed = updateState {
            updateState = .idle
        }
    }

    public func openReleasePage(_ url: URL) {
        openURL(url)
    }

    public func openReleasesPage() {
        openURL(releasesPageURL)
    }

    private func reschedulePeriodicUpdateChecks(immediateLaunchDelay: Bool) {
        periodicUpdateTask?.cancel()
        periodicUpdateTask = nil

        guard isStarted, settings.autoCheckUpdates else { return }

        let initialDelay = immediateLaunchDelay
            ? initialUpdateCheckDelayNanoseconds
            : periodicUpdateCheckIntervalNanoseconds
        let repeatInterval = periodicUpdateCheckIntervalNanoseconds

        periodicUpdateTask = Task { [weak self] in
            if initialDelay > 0 {
                try? await Task.sleep(nanoseconds: initialDelay)
            }
            guard !Task.isCancelled, let self else { return }
            if self.settings.autoCheckUpdates {
                self.checkForUpdates(silent: true)
            }

            while !Task.isCancelled {
                if repeatInterval > 0 {
                    try? await Task.sleep(nanoseconds: repeatInterval)
                }
                guard !Task.isCancelled else { break }
                if self.settings.autoCheckUpdates {
                    self.checkForUpdates(silent: true)
                }
            }
        }
    }

    // MARK: - Internal State Machine

    private func handleNetworkPathChange(isSatisfied: Bool) {
        let wasSatisfied = lastNetworkSatisfied
        lastNetworkSatisfied = isSatisfied

        guard isSatisfied,
              wasSatisfied == false,
              case .failed = lyricsState,
              let track = snapshot.track,
              track.isMusicTrack
        else {
            return
        }

        Self.logger.info("Network connectivity restored; retrying failed lyrics fetch for '\(track.name, privacy: .private)'")
        fetchLyrics(for: track, forceRefresh: false)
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
            snapshot = newSnapshot
            positionEstimator.update(with: newSnapshot, at: now())

            if !isBaseOverlayVisible && isOptionKeyPressed {
                isOptionKeyPressed = false
            }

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

    private func fetchLyrics(for track: Track, forceRefresh: Bool) {
        lyricsTask?.cancel()

        guard track.isMusicTrack else {
            lyricsTask = nil
            lyricsState = .notApplicable
            currentFrame = .empty
            stopRenderTimer()
            return
        }

        lyricsState = .loading
        stopRenderTimer()

        let preference = settings.providerPreference
        let capturedOffsetRevision = offsetRevision
        let shouldLoadSavedOffset = !hasResolvedOffsetForActiveTrack
        let expectedTrackKey = track.cacheKey

        lyricsTask = Task { [weak self] in
            guard let self else { return }

            let loadedOffset: TimeInterval?
            let result: LyricsFetchResult

            if shouldLoadSavedOffset {
                async let savedOffset = self.lyricsService.loadUserOffset(for: track)
                async let fetchResult = self.lyricsService.fetchLyrics(
                    for: track,
                    preference: preference,
                    forceRefresh: forceRefresh
                )
                let (offset, fetch) = await (savedOffset, fetchResult)
                loadedOffset = offset
                result = fetch
            } else {
                loadedOffset = nil
                result = await self.lyricsService.fetchLyrics(
                    for: track,
                    preference: preference,
                    forceRefresh: forceRefresh
                )
            }

            guard !Task.isCancelled, self.activeTrackKey == expectedTrackKey else { return }

            if let loadedOffset, self.offsetRevision == capturedOffsetRevision {
                self.userOffset = loadedOffset
                self.hasResolvedOffsetForActiveTrack = true
            }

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
            userOffset: userOffset + LyricsSyncEngine.defaultDisplayLeadTime,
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
              shouldDisplayOverlay,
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

    private static func computeBaseOverlayVisible(
        settings: AppSettings,
        snapshot: PlaybackSnapshot,
        isSettingsWindowOpen: Bool
    ) -> Bool {
        if isSettingsWindowOpen {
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
