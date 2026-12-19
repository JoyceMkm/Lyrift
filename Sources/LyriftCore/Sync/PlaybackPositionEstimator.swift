import Foundation

/// Turns sampled playback snapshots into a continuous display position.
///
/// Spotify only exposes sampled positions, and each new sample can disagree with the running
/// estimate by a few tens of milliseconds. Re-anchoring blindly would sometimes move the position
/// backwards right after a line change, flashing the previous lyric back into view. The estimator:
/// - jumps forward immediately when the display is behind (otherwise lyrics would stay late);
/// - slews when the display is slightly ahead, temporarily running the display clock slower so the
///   position never moves backwards for small corrections;
/// - snaps for large corrections (seeks), track changes and play/pause changes.
public struct PlaybackPositionEstimator: Equatable, Sendable {
    /// Largest "display ahead of the measurement" error that is slewed instead of snapped.
    public static let maximumSlewableLead: TimeInterval = 0.6
    /// How much slower the display clock runs while slewing (`0.25` means it runs at 0.75×).
    public static let slewRateReduction: Double = 0.25
    /// Disagreements below this are ignored entirely.
    public static let negligibleError: TimeInterval = 0.004

    public private(set) var snapshot: PlaybackSnapshot
    private var residual: TimeInterval = 0
    private var slewStart: Date
    private var slewDuration: TimeInterval = 0

    public init(snapshot: PlaybackSnapshot = .idle) {
        self.snapshot = snapshot
        self.slewStart = snapshot.capturedAt
    }

    /// Whether the display position is currently converging on the measured position.
    public func isSlewing(at now: Date) -> Bool {
        residual > 0 && now.timeIntervalSince(slewStart) < slewDuration
    }

    public mutating func update(with newSnapshot: PlaybackSnapshot, at now: Date) {
        let previousDisplay = position(at: now)
        let isContinuous = snapshot.status == .playing
            && newSnapshot.status == .playing
            && Self.isSameTrack(snapshot.track, newSnapshot.track)

        snapshot = newSnapshot
        residual = 0
        slewDuration = 0
        slewStart = now

        guard isContinuous else { return }
        let lead = previousDisplay - newSnapshot.interpolatedPosition(at: now)
        guard lead > Self.negligibleError, lead <= Self.maximumSlewableLead else { return }
        residual = lead
        slewDuration = lead / Self.slewRateReduction
    }

    /// Display position at `now`, never moving backwards while a small correction is absorbed.
    public func position(at now: Date) -> TimeInterval {
        let measured = snapshot.interpolatedPosition(at: now)
        guard snapshot.status == .playing, isSlewing(at: now) else { return measured }
        let elapsed = max(0, now.timeIntervalSince(slewStart))
        let remaining = residual * (1 - elapsed / slewDuration)
        let display = measured + remaining
        if let duration = snapshot.track?.duration, duration > 0 {
            return min(duration, display)
        }
        return display
    }

    /// Seconds from `now` until the display position reaches `target`, or `nil` when paused or stopped.
    public func timeUntil(position target: TimeInterval, from now: Date) -> TimeInterval? {
        guard snapshot.status == .playing else { return nil }
        let current = position(at: now)
        guard target > current else { return 0 }
        let distance = target - current
        guard isSlewing(at: now) else { return distance }

        let rate = 1 - Self.slewRateReduction
        let slewRemaining = slewDuration - max(0, now.timeIntervalSince(slewStart))
        let slewDistance = rate * slewRemaining
        if distance <= slewDistance {
            return distance / rate
        }
        return slewRemaining + (distance - slewDistance)
    }

    private static func isSameTrack(_ lhs: Track?, _ rhs: Track?) -> Bool {
        guard let lhs, let rhs else { return false }
        return lhs.id == rhs.id && lhs.name == rhs.name && lhs.artist == rhs.artist
    }
}
