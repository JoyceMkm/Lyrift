import Foundation
import LyriftCore
import Observation
import OSLog

public enum UpdateUIState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(String)
    case available(ReleaseInfo)
    case installing(ReleaseInfo, UpdateInstallStage)
    case failed(String)
}

private struct UpdateCheckRequest {
    let id: UInt64
    var isSilent: Bool
}

/// Checks for new releases, on demand and in the background, and installs them.
@MainActor
@Observable
final class UpdateController {
    private static let logger = Logger(subsystem: "com.lyrift.app", category: "UpdateController")

    private(set) var state: UpdateUIState = .idle

    private let service: UpdateService
    private let installer: UpdateInstaller
    private let currentVersionProvider: @Sendable () -> SemanticVersion
    private let targetAppURL: URL
    private let initialCheckDelayNanoseconds: UInt64
    private let checkIntervalNanoseconds: UInt64
    private let terminateApp: @MainActor () -> Void
    private let openURL: @MainActor (URL) -> Void

    private var lastCheckedReleaseURL: URL?
    private var updateTask: Task<Void, Never>?
    private var automaticCheckTask: Task<Void, Never>?
    private var inFlightCheck: UpdateCheckRequest?
    private var checkCounter: UInt64 = 0

    init(
        service: UpdateService,
        installer: UpdateInstaller,
        currentVersionProvider: @escaping @Sendable () -> SemanticVersion,
        targetAppURL: URL,
        initialCheckDelayNanoseconds: UInt64,
        checkIntervalNanoseconds: UInt64,
        terminateApp: @escaping @MainActor () -> Void,
        openURL: @escaping @MainActor (URL) -> Void
    ) {
        self.service = service
        self.installer = installer
        self.currentVersionProvider = currentVersionProvider
        self.targetAppURL = targetAppURL
        self.initialCheckDelayNanoseconds = initialCheckDelayNanoseconds
        self.checkIntervalNanoseconds = checkIntervalNanoseconds
        self.terminateApp = terminateApp
        self.openURL = openURL
    }

    var currentVersion: SemanticVersion {
        currentVersionProvider()
    }

    var releasesPageURL: URL {
        lastCheckedReleaseURL ?? UpdateService.defaultReleasesURL
    }

    func stop() {
        updateTask?.cancel()
        updateTask = nil
        inFlightCheck = nil
        automaticCheckTask?.cancel()
        automaticCheckTask = nil
    }

    func check(silent: Bool) {
        if case .installing = state { return }

        if var inFlight = inFlightCheck {
            // Never restart a check that is already running: a background check must not cancel the
            // one the user started, and a user check simply takes over the running background one.
            if !silent && inFlight.isSilent {
                inFlight.isSilent = false
                inFlightCheck = inFlight
                state = .checking
            }
            return
        }

        updateTask?.cancel()
        checkCounter &+= 1
        let checkID = checkCounter
        inFlightCheck = UpdateCheckRequest(id: checkID, isSilent: silent)

        if !silent {
            state = .checking
        }

        let current = currentVersion
        updateTask = Task { [weak self] in
            guard let self else { return }
            let outcome: Result<UpdateCheckResult, Error>
            do {
                outcome = .success(try await self.service.checkForUpdates(
                    currentVersion: current,
                    repository: UpdateService.defaultRepository
                ))
            } catch {
                outcome = .failure(error)
            }

            guard let request = self.inFlightCheck, request.id == checkID else { return }
            self.inFlightCheck = nil
            guard !Task.isCancelled else { return }

            switch outcome {
            case .success(.updateAvailable(let release)):
                self.lastCheckedReleaseURL = release.htmlURL
                self.state = .available(release)
            case .success(.upToDate(_, let latest)):
                if !request.isSilent {
                    self.state = .upToDate("v\(latest.description)")
                }
            case .failure(let error):
                Self.logger.error("Update check failed: \(error.localizedDescription, privacy: .public)")
                if !request.isSilent {
                    self.state = .failed(error.localizedDescription)
                }
            }
        }
    }

    func install(_ release: ReleaseInfo) {
        if case .installing = state { return }
        lastCheckedReleaseURL = release.htmlURL

        guard release.canAutoInstall else {
            openURL(release.htmlURL)
            return
        }

        updateTask?.cancel()
        inFlightCheck = nil
        state = .installing(release, .downloading(progress: 0))

        let targetAppURL = targetAppURL
        updateTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.installer.installUpdate(
                    release: release,
                    targetAppURL: targetAppURL
                ) { [weak self] stage in
                    Task { @MainActor [weak self] in
                        // A stage reported just before the installation failed must not hide the failure.
                        guard let self, case .installing = self.state else { return }
                        self.state = .installing(release, stage)
                    }
                }
                guard !Task.isCancelled else { return }
                // Detached swap helper is now waiting for this process to exit.
                self.terminateApp()
            } catch {
                guard !Task.isCancelled else { return }
                Self.logger.error("Update installation failed: \(error.localizedDescription, privacy: .public)")
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    func dismissError() {
        if case .failed = state {
            state = .idle
        }
    }

    /// Starts or stops background checks. The first one runs shortly after launch, or after a full interval
    /// when the user has just turned them on.
    func setAutomaticChecks(enabled: Bool, isLaunch: Bool) {
        automaticCheckTask?.cancel()
        automaticCheckTask = nil
        guard enabled else { return }

        let interval = checkIntervalNanoseconds
        var delay = isLaunch ? initialCheckDelayNanoseconds : interval
        automaticCheckTask = Task { [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled, let self else { return }
                self.check(silent: true)
                delay = interval
            }
        }
    }
}
