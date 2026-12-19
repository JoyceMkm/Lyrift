import Darwin
import Foundation

/// Monotonic time source for playback interpolation.
///
/// Returns `Date` values so existing APIs keep their shape, but the values advance with
/// `CLOCK_UPTIME_RAW` (which pauses during system sleep on Darwin) instead of the wall
/// clock or `CLOCK_MONOTONIC`. NTP corrections, manual system clock changes, and macOS
/// sleep/wake cycles therefore cannot make the interpolated playback position jump
/// forwards or backwards.
public enum PlaybackClock {
    private static let anchor: (wall: TimeInterval, uptimeNanoseconds: UInt64) = (
        Date().timeIntervalSinceReferenceDate,
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    )

    /// Current sleep-safe monotonic timestamp, anchored to the wall clock at first use.
    @Sendable
    public static func now() -> Date {
        let elapsedNanoseconds = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- anchor.uptimeNanoseconds
        return Date(timeIntervalSinceReferenceDate: anchor.wall + TimeInterval(elapsedNanoseconds) / 1_000_000_000)
    }
}
