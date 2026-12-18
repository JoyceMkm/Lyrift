import Darwin
import Foundation

/// Monotonic time source for playback interpolation.
///
/// Returns `Date` values so existing APIs keep their shape, but the values advance with
/// `CLOCK_MONOTONIC` (which keeps counting during system sleep on Darwin) instead of the wall
/// clock. NTP corrections or a user changing the system time therefore cannot make the
/// interpolated playback position jump forwards or backwards.
public enum PlaybackClock {
    private static let anchor: (wall: TimeInterval, monotonicNanoseconds: UInt64) = (
        Date().timeIntervalSinceReferenceDate,
        clock_gettime_nsec_np(CLOCK_MONOTONIC)
    )

    /// Current monotonic timestamp, anchored to the wall clock at first use.
    @Sendable
    public static func now() -> Date {
        let elapsedNanoseconds = clock_gettime_nsec_np(CLOCK_MONOTONIC) &- anchor.monotonicNanoseconds
        return Date(timeIntervalSinceReferenceDate: anchor.wall + TimeInterval(elapsedNanoseconds) / 1_000_000_000)
    }
}
