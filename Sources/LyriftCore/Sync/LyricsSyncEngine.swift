import Foundation

public struct SyncedLyricsFrame: Equatable, Sendable {
    public let currentIndex: Int?
    public let currentLine: LyricLine?
    public let nextLine: LyricLine?
    /// Normalized progress `[0, 1]` through `currentLine` until `nextLine` (or track end).
    public let lineProgress: Double
    /// Exact playback position (`nextLineTime - document.lrcOffset - userOffset`) when the next lyric line begins,
    /// enabling event-driven UI scheduling instead of high-frequency polling.
    public let nextTransitionTime: TimeInterval?

    public init(
        currentIndex: Int?,
        currentLine: LyricLine?,
        nextLine: LyricLine?,
        lineProgress: Double,
        nextTransitionTime: TimeInterval? = nil
    ) {
        self.currentIndex = currentIndex
        self.currentLine = currentLine
        self.nextLine = nextLine
        self.lineProgress = min(1, max(0, lineProgress))
        self.nextTransitionTime = nextTransitionTime
    }

    public static let empty = SyncedLyricsFrame(
        currentIndex: nil,
        currentLine: nil,
        nextLine: nil,
        lineProgress: 0,
        nextTransitionTime: nil
    )
}

public enum LyricsSyncEngine {
    /// How far ahead of the playback position lyric lines are shown. Line changes animate in over
    /// roughly a third of a second, so switching exactly on the timestamp makes the new line read
    /// as late; a short lead lands the legible part of the transition on the sung word.
    public static let defaultDisplayLeadTime: TimeInterval = 0.1

    /// Resolves the active lyric line and upcoming lyric line at `playbackPosition`.
    ///
    /// - Parameters:
    ///   - document: Parsed lyrics document.
    ///   - playbackPosition: Current track playback position in seconds.
    ///   - userOffset: User-configured offset in seconds. Positive values make lyrics appear earlier.
    ///   - trackDuration: Optional total duration in seconds to estimate final line progress.
    public static func resolve(
        document: LyricsDocument,
        at playbackPosition: TimeInterval,
        userOffset: TimeInterval = 0,
        trackDuration: TimeInterval = 0
    ) -> SyncedLyricsFrame {
        // Do NOT clamp to >= 0 so negative offsets properly delay a `00:00.00` opening line.
        let effectiveTime = playbackPosition + document.lrcOffset + userOffset

        guard document.kind == .synced, !document.lines.isEmpty else {
            return SyncedLyricsFrame(
                currentIndex: nil,
                currentLine: nil,
                nextLine: nil,
                lineProgress: 0,
                nextTransitionTime: nil
            )
        }

        let lines = document.lines

        // Before the first timestamped line (song intro).
        if effectiveTime < lines[0].time {
            let nextTransition = lines[0].time - document.lrcOffset - userOffset
            return SyncedLyricsFrame(
                currentIndex: nil,
                currentLine: nil,
                nextLine: nextNonEmptyLine(in: lines, startingAt: 0),
                lineProgress: 0,
                nextTransitionTime: nextTransition
            )
        }

        // Binary search for the last line with `line.time <= effectiveTime`.
        var low = 0
        var high = lines.count - 1
        var matchedIndex = 0

        while low <= high {
            let mid = low + (high - low) / 2
            if lines[mid].time <= effectiveTime {
                matchedIndex = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }

        let current = lines[matchedIndex]
        let next = nextNonEmptyLine(in: lines, startingAt: matchedIndex + 1)

        // Compute progress within the active line interval and exact playback time for the next transition.
        let lineEnd: TimeInterval
        let nextTransition: TimeInterval?
        if matchedIndex + 1 < lines.count {
            let nextLineTime = lines[matchedIndex + 1].time
            lineEnd = nextLineTime
            nextTransition = nextLineTime - document.lrcOffset - userOffset
        } else {
            nextTransition = nil
            if trackDuration > current.time {
                lineEnd = trackDuration
            } else {
                lineEnd = current.time + 5.0
            }
        }

        let span = max(0.05, lineEnd - current.time)
        let progress = (effectiveTime - current.time) / span

        return SyncedLyricsFrame(
            currentIndex: matchedIndex,
            currentLine: current,
            nextLine: next,
            lineProgress: progress,
            nextTransitionTime: nextTransition
        )
    }

    /// Determines whether an interpolated position has drifted far enough from a measured
    /// position (e.g., due to user seek or crossfade) to warrant snapping the anchor.
    public static func shouldResync(
        estimatedPosition: TimeInterval,
        measuredPosition: TimeInterval,
        threshold: TimeInterval = 0.12
    ) -> Bool {
        abs(estimatedPosition - measuredPosition) >= threshold
    }

    private static func nextNonEmptyLine(in lines: [LyricLine], startingAt index: Int) -> LyricLine? {
        guard index < lines.count else { return nil }
        for i in index..<lines.count {
            if !lines[i].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return lines[i]
            }
        }
        return nil
    }
}
