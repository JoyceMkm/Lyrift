import Foundation

public enum PlaybackStatus: String, Codable, Equatable, Sendable {
    case stopped
    case playing
    case paused
}

public struct PlaybackSnapshot: Equatable, Sendable {
    public let status: PlaybackStatus
    public let track: Track?
    public let position: TimeInterval
    /// Moment `position` was valid, on the `PlaybackClock` timeline.
    public let capturedAt: Date
    public let isSpotifyRunning: Bool
    /// Half of the Apple Event round trip that produced `position` (seconds). `0` when the
    /// position came from a notification or is otherwise exact.
    public let positionUncertainty: TimeInterval

    public init(
        status: PlaybackStatus,
        track: Track?,
        position: TimeInterval,
        capturedAt: Date = PlaybackClock.now(),
        isSpotifyRunning: Bool = true,
        positionUncertainty: TimeInterval = 0
    ) {
        self.status = status
        self.track = track
        self.position = position.isFinite ? max(0, position) : 0
        self.capturedAt = capturedAt
        self.isSpotifyRunning = isSpotifyRunning
        self.positionUncertainty = positionUncertainty.isFinite ? max(0, positionUncertainty) : 0
    }

    public static let idle = PlaybackSnapshot(
        status: .stopped,
        track: nil,
        position: 0,
        capturedAt: PlaybackClock.now(),
        isSpotifyRunning: false
    )

    /// Computes smoothly interpolated playback position at `now`.
    public func interpolatedPosition(at now: Date = PlaybackClock.now()) -> TimeInterval {
        guard status == .playing else {
            return position
        }
        let elapsed = max(0, now.timeIntervalSince(capturedAt))
        let estimated = position + elapsed
        if let duration = track?.duration, duration > 0 {
            return min(duration, estimated)
        }
        return estimated
    }
}

public enum SpotifyBridgeError: Error, Equatable, Sendable, LocalizedError {
    case notRunning
    case automationPermissionDenied
    case scriptExecutionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notRunning:
            return L10n.Errors.spotifyNotRunning
        case .automationPermissionDenied:
            return L10n.Errors.automationPermissionDenied
        case .scriptExecutionFailed(let message):
            return L10n.Errors.spotifyConnectionError(message)
        }
    }
}
