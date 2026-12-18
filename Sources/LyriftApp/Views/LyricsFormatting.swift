import Foundation

/// Display strings shared by the menu bar and the floating overlay.
enum LyricsFormatting {
    /// Signed, one-decimal lyric timing offset such as `+0.5s` or `-1.2s`. Offsets within 0.01 s of
    /// zero read `0.0s` (no sign) so a reset offset never shows as `-0.0s`.
    static func formattedOffset(_ offset: TimeInterval) -> String {
        if abs(offset) < 0.01 { return "0.0s" }
        return String(format: "%+.1fs", offset)
    }
}
