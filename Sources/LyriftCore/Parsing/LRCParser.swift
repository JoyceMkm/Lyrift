import Foundation

public struct ParsedLRC: Equatable, Sendable {
    public let lines: [LyricLine]
    /// Offset parsed from `[offset:ms]` tag, converted to seconds.
    public let offset: TimeInterval

    public init(lines: [LyricLine], offset: TimeInterval = 0) {
        self.lines = lines
        self.offset = offset
    }
}

public enum LRCParser {
    private static let timestampRegex = try! NSRegularExpression(
        pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#
    )
    private static let offsetRegex = try! NSRegularExpression(
        pattern: #"^\[offset:\s*([+-]?\d+)\s*\]$"#,
        options: [.caseInsensitive]
    )
    private static let metadataRegex = try! NSRegularExpression(
        pattern: #"^\[[a-zA-Z]+:[^\]]*\]$"#
    )
    private static let inlineWordTagRegex = try! NSRegularExpression(
        pattern: #"<\d{1,3}:\d{2}(?:[.:]\d{1,3})?>"#
    )

    /// Parses a single LRC string. Supports multi-timestamp lines (`[00:10.00][01:20.00]Text`),
    /// `[offset:ms]` metadata, enhanced inline `<mm:ss.xx>` stripping, and interleaved
    /// duplicate-timestamp bilingual lines.
    public static func parse(_ raw: String) -> ParsedLRC {
        var entries: [(time: TimeInterval, text: String, order: Int)] = []
        var offsetSeconds: TimeInterval = 0
        var orderCounter = 0

        let rawLines = raw.components(separatedBy: .newlines)

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            // Check `[offset:ms]` tag first.
            let fullRange = NSRange(trimmed.startIndex..., in: trimmed)
            if let offsetMatch = offsetRegex.firstMatch(in: trimmed, range: fullRange),
               let valueRange = Range(offsetMatch.range(at: 1), in: trimmed),
               let ms = Double(trimmed[valueRange])
            {
                offsetSeconds = ms / 1000.0
                continue
            }

            let matches = timestampRegex.matches(in: trimmed, range: fullRange)
            guard !matches.isEmpty else {
                // Skip non-timestamp metadata tags like [ar:...], [ti:...], etc.
                if metadataRegex.firstMatch(in: trimmed, range: fullRange) != nil {
                    continue
                }
                continue
            }

            // Strip all leading/inline [mm:ss.xx] tags and enhanced <mm:ss.xx> tags to get pure text.
            var text = timestampRegex.stringByReplacingMatches(in: trimmed, range: fullRange, withTemplate: "")
            let textRange = NSRange(text.startIndex..., in: text)
            text = inlineWordTagRegex.stringByReplacingMatches(in: text, range: textRange, withTemplate: "")
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)

            for match in matches {
                guard let timestamp = extractTime(from: match, in: trimmed) else { continue }
                entries.append((time: timestamp, text: text, order: orderCounter))
                orderCounter += 1
            }
        }

        // Stable sort by timestamp, preserving original order for identical timestamps.
        entries.sort {
            if abs($0.time - $1.time) < 0.0005 {
                return $0.order < $1.order
            }
            return $0.time < $1.time
        }

        // Merge consecutive entries with identical timestamps as (primary text, translation).
        var merged: [LyricLine] = []
        for entry in entries {
            if let last = merged.last, abs(last.time - entry.time) < 0.001 {
                if last.text.isEmpty && !entry.text.isEmpty {
                    merged[merged.count - 1] = LyricLine(time: last.time, text: entry.text, translation: last.translation)
                } else if !entry.text.isEmpty && last.translation == nil && entry.text != last.text {
                    merged[merged.count - 1] = LyricLine(time: last.time, text: last.text, translation: entry.text)
                }
            } else {
                merged.append(LyricLine(time: entry.time, text: entry.text))
            }
        }

        return ParsedLRC(lines: merged, offset: offsetSeconds)
    }

    /// Parses a primary LRC track alongside an optional translated LRC track (e.g. NetEase `tlyric`),
    /// attaching translated lines whose timestamps match within `tolerance` seconds.
    public static func parse(
        primaryLRC: String,
        translationLRC: String?,
        tolerance: TimeInterval = 0.18
    ) -> ParsedLRC {
        let primary = parse(primaryLRC)
        guard
            let translationLRC,
            !translationLRC.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return primary
        }

        let translated = parse(translationLRC).lines.filter { !$0.text.isEmpty }
        guard !translated.isEmpty else { return primary }

        var transIndex = 0
        let combined: [LyricLine] = primary.lines.map { line in
            guard !line.text.isEmpty, line.translation == nil else { return line }

            // Advance pointer to the closest translation line.
            while transIndex + 1 < translated.count && translated[transIndex + 1].time <= line.time + tolerance {
                if abs(translated[transIndex + 1].time - line.time) <= abs(translated[transIndex].time - line.time) {
                    transIndex += 1
                } else {
                    break
                }
            }

            if transIndex < translated.count {
                let candidate = translated[transIndex]
                if abs(candidate.time - line.time) <= tolerance && candidate.text != line.text {
                    return LyricLine(time: line.time, text: line.text, translation: candidate.text)
                }
            }
            return line
        }

        return ParsedLRC(lines: combined, offset: primary.offset)
    }

    private static func extractTime(from match: NSTextCheckingResult, in source: String) -> TimeInterval? {
        guard
            let minRange = Range(match.range(at: 1), in: source),
            let secRange = Range(match.range(at: 2), in: source),
            let minutes = Double(source[minRange]),
            let seconds = Double(source[secRange])
        else {
            return nil
        }

        var fraction: Double = 0
        if match.range(at: 3).location != NSNotFound,
           let fracRange = Range(match.range(at: 3), in: source)
        {
            let fracString = String(source[fracRange])
            if let fracValue = Double(fracString) {
                switch fracString.count {
                case 1: fraction = fracValue / 10.0
                case 2: fraction = fracValue / 100.0
                default: fraction = fracValue / 1000.0
                }
            }
        }

        return minutes * 60.0 + seconds + fraction
    }
}
