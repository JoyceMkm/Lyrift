import Foundation
import zlib

/// Parses syllable/word-timed karaoke lyrics from NetEase `YRC` and Kugou `KRC` formats
/// using macOS's built-in `zlib` with zero external dependencies.
public enum KRCParser {
    private static let krcMagic: [UInt8] = [0x6B, 0x72, 0x63, 0x31] // "krc1"
    private static let kugouXORKey: [UInt8] = [
        0x40, 0x47, 0x61, 0x77, 0x5E, 0x32, 0x74, 0x47,
        0x51, 0x36, 0x31, 0x2D, 0xCE, 0xD2, 0x6E, 0x69
    ]

    private static let lineHeaderRegex = try! NSRegularExpression(
        pattern: #"^\[(\d+),(\d+)\]"#
    )
    private static let yrcWordRegex = try! NSRegularExpression(
        pattern: #"\((\d+),(\d+)(?:,[^)]*)?\)"#
    )
    private static let krcWordRegex = try! NSRegularExpression(
        pattern: #"<(\d+),(\d+)(?:,[^>]*)?>"#
    )
    private static let offsetRegex = try! NSRegularExpression(
        pattern: #"^\[offset:\s*([+-]?\d+)\s*\]$"#,
        options: [.caseInsensitive]
    )
    private static let languageHeaderRegex = try! NSRegularExpression(
        pattern: #"^\[language:\s*([^\]]+?)\s*\]$"#,
        options: [.caseInsensitive]
    )

    private struct KRCLanguagePayload: Decodable {
        let content: [KRCLanguageTrack]?
    }

    private struct KRCLanguageTrack: Decodable {
        let type: Int?
        let lyricContent: [[String]]?
    }

    // MARK: - NetEase YRC

    /// Parses NetEase Cloud Music word-timed `YRC` lyrics (`[lineStartMs,lineDurMs](wordStartMs,wordDurMs,0)text`),
    /// skipping JSON metadata headers (`{"t":...}`), filtering intro credit lines, unescaping HTML entities,
    /// and attaching aligned `translationLRC` and `romanizationLRC`.
    public static func parseNetEaseYRC(
        _ raw: String,
        translationLRC: String? = nil,
        romanizationLRC: String? = nil,
        tolerance: TimeInterval = 0.18
    ) -> ParsedLRC? {
        let cleanedRaw = raw.replacingOccurrences(of: "\u{FEFF}", with: "")
        var entries: [(timeMs: Int, time: TimeInterval, text: String, words: [LyricWord]?, order: Int)] = []
        var offsetSeconds: TimeInterval = 0
        var orderCounter = 0

        for rawLine in cleanedRaw.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            // Skip JSON metadata header/footer lines emitted by NetEase YRC (`{"t":0,"c":[...]}`).
            if trimmed.hasPrefix("{") && trimmed.hasSuffix("}") {
                continue
            }

            let fullRange = NSRange(trimmed.startIndex..., in: trimmed)
            if let offsetMatch = offsetRegex.firstMatch(in: trimmed, range: fullRange),
               let valueRange = Range(offsetMatch.range(at: 1), in: trimmed),
               let ms = Double(trimmed[valueRange])
            {
                offsetSeconds = ms / 1000.0
                continue
            }

            guard let headerMatch = lineHeaderRegex.firstMatch(in: trimmed, range: fullRange),
                  let startRange = Range(headerMatch.range(at: 1), in: trimmed),
                  let lineStartMs = Int(trimmed[startRange])
            else {
                continue
            }

            let nsLine = trimmed as NSString
            let bodyStart = headerMatch.range.location + headerMatch.range.length
            let body = nsLine.substring(from: bodyStart)
            let bodyRange = NSRange(body.startIndex..., in: body)
            let wordMatches = yrcWordRegex.matches(in: body, range: bodyRange)

            let lineTime = Double(lineStartMs) / 1000.0
            let lineText: String
            let lineWords: [LyricWord]?

            if !wordMatches.isEmpty {
                let nsBody = body as NSString
                var segments: [(startTime: TimeInterval, duration: TimeInterval, text: String)] = []
                segments.reserveCapacity(wordMatches.count)

                for index in wordMatches.indices {
                    let match = wordMatches[index]
                    guard
                        let wsRange = Range(match.range(at: 1), in: body),
                        let wdRange = Range(match.range(at: 2), in: body),
                        let wordStartMs = Double(body[wsRange]),
                        let wordDurMs = Double(body[wdRange])
                    else {
                        continue
                    }

                    let textStart = match.range.location + match.range.length
                    let textEnd = (index + 1 < wordMatches.count) ? wordMatches[index + 1].range.location : nsBody.length
                    guard textEnd >= textStart else { continue }

                    let rawSlice = nsBody.substring(with: NSRange(location: textStart, length: textEnd - textStart))
                    let wordText = LRCParser.unescapeHTMLEntities(rawSlice)
                    guard !wordText.isEmpty else { continue }

                    segments.append((
                        startTime: wordStartMs / 1000.0,
                        duration: wordDurMs / 1000.0,
                        text: wordText
                    ))
                }

                let trimmedWords = LRCParser.trimWordSegments(segments)
                lineText = trimmedWords.map(\.text).joined()
                lineWords = trimmedWords.isEmpty ? nil : trimmedWords
            } else {
                lineText = LRCParser.unescapeHTMLEntities(body).trimmingCharacters(in: .whitespacesAndNewlines)
                lineWords = nil
            }

            entries.append((timeMs: lineStartMs, time: lineTime, text: lineText, words: lineWords, order: orderCounter))
            orderCounter += 1
        }

        guard !entries.isEmpty else { return nil }

        entries.sort {
            if $0.timeMs != $1.timeMs {
                return $0.timeMs < $1.timeMs
            }
            return $0.order < $1.order
        }

        var lines: [LyricLine] = []
        var lineTimeMs: [Int] = []
        lines.reserveCapacity(entries.count)
        var seenRealLyric = false

        for entry in entries {
            if LRCParser.isInstrumentalPlaceholderText(entry.text) {
                continue
            }
            if LRCParser.isIntroCreditLine(entry.text, at: entry.time, seenRealLyric: seenRealLyric) {
                continue
            }
            if !entry.text.isEmpty {
                seenRealLyric = true
            }

            if let lastMs = lineTimeMs.last, lastMs == entry.timeMs {
                let lastIndex = lines.count - 1
                let last = lines[lastIndex]
                if last.text.isEmpty && !entry.text.isEmpty {
                    lines[lastIndex] = LyricLine(
                        time: last.time,
                        text: entry.text,
                        translation: last.translation,
                        romanization: last.romanization,
                        words: entry.words ?? last.words
                    )
                } else if !entry.text.isEmpty && last.translation == nil && entry.text != last.text {
                    lines[lastIndex] = LyricLine(
                        time: last.time,
                        text: last.text,
                        translation: entry.text,
                        romanization: last.romanization,
                        words: last.words
                    )
                }
            } else {
                lines.append(LyricLine(time: entry.time, text: entry.text, words: entry.words))
                lineTimeMs.append(entry.timeMs)
            }
        }

        guard !lines.isEmpty else { return nil }

        let parsed = ParsedLRC(lines: lines, offset: offsetSeconds)
        return LRCParser.attachSecondaryTracks(
            to: parsed,
            translationLRC: translationLRC,
            romanizationLRC: romanizationLRC,
            tolerance: tolerance
        )
    }

    // MARK: - Kugou KRC

    /// Decrypts (verifying `"krc1"`, XOR with Kugou 16-byte key, zlib inflate) and parses Kugou `KRC` data
    /// (accepting either raw KRC bytes or Base64-encoded KRC data), including word timings and `[language:...]`
    /// translation (`type == 1`) & romanization (`type == 0`) tracks.
    public static func decodeAndParseKugouKRC(base64OrRaw data: Data) -> ParsedLRC? {
        guard let decodedText = decodeKugouKRCText(base64OrRaw: data) else {
            return nil
        }
        return parseKugouKRCText(decodedText)
    }

    internal static func hasKRCHeader(_ data: Data) -> Bool {
        guard data.count > 4 else { return false }
        let start = data.startIndex
        return data[start] == krcMagic[0]
            && data[data.index(start, offsetBy: 1)] == krcMagic[1]
            && data[data.index(start, offsetBy: 2)] == krcMagic[2]
            && data[data.index(start, offsetBy: 3)] == krcMagic[3]
    }

    internal static func decodeKugouKRCText(base64OrRaw data: Data) -> String? {
        guard !data.isEmpty else { return nil }

        let rawKRC: Data
        if hasKRCHeader(data) {
            rawKRC = data
        } else if let b64 = Data(base64Encoded: data, options: .ignoreUnknownCharacters),
                  hasKRCHeader(b64)
        {
            rawKRC = b64
        } else {
            return nil
        }

        let encryptedCount = rawKRC.count - 4
        guard encryptedCount > 0, encryptedCount <= 2 * 1024 * 1024 else { return nil }

        var decrypted = Data(count: encryptedCount)
        rawKRC.withUnsafeBytes { srcRaw in
            decrypted.withUnsafeMutableBytes { dstRaw in
                guard
                    let src = srcRaw.bindMemory(to: UInt8.self).baseAddress,
                    let dst = dstRaw.bindMemory(to: UInt8.self).baseAddress
                else {
                    return
                }
                for i in 0..<encryptedCount {
                    dst[i] = src[i + 4] ^ kugouXORKey[i & 15]
                }
            }
        }

        guard let inflated = inflateZlib(decrypted) else {
            return nil
        }
        return LRCParser.decodeText(from: inflated).replacingOccurrences(of: "\u{FEFF}", with: "")
    }

    internal static func isPureInstrumentalKRC(_ raw: String) -> Bool {
        let cleanedRaw = raw.replacingOccurrences(of: "\u{FEFF}", with: "")
        var foundPlaceholder = false
        var hasRealLyric = false

        for rawLine in cleanedRaw.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let fullRange = NSRange(trimmed.startIndex..., in: trimmed)
            guard let headerMatch = lineHeaderRegex.firstMatch(in: trimmed, range: fullRange) else {
                continue
            }
            let body = (trimmed as NSString).substring(from: headerMatch.range.location + headerMatch.range.length)
            let bodyRange = NSRange(body.startIndex..., in: body)
            let plain = krcWordRegex.stringByReplacingMatches(in: body, range: bodyRange, withTemplate: "")
            let text = LRCParser.unescapeHTMLEntities(plain).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            if LRCParser.isInstrumentalPlaceholderText(text) {
                foundPlaceholder = true
            } else if LRCParser.isCreditMetadataText(text) {
                continue
            } else {
                hasRealLyric = true
            }
        }

        return foundPlaceholder && !hasRealLyric
    }

    internal static func parseKugouKRCText(_ raw: String) -> ParsedLRC? {
        let cleanedRaw = raw.replacingOccurrences(of: "\u{FEFF}", with: "")
        var offsetSeconds: TimeInterval = 0
        var translationLines: [[String]] = []
        var romanizationLines: [[String]] = []

        struct RawKRCLine {
            let rawIndex: Int
            let timeMs: Int
            let time: TimeInterval
            let text: String
            let words: [LyricWord]?
        }

        var rawLines: [RawKRCLine] = []

        for rawLine in cleanedRaw.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let fullRange = NSRange(trimmed.startIndex..., in: trimmed)

            if let offsetMatch = offsetRegex.firstMatch(in: trimmed, range: fullRange),
               let valueRange = Range(offsetMatch.range(at: 1), in: trimmed),
               let ms = Double(trimmed[valueRange])
            {
                offsetSeconds = ms / 1000.0
                continue
            }

            if let langMatch = languageHeaderRegex.firstMatch(in: trimmed, range: fullRange),
               let b64Range = Range(langMatch.range(at: 1), in: trimmed),
               let langData = Data(base64Encoded: String(trimmed[b64Range]), options: .ignoreUnknownCharacters),
               let payload = try? JSONDecoder().decode(KRCLanguagePayload.self, from: langData),
               let tracks = payload.content
            {
                for track in tracks {
                    guard let content = track.lyricContent, !content.isEmpty else { continue }
                    if track.type == 1 && translationLines.isEmpty {
                        translationLines = content
                    } else if track.type == 0 && romanizationLines.isEmpty {
                        romanizationLines = content
                    }
                }
                continue
            }

            guard let headerMatch = lineHeaderRegex.firstMatch(in: trimmed, range: fullRange),
                  let startRange = Range(headerMatch.range(at: 1), in: trimmed),
                  let lineStartMs = Int(trimmed[startRange])
            else {
                continue
            }

            let nsLine = trimmed as NSString
            let body = nsLine.substring(from: headerMatch.range.location + headerMatch.range.length)
            let bodyRange = NSRange(body.startIndex..., in: body)
            let wordMatches = krcWordRegex.matches(in: body, range: bodyRange)

            let lineTime = Double(lineStartMs) / 1000.0
            let lineText: String
            let lineWords: [LyricWord]?

            if !wordMatches.isEmpty {
                let nsBody = body as NSString
                var segments: [(startTime: TimeInterval, duration: TimeInterval, text: String)] = []
                segments.reserveCapacity(wordMatches.count)

                for index in wordMatches.indices {
                    let match = wordMatches[index]
                    guard
                        let offsetRange = Range(match.range(at: 1), in: body),
                        let durRange = Range(match.range(at: 2), in: body),
                        let wordOffsetMs = Double(body[offsetRange]),
                        let wordDurMs = Double(body[durRange])
                    else {
                        continue
                    }

                    let textStart = match.range.location + match.range.length
                    let textEnd = (index + 1 < wordMatches.count) ? wordMatches[index + 1].range.location : nsBody.length
                    guard textEnd >= textStart else { continue }

                    let rawSlice = nsBody.substring(with: NSRange(location: textStart, length: textEnd - textStart))
                    let wordText = LRCParser.unescapeHTMLEntities(rawSlice)
                    guard !wordText.isEmpty else { continue }

                    segments.append((
                        startTime: (Double(lineStartMs) + wordOffsetMs) / 1000.0,
                        duration: wordDurMs / 1000.0,
                        text: wordText
                    ))
                }

                let trimmedWords = LRCParser.trimWordSegments(segments)
                lineText = trimmedWords.map(\.text).joined()
                lineWords = trimmedWords.isEmpty ? nil : trimmedWords
            } else {
                lineText = LRCParser.unescapeHTMLEntities(body).trimmingCharacters(in: .whitespacesAndNewlines)
                lineWords = nil
            }

            rawLines.append(RawKRCLine(
                rawIndex: rawLines.count,
                timeMs: lineStartMs,
                time: lineTime,
                text: lineText,
                words: lineWords
            ))
        }

        guard !rawLines.isEmpty else { return nil }

        // Attach `[language]` translation/romanization by raw KRC line index BEFORE filtering intro credits
        // so credit lines do not shift subsequent translations/romanizations off by one.
        var enriched: [(timeMs: Int, line: LyricLine, order: Int)] = []
        enriched.reserveCapacity(rawLines.count)

        for rawLine in rawLines {
            var translation: String?
            if rawLine.rawIndex < translationLines.count {
                let candidate = joinLanguageSegments(translationLines[rawLine.rawIndex], isRomanization: false)
                if !candidate.isEmpty && candidate != rawLine.text {
                    translation = candidate
                }
            }

            var romanization: String?
            if rawLine.rawIndex < romanizationLines.count {
                let candidate = joinLanguageSegments(romanizationLines[rawLine.rawIndex], isRomanization: true)
                if !candidate.isEmpty && candidate != rawLine.text {
                    romanization = candidate
                }
            }

            let line = LyricLine(
                time: rawLine.time,
                text: rawLine.text,
                translation: translation,
                romanization: romanization,
                words: rawLine.words
            )
            enriched.append((timeMs: rawLine.timeMs, line: line, order: rawLine.rawIndex))
        }

        enriched.sort {
            if $0.timeMs != $1.timeMs {
                return $0.timeMs < $1.timeMs
            }
            return $0.order < $1.order
        }

        var finalLines: [LyricLine] = []
        finalLines.reserveCapacity(enriched.count)
        var seenRealLyric = false

        for entry in enriched {
            let line = entry.line
            if LRCParser.isInstrumentalPlaceholderText(line.text) {
                continue
            }
            if LRCParser.isIntroCreditLine(line.text, at: line.time, seenRealLyric: seenRealLyric) {
                continue
            }
            if !line.text.isEmpty {
                seenRealLyric = true
            }
            finalLines.append(line)
        }

        guard !finalLines.isEmpty else { return nil }
        return ParsedLRC(lines: finalLines, offset: offsetSeconds)
    }

    private static func joinLanguageSegments(_ segments: [String], isRomanization: Bool) -> String {
        guard !segments.isEmpty else { return "" }
        let joined: String
        if !isRomanization || segments.count == 1 {
            joined = segments.joined()
        } else if segments.contains(where: { $0.contains(" ") || $0.contains("\t") }) {
            joined = segments.joined()
        } else {
            joined = segments.joined(separator: " ")
        }
        return LRCParser.unescapeHTMLEntities(joined).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func inflateZlib(_ compressed: Data) -> Data? {
        guard !compressed.isEmpty else { return nil }

        let maxOutputBytes = 4 * 1024 * 1024
        var stream = z_stream()
        let initStatus = inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        let chunkSize = 16 * 1024
        var output = Data()
        output.reserveCapacity(min(compressed.count * 4, maxOutputBytes))
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let status: Int32 = compressed.withUnsafeBytes { rawInput in
            guard let baseAddress = rawInput.bindMemory(to: Bytef.self).baseAddress else {
                return Z_DATA_ERROR
            }
            stream.next_in = UnsafeMutablePointer(mutating: baseAddress)
            stream.avail_in = uInt(compressed.count)

            var ret: Int32 = Z_OK
            repeat {
                ret = buffer.withUnsafeMutableBytes { rawOut in
                    guard let outPtr = rawOut.bindMemory(to: Bytef.self).baseAddress else {
                        return Z_MEM_ERROR
                    }
                    stream.next_out = outPtr
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }

                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    if output.count + produced > maxOutputBytes {
                        return Z_MEM_ERROR
                    }
                    output.append(buffer, count: produced)
                }
            } while ret == Z_OK

            return ret
        }

        guard status == Z_STREAM_END else { return nil }
        return output
    }
}
