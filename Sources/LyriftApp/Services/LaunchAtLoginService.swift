import Foundation
import OSLog
import ServiceManagement

public enum LaunchAtLoginStatus: Equatable, Sendable {
    case enabled
    case disabled
    case requiresApproval
    case unavailable
}

public protocol LaunchAtLoginControlling: Sendable {
    func status() -> LaunchAtLoginStatus
    func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginStatus
}

/// Native macOS Launch-at-Login controller backed by `SMAppService.mainApp`.
/// Cleanly degrades to `.unavailable` when executed outside a `.app` bundle (e.g. `swift run`).
public struct SystemLaunchAtLoginService: LaunchAtLoginControlling, Sendable {
    private static let logger = Logger(subsystem: "com.lyrift.app", category: "LaunchAtLogin")

    private let bundleURL: URL

    public init(bundleURL: URL = Bundle.main.bundleURL) {
        self.bundleURL = bundleURL
    }

    private var isBundledApp: Bool {
        bundleURL.pathExtension.lowercased() == "app"
    }

    public func status() -> LaunchAtLoginStatus {
        guard isBundledApp else { return .unavailable }
        return Self.mapStatus(SMAppService.mainApp.status)
    }

    public func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginStatus {
        guard isBundledApp else { return .unavailable }

        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status == .enabled {
                    return .enabled
                }
                try service.register()
            } else {
                if service.status == .notRegistered || service.status == .notFound {
                    return .disabled
                }
                try service.unregister()
            }
            return Self.mapStatus(service.status)
        } catch {
            Self.logger.error(
                "SMAppService \(enabled ? "register" : "unregister", privacy: .public) failed: \(error.localizedDescription, privacy: .public)"
            )
            throw error
        }
    }

    private static func mapStatus(_ status: SMAppService.Status) -> LaunchAtLoginStatus {
        switch status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered, .notFound:
            return .disabled
        @unknown default:
            return .disabled
        }
    }
}
