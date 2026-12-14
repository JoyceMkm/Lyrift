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
        pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,4}))?\]"#
    )
    private static let offsetRegex = try! NSRegularExpression(
        pattern: #"^\[offset:\s*([+-]?\d+)\s*\]$"#,
        options: [.caseInsensitive]
    )
    private static let inlineWordTagRegex = try! NSRegularExpression(
        pattern: #"<\d{1,3}:\d{2}(?:[.:]\d{1,4})?>"#
    )
    private static let creditMetadataRegex = try! NSRegularExpression(
        pattern: #"^(?:作词\s*[/／]\s*作曲|词\s*[/／]\s*曲|作词|作曲|编曲|制作人|混音(?:师)?|母带(?:处理|工程(?:师)?)?|录音(?:师|室)?|和声(?:编写)?|监制|出品(?:人)?|统筹|配唱(?:制作人)?|人声编辑|词曲|词|曲|OP|SP|Lyricist|Lyrics(?:\s+by)?|Composer|Composed\s+by|Arranger|Arranged\s+by|Producer|Produced\s+by|Mixing(?:\s+Engineer)?|Mixed\s+by|Mastering(?:\s+Engineer)?|Mastered\s+by|Written\s+by)\s*[:：]"#,
        options: [.caseInsensitive]
    )
    private static let instrumentalPlaceholderRegex = try! NSRegularExpression(
        pattern: #"^纯音乐[\s，,、。!！~～]*(?:请欣赏|无歌词)[\s。!！~～]*$"#
    )

    /// Returns `true` if `raw` contains at least one `[mm:ss...]` LRC timestamp tag.
    public static func containsTimestamp(_ raw: String) -> Bool {
        let range = NSRange(raw.startIndex..., in: raw)
        return timestampRegex.firstMatch(in: raw, range: range) != nil
    }

    /// Returns `true` when `raw` represents a pure-instrumental placeholder (e.g. `纯音乐，请欣赏`)
    /// with no actual vocal lyric lines.
    public static func isPureInstrumentalPlaceholder(_ raw: String) -> Bool {
        let cleanedRaw = raw.replacingOccurrences(of: "\u{FEFF}", with: "")
        var foundPlaceholder = false
        var hasRealLyric = false

        for rawLine in cleanedRaw.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let fullRange = NSRange(trimmed.startIndex..., in: trimmed)
            if offsetRegex.firstMatch(in: trimmed, range: fullRange) != nil {
                continue
            }

            var text = timestampRegex.stringByReplacingMatches(in: trimmed, range: fullRange, withTemplate: "")
            let textRange = NSRange(text.startIndex..., in: text)
            text = inlineWordTagRegex.stringByReplacingMatches(in: text, range: textRange, withTemplate: "")
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            // Ignore non-timestamp header tags such as [ar:...], [ti:...], [al:...].
            if text.hasPrefix("[") && text.hasSuffix("]") && text.contains(":") {
                continue
            }

            if isInstrumentalPlaceholderText(text) {
                foundPlaceholder = true
            } else if isCreditMetadataText(text) {
                continue
            } else {
                hasRealLyric = true
            }
        }

        return foundPlaceholder && !hasRealLyric
    }

    /// Parses a single LRC string. Supports leading multi-timestamp lines (`[00:10.00][01:20.00]Text`),
    /// `[offset:ms]` metadata, inline `[mm:ss.xx]` / `<mm:ss.xx>` karaoke word tag stripping,
    /// intro credit metadata filtering, and interleaved duplicate-timestamp bilingual lines.
    public static func parse(_ raw: String) -> ParsedLRC {
        let cleanedRaw = raw.replacingOccurrences(of: "\u{FEFF}", with: "")
        var entries: [(timeMs: Int, time: TimeInterval, text: String, order: Int)] = []
        var offsetSeconds: TimeInterval = 0
        var orderCounter = 0

        for rawLine in cleanedRaw.components(separatedBy: .newlines) {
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

            // Expand ONLY leading consecutive `[mm:ss.xxxx]` timestamps at the start of the line.
            let nsLine = trimmed as NSString
            var leadingTimes: [TimeInterval] = []
            var cursor = 0
            while cursor < nsLine.length {
                let remainingRange = NSRange(location: cursor, length: nsLine.length - cursor)
                guard
                    let match = timestampRegex.firstMatch(in: trimmed, options: [.anchored], range: remainingRange),
                    match.range.location == cursor
                else {
                    break
                }
                if let timestamp = extractTime(from: match, in: trimmed) {
                    leadingTimes.append(timestamp)
                }
                cursor = match.range.location + match.range.length
            }

            guard !leadingTimes.isEmpty else { continue }

            // Strip any remaining inline `[mm:ss.xxxx]` and `<mm:ss.xxxx>` karaoke tags from the lyric text.
            let remainder = nsLine.substring(from: cursor)
            let remRange = NSRange(remainder.startIndex..., in: remainder)
            var text = timestampRegex.stringByReplacingMatches(in: remainder, range: remRange, withTemplate: "")
            let textRange = NSRange(text.startIndex..., in: text)
            text = inlineWordTagRegex.stringByReplacingMatches(in: text, range: textRange, withTemplate: "")
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)

            for timestamp in leadingTimes {
                let timeMs = Int((timestamp * 1000.0).rounded())
                entries.append((timeMs: timeMs, time: timestamp, text: text, order: orderCounter))
                orderCounter += 1
            }
        }

        // Strict weak ordering: lexicographic sort on quantized integer milliseconds and original order.
        entries.sort {
            if $0.timeMs != $1.timeMs {
                return $0.timeMs < $1.timeMs
            }
            return $0.order < $1.order
        }

        // Filter instrumental placeholder lines and intro credit metadata lines near the start of songs
        // before merging duplicate timestamps, without stripping legitimate mid-song lyrics.
        var filtered: [(timeMs: Int, time: TimeInterval, text: String, order: Int)] = []
        filtered.reserveCapacity(entries.count)
        var seenRealLyric = false

        for entry in entries {
            if isInstrumentalPlaceholderText(entry.text) {
                continue
            }
            if !entry.text.isEmpty && isCreditMetadataText(entry.text) {
                if entry.time <= 15.0 || (!seenRealLyric && entry.time <= 30.0) {
                    continue
                }
            }
            if !entry.text.isEmpty {
                seenRealLyric = true
            }
            filtered.append(entry)
        }

        // Merge consecutive entries with identical millisecond timestamps as (primary text, first distinct translation).
        var merged: [LyricLine] = []
        var mergedTimeMs: [Int] = []
        for entry in filtered {
            if let lastMs = mergedTimeMs.last, lastMs == entry.timeMs {
                let lastIndex = merged.count - 1
                let last = merged[lastIndex]
                if last.text.isEmpty && !entry.text.isEmpty {
                    merged[lastIndex] = LyricLine(time: last.time, text: entry.text, translation: last.translation)
                } else if !entry.text.isEmpty && last.translation == nil && entry.text != last.text {
                    merged[lastIndex] = LyricLine(time: last.time, text: last.text, translation: entry.text)
                }
            } else {
                merged.append(LyricLine(time: entry.time, text: entry.text))
                mergedTimeMs.append(entry.timeMs)
            }
        }

        return ParsedLRC(lines: merged, offset: offsetSeconds)
    }

    /// Parses a primary LRC track alongside an optional translated LRC track (e.g. NetEase `tlyric`),
    /// adjusting translation timestamps by `translation.offset - primary.offset` and attaching each
    /// translated line at most once to the closest matching primary line within `tolerance` seconds.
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

        let translationParsed = parse(translationLRC)
        // A line appears at playbackTime = line.time - offset.
        // Express translation timestamps in primary's coordinate frame:
        // t_trans_in_primary = t_trans - (translation.offset - primary.offset).
        let offsetDelta = translationParsed.offset - primary.offset
        let translated: [(adjustedTime: TimeInterval, line: LyricLine)] = translationParsed.lines
            .filter { !$0.text.isEmpty }
            .map { (adjustedTime: $0.time - offsetDelta, line: $0) }
        guard !translated.isEmpty else { return primary }

        var transIndex = 0
        var combined: [LyricLine] = []
        combined.reserveCapacity(primary.lines.count)

        for primaryIndex in primary.lines.indices {
            let line = primary.lines[primaryIndex]
            guard !line.text.isEmpty else {
                combined.append(line)
                continue
            }

            // Discard translation lines that fall strictly before this line's matching window.
            while transIndex < translated.count && translated[transIndex].adjustedTime < line.time - tolerance {
                transIndex += 1
            }

            // Preserve existing inline translation from primaryLRC without losing subsequent tlyric lines.
            if line.translation != nil {
                if transIndex < translated.count && abs(translated[transIndex].adjustedTime - line.time) < 0.001 {
                    transIndex += 1
                }
                combined.append(line)
                continue
            }

            // Advance pointer to the closest remaining translation line within tolerance.
            while transIndex + 1 < translated.count && translated[transIndex + 1].adjustedTime <= line.time + tolerance {
                let currentDist = abs(translated[transIndex].adjustedTime - line.time)
                let nextDist = abs(translated[transIndex + 1].adjustedTime - line.time)
                if nextDist < currentDist {
                    transIndex += 1
                } else {
                    break
                }
            }

            if transIndex < translated.count {
                let candidate = translated[transIndex]
                let currentDist = abs(candidate.adjustedTime - line.time)
                if currentDist <= tolerance {
                    // Avoid stealing a translation that clearly belongs to the immediately following primary line.
                    if let nextPrimary = nextUntranslatedPrimaryLine(in: primary.lines, after: primaryIndex) {
                        let distToNextPrimary = abs(candidate.adjustedTime - nextPrimary.time)
                        let hasOwnLaterTranslation =
                            transIndex + 1 < translated.count
                            && abs(translated[transIndex + 1].adjustedTime - nextPrimary.time) <= distToNextPrimary + 0.0005
                        if distToNextPrimary + 0.0005 < currentDist && !hasOwnLaterTranslation {
                            combined.append(line)
                            continue
                        }
                    }

                    let resolvedTranslation: String?
                    if candidate.line.text != line.text {
                        resolvedTranslation = candidate.line.text
                    } else if let nested = candidate.line.translation, nested != line.text {
                        resolvedTranslation = nested
                    } else {
                        resolvedTranslation = nil
                    }

                    // Consume matched translation so adjacent primary lines never receive duplicates.
                    transIndex += 1
                    if let resolvedTranslation {
                        combined.append(LyricLine(time: line.time, text: line.text, translation: resolvedTranslation))
                        continue
                    }
                }
            }

            combined.append(line)
        }

        return ParsedLRC(lines: combined, offset: primary.offset)
    }

    private static func nextUntranslatedPrimaryLine(in lines: [LyricLine], after index: Int) -> LyricLine? {
        let nextIndex = index + 1
        guard nextIndex < lines.count else { return nil }
        for i in nextIndex..<lines.count {
            let candidate = lines[i]
            if !candidate.text.isEmpty && candidate.translation == nil {
                return candidate
            }
        }
        return nil
    }

    private static func isCreditMetadataText(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return creditMetadataRegex.firstMatch(in: text, range: range) != nil
    }

    private static func isInstrumentalPlaceholderText(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return instrumentalPlaceholderRegex.firstMatch(in: text, range: range) != nil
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
                case 3: fraction = fracValue / 1000.0
                case 4: fraction = fracValue / 10000.0
                default: fraction = fracValue / pow(10.0, Double(fracString.count))
                }
            }
        }

        return minutes * 60.0 + seconds + fraction
    }
}
