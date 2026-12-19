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
        pattern: #"\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,6}))?\]"#
    )
    private static let offsetRegex = try! NSRegularExpression(
        pattern: #"^\[offset:\s*([+-]?\d+)\s*\]$"#,
        options: [.caseInsensitive]
    )
    private static let inlineWordTagRegex = try! NSRegularExpression(
        pattern: #"<(\d{1,3}):(\d{1,2})(?:[.:](\d{1,6}))?>"#
    )
    private static let creditMetadataRegex = try! NSRegularExpression(
        pattern: #"^(?:作词\s*[/／]\s*作曲|词\s*[/／]\s*曲|作词|作曲|编曲|制作人|混音(?:师)?|母带(?:处理|工程(?:师)?)?|录音(?:师|室)?|和声(?:编写)?|监制|出品(?:人)?|统筹|配唱(?:制作人)?|人声编辑|词曲|词|曲|OP|SP|Lyricist|Lyrics(?:\s+by)?|Composer|Composed\s+by|Arranger|Arranged\s+by|Producer|Produced\s+by|Mixing(?:\s+Engineer)?|Mixed\s+by|Mastering(?:\s+Engineer)?|Mastered\s+by|Written\s+by)\s*[:：]"#,
        options: [.caseInsensitive]
    )
    private static let instrumentalPlaceholderRegex = try! NSRegularExpression(
        pattern: #"^(?:(?:此歌曲为没有填词的)?纯音乐[\s，,、。!！~～]*(?:请(?:您)?欣赏|无歌词)[\s。!！~～]*|[\(\[（【♪♫\s]*instrumental[\s\)\]）】♪♫.。!！~～]*)$"#,
        options: [.caseInsensitive]
    )

    private static let gb18030Encoding: String.Encoding = {
        let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
    }()

    /// Decodes lyric text bytes resiliently: UTF-8 -> UTF-16 (when BOM present) -> GB18030 -> UTF-16 -> lossy UTF-8.
    public static func decodeText(from data: Data) -> String {
        guard !data.isEmpty else { return "" }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if data.count >= 2 {
            let b0 = data[data.startIndex]
            let b1 = data[data.index(after: data.startIndex)]
            if (b0 == 0xFF && b1 == 0xFE) || (b0 == 0xFE && b1 == 0xFF),
               let utf16 = String(data: data, encoding: .utf16)
            {
                return utf16
            }
        }
        if let gb18030 = String(data: data, encoding: gb18030Encoding) {
            return gb18030
        }
        if let utf16 = String(data: data, encoding: .utf16) {
            return utf16
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Fast single-pass HTML entity unescaper (`&apos;`, `&#39;`, `&#x27;`, `&quot;`, `&amp;`, `&lt;`, `&gt;`, `&nbsp;`, and numeric entities).
    public static func unescapeHTMLEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }

        var result = String()
        result.reserveCapacity(text.count)
        var cursor = text.startIndex

        while let ampIndex = text[cursor...].firstIndex(of: "&") {
            result.append(contentsOf: text[cursor..<ampIndex])
            let afterAmp = text.index(after: ampIndex)

            // Look ahead at most 10 characters for a terminating ';'.
            var scan = afterAmp
            var steps = 0
            var semiIndex: String.Index?
            while scan < text.endIndex && steps < 10 {
                let ch = text[scan]
                if ch == ";" {
                    semiIndex = scan
                    break
                }
                if ch == "&" || ch.isWhitespace {
                    break
                }
                scan = text.index(after: scan)
                steps += 1
            }

            if let semiIndex, semiIndex > afterAmp {
                let entity = text[afterAmp..<semiIndex]
                if let decoded = decodeHTMLEntity(entity) {
                    result.append(decoded)
                    cursor = text.index(after: semiIndex)
                    continue
                }
            }

            result.append("&")
            cursor = afterAmp
        }

        result.append(contentsOf: text[cursor...])
        return result
    }

    private static func decodeHTMLEntity(_ entity: Substring) -> String? {
        if entity.first == "#" {
            let digits = entity.dropFirst()
            guard !digits.isEmpty else { return nil }
            let codePoint: UInt32?
            if let first = digits.first, first == "x" || first == "X" {
                codePoint = UInt32(digits.dropFirst(), radix: 16)
            } else {
                codePoint = UInt32(digits, radix: 10)
            }
            guard let value = codePoint else { return nil }
            if value == 10 || value == 13 || value == 160 {
                return " "
            }
            guard value >= 0x20, let scalar = UnicodeScalar(value) else { return nil }
            return String(scalar)
        }

        switch entity.lowercased() {
        case "apos": return "'"
        case "quot": return "\""
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "nbsp": return " "
        default: return nil
        }
    }

    /// Returns `true` if `raw` contains at least one `[mm:ss...]` LRC timestamp tag.
    public static func containsTimestamp(_ raw: String) -> Bool {
        let range = NSRange(raw.startIndex..., in: raw)
        return timestampRegex.firstMatch(in: raw, range: range) != nil
    }

    /// Returns `true` if `text` is an intro credit metadata line that should be filtered near the start of a track.
    public static func isIntroCreditLine(_ text: String, at time: TimeInterval, seenRealLyric: Bool) -> Bool {
        guard !text.isEmpty, isCreditMetadataText(text) else { return false }
        return time <= 15.0 || (!seenRealLyric && time <= 30.0)
    }

    public static func isCreditMetadataText(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return creditMetadataRegex.firstMatch(in: text, range: range) != nil
    }

    public static func isInstrumentalPlaceholderText(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return instrumentalPlaceholderRegex.firstMatch(in: text, range: range) != nil
    }

    /// Returns `true` when `raw` represents a pure-instrumental placeholder (e.g. `纯音乐，请您欣赏`)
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
            text = unescapeHTMLEntities(text).trimmingCharacters(in: .whitespacesAndNewlines)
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
    /// `[offset:ms]` metadata, inline `<mm:ss.xx>` karaoke word tags (captured into `LyricLine.words`),
    /// inline `[mm:ss.xx]` tag stripping, HTML entity unescaping, intro credit metadata filtering,
    /// and interleaved duplicate-timestamp bilingual lines.
    public static func parse(_ raw: String) -> ParsedLRC {
        let cleanedRaw = raw.replacingOccurrences(of: "\u{FEFF}", with: "")
        var entries: [(timeMs: Int, time: TimeInterval, text: String, words: [LyricWord]?, order: Int)] = []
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

            // Expand ONLY leading consecutive `[mm:ss.xxxxxx]` timestamps at the start of the line.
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

            guard let firstLeadingTime = leadingTimes.first else { continue }

            // Strip any remaining inline `[mm:ss...]` karaoke tags while keeping `<mm:ss...>` tags for word parsing.
            let remainder = nsLine.substring(from: cursor)
            let remRange = NSRange(remainder.startIndex..., in: remainder)
            let withoutSquareTags = timestampRegex.stringByReplacingMatches(in: remainder, range: remRange, withTemplate: "")

            let (lineText, baseWords) = parseInlineWordTags(in: withoutSquareTags, lineStartTime: firstLeadingTime)

            for timestamp in leadingTimes {
                let timeMs = Int((timestamp * 1000.0).rounded())
                let adjustedWords: [LyricWord]?
                if let baseWords {
                    let delta = timestamp - firstLeadingTime
                    if abs(delta) < 0.0005 {
                        adjustedWords = baseWords
                    } else {
                        adjustedWords = baseWords.map { word in
                            LyricWord(
                                startTime: max(0, word.startTime + delta),
                                duration: word.duration,
                                text: word.text
                            )
                        }
                    }
                } else {
                    adjustedWords = nil
                }

                entries.append((timeMs: timeMs, time: timestamp, text: lineText, words: adjustedWords, order: orderCounter))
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
        var filtered: [(timeMs: Int, time: TimeInterval, text: String, words: [LyricWord]?, order: Int)] = []
        filtered.reserveCapacity(entries.count)
        var seenRealLyric = false

        for entry in entries {
            if isInstrumentalPlaceholderText(entry.text) {
                continue
            }
            if isIntroCreditLine(entry.text, at: entry.time, seenRealLyric: seenRealLyric) {
                continue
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
                    merged[lastIndex] = LyricLine(
                        time: last.time,
                        text: entry.text,
                        translation: last.translation,
                        romanization: last.romanization,
                        words: entry.words ?? last.words
                    )
                } else if !entry.text.isEmpty && last.translation == nil && entry.text != last.text {
                    merged[lastIndex] = LyricLine(
                        time: last.time,
                        text: last.text,
                        translation: entry.text,
                        romanization: last.romanization,
                        words: last.words
                    )
                }
            } else {
                merged.append(LyricLine(time: entry.time, text: entry.text, words: entry.words))
                mergedTimeMs.append(entry.timeMs)
            }
        }

        return ParsedLRC(lines: merged, offset: offsetSeconds)
    }

    /// Parses a primary LRC track alongside optional translated (`tlyric`) and romanization (`romalrc`) tracks,
    /// adjusting secondary timestamps by `secondary.offset - primary.offset` and attaching each secondary line
    /// at most once to the closest matching primary line within `tolerance` seconds.
    public static func parse(
        primaryLRC: String,
        translationLRC: String?,
        romanizationLRC: String? = nil,
        tolerance: TimeInterval = 0.18
    ) -> ParsedLRC {
        let primary = parse(primaryLRC)
        return attachSecondaryTracks(
            to: primary,
            translationLRC: translationLRC,
            romanizationLRC: romanizationLRC,
            tolerance: tolerance
        )
    }

    /// Serializes a `LyricsDocument` to clean standard `.lrc` text for export.
    public static func serialize(_ document: LyricsDocument) -> String {
        var output: [String] = []

        let title = sanitizeHeaderValue(document.trackName)
        if !title.isEmpty {
            output.append("[ti:\(title)]")
        }
        let artist = sanitizeHeaderValue(document.artistName)
        if !artist.isEmpty {
            output.append("[ar:\(artist)]")
        }
        if document.lrcOffset.isFinite {
            let offsetMs = Int((document.lrcOffset * 1000.0).rounded())
            if offsetMs != 0 {
                output.append("[offset:\(offsetMs)]")
            }
        }

        if !document.lines.isEmpty {
            for line in document.lines {
                let timestamp = formatTimestamp(line.time)
                output.append("\(timestamp)\(line.text)")
                if let translation = line.translation, !translation.isEmpty {
                    output.append("\(timestamp)\(translation)")
                }
            }
        } else if let plain = document.plainText?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !plain.isEmpty
        {
            output.append(plain)
        }

        return output.joined(separator: "\n")
    }

    // MARK: - Internal Alignment Helpers

    private enum SecondaryField {
        case translation
        case romanization
    }

    internal static func attachSecondaryTracks(
        to primary: ParsedLRC,
        translationLRC: String?,
        romanizationLRC: String?,
        tolerance: TimeInterval = 0.18
    ) -> ParsedLRC {
        var current = primary
        if let translationLRC, !translationLRC.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            current = attachSecondaryTrack(
                parse(translationLRC),
                onto: current,
                field: .translation,
                tolerance: tolerance
            )
        }
        if let romanizationLRC, !romanizationLRC.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            current = attachSecondaryTrack(
                parse(romanizationLRC),
                onto: current,
                field: .romanization,
                tolerance: tolerance
            )
        }
        return current
    }

    private static func attachSecondaryTrack(
        _ secondaryParsed: ParsedLRC,
        onto primary: ParsedLRC,
        field: SecondaryField,
        tolerance: TimeInterval
    ) -> ParsedLRC {
        // A line appears at playbackTime = line.time - offset.
        // Express secondary timestamps in primary's coordinate frame:
        // t_sec_in_primary = t_sec - (secondary.offset - primary.offset).
        let offsetDelta = secondaryParsed.offset - primary.offset
        let secondary: [(adjustedTime: TimeInterval, line: LyricLine)] = secondaryParsed.lines
            .filter { !$0.text.isEmpty }
            .map { (adjustedTime: $0.time - offsetDelta, line: $0) }
        guard !secondary.isEmpty else { return primary }

        var secIndex = 0
        var combined: [LyricLine] = []
        combined.reserveCapacity(primary.lines.count)

        for primaryIndex in primary.lines.indices {
            let line = primary.lines[primaryIndex]
            guard !line.text.isEmpty else {
                combined.append(line)
                continue
            }

            // Discard secondary lines that fall strictly before this line's matching window.
            while secIndex < secondary.count && secondary[secIndex].adjustedTime < line.time - tolerance {
                secIndex += 1
            }

            // Preserve existing embedded value without losing subsequent aligned lines.
            if existingValue(for: field, on: line) != nil {
                if secIndex < secondary.count && abs(secondary[secIndex].adjustedTime - line.time) < 0.001 {
                    secIndex += 1
                }
                combined.append(line)
                continue
            }

            // Advance pointer to the closest remaining secondary line within tolerance.
            while secIndex + 1 < secondary.count && secondary[secIndex + 1].adjustedTime <= line.time + tolerance {
                let currentDist = abs(secondary[secIndex].adjustedTime - line.time)
                let nextDist = abs(secondary[secIndex + 1].adjustedTime - line.time)
                if nextDist < currentDist {
                    secIndex += 1
                } else {
                    break
                }
            }

            if secIndex < secondary.count {
                let candidate = secondary[secIndex]
                let currentDist = abs(candidate.adjustedTime - line.time)
                if currentDist <= tolerance {
                    // Avoid stealing a line that clearly belongs to the immediately following primary line.
                    if let nextPrimary = nextUnpopulatedPrimaryLine(in: primary.lines, after: primaryIndex, field: field) {
                        let distToNextPrimary = abs(candidate.adjustedTime - nextPrimary.time)
                        let hasOwnLaterSecondary =
                            secIndex + 1 < secondary.count
                            && abs(secondary[secIndex + 1].adjustedTime - nextPrimary.time) <= distToNextPrimary + 0.0005
                        if distToNextPrimary + 0.0005 < currentDist && !hasOwnLaterSecondary {
                            combined.append(line)
                            continue
                        }
                    }

                    let resolved: String?
                    if candidate.line.text != line.text {
                        resolved = candidate.line.text
                    } else if let nested = candidate.line.translation, nested != line.text {
                        resolved = nested
                    } else {
                        resolved = nil
                    }

                    // Consume matched secondary line so adjacent primary lines never receive duplicates.
                    secIndex += 1
                    if let resolved {
                        combined.append(applying(resolved, for: field, to: line))
                        continue
                    }
                }
            }

            combined.append(line)
        }

        return ParsedLRC(lines: combined, offset: primary.offset)
    }

    private static func existingValue(for field: SecondaryField, on line: LyricLine) -> String? {
        switch field {
        case .translation: return line.translation
        case .romanization: return line.romanization
        }
    }

    private static func applying(_ value: String, for field: SecondaryField, to line: LyricLine) -> LyricLine {
        switch field {
        case .translation:
            return LyricLine(
                time: line.time,
                text: line.text,
                translation: value,
                romanization: line.romanization,
                words: line.words
            )
        case .romanization:
            return LyricLine(
                time: line.time,
                text: line.text,
                translation: line.translation,
                romanization: value,
                words: line.words
            )
        }
    }

    private static func nextUnpopulatedPrimaryLine(
        in lines: [LyricLine],
        after index: Int,
        field: SecondaryField
    ) -> LyricLine? {
        let nextIndex = index + 1
        guard nextIndex < lines.count else { return nil }
        for i in nextIndex..<lines.count {
            let candidate = lines[i]
            if !candidate.text.isEmpty && existingValue(for: field, on: candidate) == nil {
                return candidate
            }
        }
        return nil
    }

    // MARK: - Inline Word Tags & Serialization Helpers

    private static func parseInlineWordTags(
        in source: String,
        lineStartTime: TimeInterval
    ) -> (text: String, words: [LyricWord]?) {
        let fullRange = NSRange(source.startIndex..., in: source)
        let matches = inlineWordTagRegex.matches(in: source, range: fullRange)
        guard !matches.isEmpty else {
            let cleaned = unescapeHTMLEntities(source).trimmingCharacters(in: .whitespacesAndNewlines)
            return (cleaned, nil)
        }

        let nsSource = source as NSString
        var parsedTags: [(time: TimeInterval, range: NSRange)] = []
        parsedTags.reserveCapacity(matches.count)
        for match in matches {
            if let time = extractTime(from: match, in: source) {
                parsedTags.append((time: time, range: match.range))
            }
        }

        guard !parsedTags.isEmpty else {
            let stripped = inlineWordTagRegex.stringByReplacingMatches(in: source, range: fullRange, withTemplate: "")
            let cleaned = unescapeHTMLEntities(stripped).trimmingCharacters(in: .whitespacesAndNewlines)
            return (cleaned, nil)
        }

        var segments: [(startTime: TimeInterval, duration: TimeInterval, text: String)] = []
        segments.reserveCapacity(parsedTags.count + 1)

        // Optional leading text appearing before the first `<mm:ss.xx>` tag.
        if parsedTags[0].range.location > 0 {
            let prefixRaw = nsSource.substring(to: parsedTags[0].range.location)
            let prefix = unescapeHTMLEntities(prefixRaw)
            if !prefix.isEmpty {
                let dur = max(0, parsedTags[0].time - lineStartTime)
                segments.append((startTime: lineStartTime, duration: dur, text: prefix))
            }
        }

        for index in parsedTags.indices {
            let tag = parsedTags[index]
            let segStart = tag.range.location + tag.range.length
            let segEnd = (index + 1 < parsedTags.count) ? parsedTags[index + 1].range.location : nsSource.length
            guard segEnd >= segStart else { continue }

            let rawSlice = nsSource.substring(with: NSRange(location: segStart, length: segEnd - segStart))
            let wordText = unescapeHTMLEntities(rawSlice)
            guard !wordText.isEmpty else { continue }

            let duration: TimeInterval
            if index + 1 < parsedTags.count {
                duration = max(0, parsedTags[index + 1].time - tag.time)
            } else {
                duration = 0
            }
            segments.append((startTime: tag.time, duration: duration, text: wordText))
        }

        let words = trimWordSegments(segments)
        let joinedText = words.map(\.text).joined()
        return (joinedText, words.isEmpty ? nil : words)
    }

    internal static func trimWordSegments(
        _ rawSegments: [(startTime: TimeInterval, duration: TimeInterval, text: String)]
    ) -> [LyricWord] {
        var segments = rawSegments

        while !segments.isEmpty {
            let trimmedLeading = segments[0].text.drop(while: { $0.isWhitespace || $0.isNewline })
            if trimmedLeading.isEmpty {
                segments.removeFirst()
            } else {
                segments[0].text = String(trimmedLeading)
                break
            }
        }

        while !segments.isEmpty {
            let lastIndex = segments.count - 1
            var text = segments[lastIndex].text
            while let lastChar = text.last, lastChar.isWhitespace || lastChar.isNewline {
                text.removeLast()
            }
            if text.isEmpty {
                segments.removeLast()
            } else {
                segments[lastIndex].text = text
                break
            }
        }

        return segments.map { LyricWord(startTime: $0.startTime, duration: $0.duration, text: $0.text) }
    }

    private static func sanitizeHeaderValue(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func formatTimestamp(_ seconds: TimeInterval) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let totalCentiseconds = Int((clamped * 100.0).rounded())
        let minutes = totalCentiseconds / 6000
        let secs = (totalCentiseconds % 6000) / 100
        let centis = totalCentiseconds % 100
        return String(format: "[%02d:%02d.%02d]", minutes, secs, centis)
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
                case 5: fraction = fracValue / 100000.0
                case 6: fraction = fracValue / 1000000.0
                default: fraction = fracValue / pow(10.0, Double(fracString.count))
                }
            }
        }

        return minutes * 60.0 + seconds + fraction
    }
}
