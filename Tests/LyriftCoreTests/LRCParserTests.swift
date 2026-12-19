import Foundation
import XCTest
import zlib
@testable import LyriftCore

final class LRCParserTests: XCTestCase {
    func testParsesStandardAndOneToFourDigitFractionalTimestamps() {
        let raw = """
        \u{FEFF}[ar:Radiohead]
        [ti:Creep]
        [offset:+500]
        [00:10.5]One digit fraction
        [00:16.50]When you were here before
        [00:21.125]Couldn't look you in the eye
        [00:25.1234]Four digit fraction
        [01:02:20]You're just like an angel
        """

        let parsed = LRCParser.parse(raw)
        XCTAssertEqual(parsed.offset, 0.5, accuracy: 0.001)
        XCTAssertEqual(parsed.lines.count, 5)
        XCTAssertEqual(parsed.lines[0].time, 10.5, accuracy: 0.0001)
        XCTAssertEqual(parsed.lines[1].time, 16.50, accuracy: 0.0001)
        XCTAssertEqual(parsed.lines[1].text, "When you were here before")
        XCTAssertEqual(parsed.lines[2].time, 21.125, accuracy: 0.0001)
        XCTAssertEqual(parsed.lines[3].time, 25.1234, accuracy: 0.0001)
        XCTAssertEqual(parsed.lines[4].time, 62.20, accuracy: 0.0001)
    }

    func testExpandsMultiTimestampLinesAndSortsChronologically() {
        let raw = """
        [00:30.00][01:30.00]Chorus line
        [00:10.00]Verse one
        [01:00.00]Verse two
        """

        let parsed = LRCParser.parse(raw)
        XCTAssertEqual(parsed.lines.map(\.time), [10.0, 30.0, 60.0, 90.0])
        XCTAssertEqual(parsed.lines[1].text, "Chorus line")
        XCTAssertEqual(parsed.lines[3].text, "Chorus line")
    }

    func testStripsEnhancedAngleBracketInlineWordTimestamps() {
        let raw = "[00:12.00]<00:12.00>Hello <00:12.50>world <00:13.0005>again"
        let parsed = LRCParser.parse(raw)

        XCTAssertEqual(parsed.lines.count, 1)
        XCTAssertEqual(parsed.lines[0].time, 12.0, accuracy: 0.001)
        XCTAssertEqual(parsed.lines[0].text, "Hello world again")
    }

    func testInlineSquareBracketKaraokeTagsDoNotDuplicateLines() {
        let raw = """
        [00:12.00]Hello [00:12.50]world [00:13.00]again
        [00:15.00]你[00:15.20]好[00:15.40]世[00:15.60]界
        [00:20.00][00:40.00]Chorus [00:20.50]karaoke [00:21.00]tag
        """
        let parsed = LRCParser.parse(raw)

        XCTAssertEqual(parsed.lines.count, 4)
        XCTAssertEqual(parsed.lines[0].time, 12.0, accuracy: 0.001)
        XCTAssertEqual(parsed.lines[0].text, "Hello world again")
        XCTAssertEqual(parsed.lines[1].time, 15.0, accuracy: 0.001)
        XCTAssertEqual(parsed.lines[1].text, "你好世界")
        XCTAssertEqual(parsed.lines[2].time, 20.0, accuracy: 0.001)
        XCTAssertEqual(parsed.lines[2].text, "Chorus karaoke tag")
        XCTAssertEqual(parsed.lines[3].time, 40.0, accuracy: 0.001)
        XCTAssertEqual(parsed.lines[3].text, "Chorus karaoke tag")
    }

    func testStrictWeakOrderingSortWithSubMillisecondIntervalsDoesNotCrash() {
        // Construct 60 lines separated by 0.0004s (which previously broke transitivity under `< 0.0005`)
        // in pseudo-shuffled order to verify deterministic, crash-free sorting.
        var rawLines: [String] = []
        for i in stride(from: 59, through: 0, by: -1) {
            let tenThousandths = i * 4 // 0.0004s steps -> 0.0000s to 0.0236s
            let formatted = String(format: "[00:01.%04d]Line %d", tenThousandths, i)
            rawLines.append(formatted)
        }
        // Interleave with ascending order duplicates to stress tie-breaking too.
        for i in 0..<20 {
            rawLines.append(String(format: "[00:02.%04d]Dup %d", i * 4, i))
        }

        let parsed = LRCParser.parse(rawLines.joined(separator: "\n"))
        XCTAssertFalse(parsed.lines.isEmpty)
        for idx in 1..<parsed.lines.count {
            XCTAssertLessThanOrEqual(
                Int((parsed.lines[idx - 1].time * 1000).rounded()),
                Int((parsed.lines[idx].time * 1000).rounded())
            )
        }
    }

    func testFiltersIntroCreditMetadataWithoutStrippingMidSongLyrics() {
        let raw = """
        [00:00.00]作词 : 方文山
        [00:00.00]作曲：周杰伦
        [00:01.00]编曲 : 钟兴民
        [00:02.00]制作人：周杰伦
        [00:03.00]混音 : 杨大纬
        [00:04.00]词：方文山
        [00:05.00]曲：周杰伦
        [00:06.00]Lyricist: Vincent Fang
        [00:07.00]Composer: Jay Chou
        [00:08.00]Arranger: Zhong Xingmin
        [00:12.00]故事的小黄花
        [00:45.00]Composer: I still sing this line mid-song
        [01:10.00]词：这句出现在歌曲中段不应被过滤
        """

        let parsed = LRCParser.parse(raw)
        XCTAssertEqual(parsed.lines.map(\.text), [
            "故事的小黄花",
            "Composer: I still sing this line mid-song",
            "词：这句出现在歌曲中段不应被过滤"
        ])
    }

    func testFiltersPureInstrumentalPlaceholderAndDetectsIt() {
        let pureLRC = """
        [00:00.00]作曲 : 久石让
        [99:00.00]纯音乐，请欣赏
        """
        XCTAssertTrue(LRCParser.isPureInstrumentalPlaceholder(pureLRC))
        XCTAssertTrue(LRCParser.parse(pureLRC).lines.isEmpty)

        let vocalLRC = """
        [00:00.00]纯音乐，请欣赏
        [00:15.00]真正的人声歌词
        """
        XCTAssertFalse(LRCParser.isPureInstrumentalPlaceholder(vocalLRC))
        XCTAssertEqual(LRCParser.parse(vocalLRC).lines.map(\.text), ["真正的人声歌词"])
    }

    func testMergesInterleavedBilingualLinesAndPreservesFirstDistinctTranslation() {
        let raw = """
        [00:15.00]Hello from the other side
        [00:15.00]Hello from the other side
        [00:15.00]来自彼岸的问候
        [00:15.00]Romanization should not overwrite first translation
        [00:20.00]I must've called a thousand times
        [00:20.00]我一定打过上千次电话
        """

        let parsed = LRCParser.parse(raw)
        XCTAssertEqual(parsed.lines.count, 2)
        XCTAssertEqual(parsed.lines[0].text, "Hello from the other side")
        XCTAssertEqual(parsed.lines[0].translation, "来自彼岸的问候")
        XCTAssertEqual(parsed.lines[1].translation, "我一定打过上千次电话")
    }

    func testDuplicateTimestampPrimaryAndTranslationLRCMergePreservesValidTranslations() {
        let primary = """
        [00:10.00]First line
        [00:10.00]内嵌翻译一
        [00:15.00]Second line
        [00:15.00]Second line
        [00:20.00]Third line
        """
        // tlyric repeats the primary text on 00:15.00 before the actual Chinese translation.
        let translation = """
        [00:10.00]外部翻译一
        [00:15.00]Second line
        [00:15.00]第二句翻译
        [00:20.00]第三句翻译
        """

        let parsed = LRCParser.parse(primaryLRC: primary, translationLRC: translation)
        XCTAssertEqual(parsed.lines.count, 3)
        XCTAssertEqual(parsed.lines[0].translation, "内嵌翻译一")
        XCTAssertEqual(parsed.lines[1].translation, "第二句翻译")
        XCTAssertEqual(parsed.lines[2].translation, "第三句翻译")
    }

    func testCombinesPrimaryAndTranslationLRCWithSlightTimestampDrift() {
        let primary = """
        [00:10.00]First line
        [00:15.00]Second line
        [00:20.00]Third line
        """
        let translation = """
        [00:10.08]第一句
        [00:19.95]第三句
        """

        let parsed = LRCParser.parse(primaryLRC: primary, translationLRC: translation)
        XCTAssertEqual(parsed.lines.count, 3)
        XCTAssertEqual(parsed.lines[0].translation, "第一句")
        XCTAssertNil(parsed.lines[1].translation)
        XCTAssertEqual(parsed.lines[2].translation, "第三句")
    }

    func testTranslationLRCOffsetIsAdjustedRelativeToPrimaryOffset() {
        // Primary has offset +500ms -> [00:10.50] plays at 10.0s, [00:20.50] plays at 20.0s.
        let primary = """
        [offset:+500]
        [00:10.50]Hello world
        [00:20.50]Goodbye world
        """
        // Translation has offset -500ms -> [00:09.50] plays at 10.0s, [00:19.50] plays at 20.0s.
        let translation = """
        [offset:-500]
        [00:09.50]你好世界
        [00:19.50]再见世界
        """

        let parsed = LRCParser.parse(primaryLRC: primary, translationLRC: translation)
        XCTAssertEqual(parsed.offset, 0.5, accuracy: 0.001)
        XCTAssertEqual(parsed.lines.count, 2)
        XCTAssertEqual(parsed.lines[0].translation, "你好世界")
        XCTAssertEqual(parsed.lines[1].translation, "再见世界")
    }

    func testTranslationIndexIsConsumedSoClosePrimaryLinesNeverDuplicateTranslation() {
        let primary = """
        [00:10.00]Quick line A
        [00:10.10]Quick line B
        [00:15.00]Later line C
        """
        // Single translation at 10.05 is within 0.18s of BOTH 10.00 and 10.10.
        // It must only attach once and NOT duplicate onto Quick line B.
        let translation = """
        [00:10.05]仅有一句翻译
        [00:15.00]后面的翻译
        """

        let parsed = LRCParser.parse(primaryLRC: primary, translationLRC: translation)
        XCTAssertEqual(parsed.lines.count, 3)
        XCTAssertEqual(parsed.lines[0].translation, "仅有一句翻译")
        XCTAssertNil(parsed.lines[1].translation)
        XCTAssertEqual(parsed.lines[2].translation, "后面的翻译")

        // When a single translation at 10.15 clearly belongs to the second line (10.15 vs 10.00),
        // it attaches to the second line and still does not duplicate.
        let deferred = LRCParser.parse(
            primaryLRC: "[00:10.00]Line A\n[00:10.15]Line B",
            translationLRC: "[00:10.15]属于B的翻译"
        )
        XCTAssertNil(deferred.lines[0].translation)
        XCTAssertEqual(deferred.lines[1].translation, "属于B的翻译")
    }

    // MARK: - Enhanced Word Tags, Karaoke Progress, Entities, High-Precision Timestamps & Serialization

    func testParsesEnhancedInlineWordTagsAndComputesWordDurations() {
        let raw = """
        [00:12.00]<00:12.00>Hello <00:12.50>world <00:13.0005>again
        [00:15.00]<00:15.00>End <00:15.40>tagged<00:16.10>
        [00:18.00]Lead <00:18.60>in<00:19.00>
        [00:20.00][00:40.00]<00:20.00>Chorus <00:20.50>line<00:21.20>
        """
        let parsed = LRCParser.parse(raw)
        XCTAssertEqual(parsed.lines.count, 5)

        // Line 0: trailing word has duration 0 (resolved against lineEndTime at render time).
        let line0Words = parsed.lines[0].words
        XCTAssertEqual(line0Words?.count, 3)
        XCTAssertEqual(parsed.lines[0].text, "Hello world again")
        XCTAssertEqual(line0Words?[0].startTime ?? -1, 12.0, accuracy: 0.0001)
        XCTAssertEqual(line0Words?[0].duration ?? -1, 0.5, accuracy: 0.0001)
        XCTAssertEqual(line0Words?[0].text, "Hello ")
        XCTAssertEqual(line0Words?[1].startTime ?? -1, 12.5, accuracy: 0.0001)
        XCTAssertEqual(line0Words?[1].duration ?? -1, 0.5005, accuracy: 0.0001)
        XCTAssertEqual(line0Words?[1].text, "world ")
        XCTAssertEqual(line0Words?[2].startTime ?? -1, 13.0005, accuracy: 0.0001)
        XCTAssertEqual(line0Words?[2].duration ?? -1, 0.0, accuracy: 0.0001)
        XCTAssertEqual(line0Words?[2].text, "again")

        // Line 1: trailing end tag sets last word duration and emits no empty trailing word.
        let line1Words = parsed.lines[1].words
        XCTAssertEqual(line1Words?.count, 2)
        XCTAssertEqual(parsed.lines[1].text, "End tagged")
        XCTAssertEqual(line1Words?[1].startTime ?? -1, 15.4, accuracy: 0.0001)
        XCTAssertEqual(line1Words?[1].duration ?? -1, 0.7, accuracy: 0.0001)

        // Line 2: text before first <mm:ss> tag starts at line timestamp.
        let line2Words = parsed.lines[2].words
        XCTAssertEqual(line2Words?.count, 2)
        XCTAssertEqual(line2Words?[0].startTime ?? -1, 18.0, accuracy: 0.0001)
        XCTAssertEqual(line2Words?[0].duration ?? -1, 0.6, accuracy: 0.0001)
        XCTAssertEqual(line2Words?[0].text, "Lead ")

        // Multi-timestamp line shifts word timestamps onto the repeated occurrence.
        let repeatWords = parsed.lines[4].words
        XCTAssertEqual(parsed.lines[4].time, 40.0, accuracy: 0.0001)
        XCTAssertEqual(repeatWords?[0].startTime ?? -1, 40.0, accuracy: 0.0001)
        XCTAssertEqual(repeatWords?[1].startTime ?? -1, 40.5, accuracy: 0.0001)
        XCTAssertEqual(repeatWords?[1].duration ?? -1, 0.7, accuracy: 0.0001)
    }

    func testKaraokeProgressWordLevelPiecewiseAndLinearFallback() {
        // Word-timed line with an intentional pause gap between "Hi " (3 chars) and "there" (5 chars) -> total 8 chars.
        let wordLine = LyricLine(
            time: 10.0,
            text: "Hi there",
            words: [
                LyricWord(startTime: 10.0, duration: 1.0, text: "Hi "),
                LyricWord(startTime: 12.0, duration: 2.0, text: "there")
            ]
        )
        XCTAssertEqual(wordLine.karaokeProgress(at: 9.5, lineEndTime: 15.0), 0.0, accuracy: 0.0001)
        XCTAssertEqual(wordLine.karaokeProgress(at: 10.5, lineEndTime: 15.0), 1.5 / 8.0, accuracy: 0.0001)
        // Inside the pause gap [11.0, 12.0), progress holds steady at 3/8.
        XCTAssertEqual(wordLine.karaokeProgress(at: 11.5, lineEndTime: 15.0), 3.0 / 8.0, accuracy: 0.0001)
        XCTAssertEqual(wordLine.karaokeProgress(at: 13.0, lineEndTime: 15.0), (3.0 + 2.5) / 8.0, accuracy: 0.0001)
        XCTAssertEqual(wordLine.karaokeProgress(at: 14.0, lineEndTime: 15.0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(wordLine.karaokeProgress(at: 20.0, lineEndTime: nil), 1.0, accuracy: 0.0001)

        // Trailing zero-duration word sweeps linearly against lineEndTime.
        let openTailLine = LyricLine(
            time: 10.0,
            text: "ABCD",
            words: [
                LyricWord(startTime: 10.0, duration: 1.0, text: "AB"),
                LyricWord(startTime: 11.0, duration: 0.0, text: "CD")
            ]
        )
        XCTAssertEqual(openTailLine.karaokeProgress(at: 12.0, lineEndTime: 13.0), 0.75, accuracy: 0.0001)

        // Non-word-timed line falls back linearly to lineEndTime.
        let plainLine = LyricLine(time: 10.0, text: "Linear line")
        XCTAssertEqual(plainLine.karaokeProgress(at: 9.0, lineEndTime: 14.0), 0.0, accuracy: 0.0001)
        XCTAssertEqual(plainLine.karaokeProgress(at: 10.0, lineEndTime: 14.0), 0.0, accuracy: 0.0001)
        XCTAssertEqual(plainLine.karaokeProgress(at: 12.0, lineEndTime: 14.0), 0.5, accuracy: 0.0001)
        XCTAssertEqual(plainLine.karaokeProgress(at: 16.0, lineEndTime: 14.0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(plainLine.karaokeProgress(at: 9.5, lineEndTime: nil), 0.0, accuracy: 0.0001)
        XCTAssertEqual(plainLine.karaokeProgress(at: 10.5, lineEndTime: nil), 1.0, accuracy: 0.0001)

        // Clamping invariants on LyricWord.
        let clampedWord = LyricWord(startTime: -2.0, duration: -1.0, text: "X")
        XCTAssertEqual(clampedWord.startTime, 0)
        XCTAssertEqual(clampedWord.duration, 0)
    }

    func testSupportsSixDigitFractionsSingleDigitSecondsHTMLEntitiesAndExpandedInstrumentals() {
        let raw = """
        [00:5.20]Don&apos;t stop &amp; &quot;rock&quot; &#39;n&#x27; roll&nbsp;&lt;3&gt;
        [01:02.123456]Six&amp;quot;digit&#10;line
        [00:9.12345]Five digit fraction
        """
        let parsed = LRCParser.parse(raw)
        XCTAssertEqual(parsed.lines.count, 3)
        XCTAssertEqual(parsed.lines[0].time, 5.20, accuracy: 0.0001)
        XCTAssertEqual(parsed.lines[0].text, "Don't stop & \"rock\" 'n' roll <3>")
        XCTAssertEqual(parsed.lines[1].time, 9.12345, accuracy: 0.00001)
        XCTAssertEqual(parsed.lines[2].time, 62.123456, accuracy: 0.000001)
        // Single-pass decoding must not double-unescape `&amp;quot;`.
        XCTAssertEqual(parsed.lines[2].text, "Six&quot;digit line")

        // Expanded instrumental placeholder detection.
        for placeholder in [
            "[00:00.00]此歌曲为没有填词的纯音乐，请您欣赏",
            "[00:00.00]纯音乐，请您欣赏",
            "[00:00.00]纯音乐 无歌词",
            "[00:00.00]Instrumental",
            "[00:00.00][Instrumental]"
        ] {
            XCTAssertTrue(LRCParser.isPureInstrumentalPlaceholder(placeholder), "Expected placeholder: \(placeholder)")
            XCTAssertTrue(LRCParser.parse(placeholder).lines.isEmpty, "Expected empty lines for: \(placeholder)")
        }
        XCTAssertFalse(LRCParser.isPureInstrumentalPlaceholder("[00:10.00]Instrumental break in my heart"))
    }

    func testAlignsTranslationAndRomanizationWhilePreservingWordTimings() {
        let primary = """
        [00:05.00]<00:05.00>夢<00:05.50>ならば<00:06.50>
        [00:10.00]<00:10.00>どれほど<00:11.00>よかったでしょう<00:12.50>
        """
        let translation = """
        [00:05.06]如果这一切都是梦境
        [00:09.94]那该有多好
        """
        let romanization = """
        [00:05.04]yume naraba
        [00:10.05]dore hodo yokatta deshou
        """

        let parsed = LRCParser.parse(
            primaryLRC: primary,
            translationLRC: translation,
            romanizationLRC: romanization
        )
        XCTAssertEqual(parsed.lines.count, 2)
        XCTAssertEqual(parsed.lines[0].text, "夢ならば")
        XCTAssertEqual(parsed.lines[0].translation, "如果这一切都是梦境")
        XCTAssertEqual(parsed.lines[0].romanization, "yume naraba")
        XCTAssertEqual(parsed.lines[0].words?.count, 2)
        XCTAssertEqual(parsed.lines[1].translation, "那该有多好")
        XCTAssertEqual(parsed.lines[1].romanization, "dore hodo yokatta deshou")
        XCTAssertEqual(parsed.lines[1].words?.count, 2)
    }

    func testSerializeRoundTripPreservesMetadataOffsetAndBilingualLines() {
        let doc = LyricsDocument(
            trackID: "sp:export",
            trackName: "Lemon",
            artistName: "Kenshi Yonezu",
            provider: .netease,
            kind: .synced,
            lines: [
                LyricLine(time: 5.25, text: "夢ならばどれほどよかったでしょう", translation: "如果这一切都是梦境该有多好"),
                LyricLine(time: 59.999, text: "Boundary rounding line")
            ],
            lrcOffset: 0.35
        )

        let serialized = LRCParser.serialize(doc)
        XCTAssertTrue(serialized.contains("[ti:Lemon]"))
        XCTAssertTrue(serialized.contains("[ar:Kenshi Yonezu]"))
        XCTAssertTrue(serialized.contains("[offset:350]"))
        XCTAssertTrue(serialized.contains("[00:05.25]夢ならばどれほどよかったでしょう"))
        XCTAssertTrue(serialized.contains("[00:05.25]如果这一切都是梦境该有多好"))
        // 59.999s must round cleanly to [01:00.00], never [00:60.00].
        XCTAssertTrue(serialized.contains("[01:00.00]Boundary rounding line"))
        XCTAssertFalse(serialized.contains("[00:60."))

        let reparsed = LRCParser.parse(serialized)
        XCTAssertEqual(reparsed.offset, 0.35, accuracy: 0.001)
        XCTAssertEqual(reparsed.lines.count, 2)
        XCTAssertEqual(reparsed.lines[0].text, "夢ならばどれほどよかったでしょう")
        XCTAssertEqual(reparsed.lines[0].translation, "如果这一切都是梦境该有多好")
        XCTAssertEqual(reparsed.lines[1].time, 60.0, accuracy: 0.001)
    }

    // MARK: - KRCParser: NetEase YRC & Kugou KRC

    func testKRCParserParsesNetEaseYRCWithTranslationAndRomanization() throws {
        let yrc = """
        {"t":0,"c":[{"tx":"作词: "},{"tx":"米津玄師"}]}
        {"t":1000,"c":[{"tx":"作曲: "},{"tx":"米津玄師"}]}
        [2000,1500](2000,500,0)编曲 : (2500,1000,0)米津玄師
        [5000,3200](5000,600,0)夢(5600,800,0)ならば(6400,1800,0)(yeah)&apos;s
        [9500,2500](9500,1000,0)どれほど(10500,1500,0)よかった
        """
        let tlyric = """
        [00:05.02]如果这一切都是梦境
        [00:09.48]那该有多好
        """
        let romalrc = """
        [00:05.00]yume naraba yeah's
        [00:09.52]dore hodo yokatta
        """

        let parsed = try XCTUnwrap(KRCParser.parseNetEaseYRC(yrc, translationLRC: tlyric, romanizationLRC: romalrc))
        // Intro credit line filtered; JSON headers skipped.
        XCTAssertEqual(parsed.lines.count, 2)
        XCTAssertEqual(parsed.lines[0].time, 5.0, accuracy: 0.001)
        XCTAssertEqual(parsed.lines[0].text, "夢ならば(yeah)'s")
        XCTAssertEqual(parsed.lines[0].translation, "如果这一切都是梦境")
        XCTAssertEqual(parsed.lines[0].romanization, "yume naraba yeah's")

        let words = try XCTUnwrap(parsed.lines[0].words)
        XCTAssertEqual(words.count, 3)
        XCTAssertEqual(words[0], LyricWord(startTime: 5.0, duration: 0.6, text: "夢"))
        XCTAssertEqual(words[1], LyricWord(startTime: 5.6, duration: 0.8, text: "ならば"))
        XCTAssertEqual(words[2], LyricWord(startTime: 6.4, duration: 1.8, text: "(yeah)'s"))

        XCTAssertEqual(parsed.lines[1].translation, "那该有多好")
        XCTAssertEqual(parsed.lines[1].romanization, "dore hodo yokatta")
    }

    func testKRCParserDecryptsAndParsesKugouKRCWithLanguageTracks() throws {
        // Line 0 is an intro credit line; [language] tracks align by raw line index BEFORE filtering intro credits!
        let languageJSON = """
        {
            "version": 1,
            "content": [
                {
                    "type": 0,
                    "lyricContent": [
                        [""],
                        ["yu ", "me ", "na ", "ra ", "ba"],
                        ["do", "re", "ho", "do"]
                    ]
                },
                {
                    "type": 1,
                    "lyricContent": [
                        [""],
                        ["如果这一切都是梦境"],
                        ["该有多好"]
                    ]
                }
            ]
        }
        """
        let langBase64 = Data(languageJSON.utf8).base64EncodedString()
        let rawKRC = """
        [ti:Lemon]
        [offset:250]
        [language:\(langBase64)]
        [1000,1500]<0,500,0>作词：<500,1000,0>米津玄師
        [10000,3000]<0,600,0>夢<600,1400,0>ならば&apos;
        [14000,2500]<0,1000,0>どれ<1000,1500,0>ほど
        """

        let encryptedRaw = try makeKugouKRCPayload(from: rawKRC)
        let encryptedBase64 = Data(encryptedRaw.base64EncodedString().utf8)

        for input in [encryptedRaw, encryptedBase64] {
            let parsed = try XCTUnwrap(KRCParser.decodeAndParseKugouKRC(base64OrRaw: input))
            XCTAssertEqual(parsed.offset, 0.25, accuracy: 0.001)
            XCTAssertEqual(parsed.lines.count, 2)

            XCTAssertEqual(parsed.lines[0].time, 10.0, accuracy: 0.001)
            XCTAssertEqual(parsed.lines[0].text, "夢ならば'")
            XCTAssertEqual(parsed.lines[0].translation, "如果这一切都是梦境")
            XCTAssertEqual(parsed.lines[0].romanization, "yu me na ra ba")

            let words0 = try XCTUnwrap(parsed.lines[0].words)
            XCTAssertEqual(words0.count, 2)
            // Kugou word offsets are relative to lineStartMs (10000ms).
            XCTAssertEqual(words0[0], LyricWord(startTime: 10.0, duration: 0.6, text: "夢"))
            XCTAssertEqual(words0[1], LyricWord(startTime: 10.6, duration: 1.4, text: "ならば'"))

            XCTAssertEqual(parsed.lines[1].time, 14.0, accuracy: 0.001)
            XCTAssertEqual(parsed.lines[1].text, "どれほど")
            XCTAssertEqual(parsed.lines[1].translation, "该有多好")
            XCTAssertEqual(parsed.lines[1].romanization, "do re ho do")
        }

        // Invalid header or corrupted payload safely returns nil.
        XCTAssertNil(KRCParser.decodeAndParseKugouKRC(base64OrRaw: Data("not-krc-data".utf8)))
        XCTAssertNil(KRCParser.decodeAndParseKugouKRC(base64OrRaw: Data("krc1corrupt".utf8)))
    }

    private func makeKugouKRCPayload(from plainKRC: String) throws -> Data {
        let source = Data(plainKRC.utf8)
        let compressed = try zlibCompress(source)
        let key: [UInt8] = [
            0x40, 0x47, 0x61, 0x77, 0x5E, 0x32, 0x74, 0x47,
            0x51, 0x36, 0x31, 0x2D, 0xCE, 0xD2, 0x6E, 0x69
        ]
        var output = Data("krc1".utf8)
        output.reserveCapacity(4 + compressed.count)
        for (index, byte) in compressed.enumerated() {
            output.append(byte ^ key[index & 15])
        }
        return output
    }

    private func zlibCompress(_ data: Data) throws -> Data {
        var stream = z_stream()
        let initStatus = deflateInit_(&stream, Z_DEFAULT_COMPRESSION, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            throw NSError(domain: "zlib", code: Int(initStatus))
        }
        defer { deflateEnd(&stream) }

        let bound = Int(deflateBound(&stream, uLong(data.count)))
        var compressed = Data(count: max(bound, 64))
        var producedCount = 0

        let status: Int32 = data.withUnsafeBytes { srcRaw in
            compressed.withUnsafeMutableBytes { dstRaw in
                guard
                    let srcPtr = srcRaw.bindMemory(to: Bytef.self).baseAddress,
                    let dstPtr = dstRaw.bindMemory(to: Bytef.self).baseAddress
                else {
                    return Z_MEM_ERROR
                }
                stream.next_in = UnsafeMutablePointer(mutating: srcPtr)
                stream.avail_in = uInt(data.count)
                stream.next_out = dstPtr
                stream.avail_out = uInt(dstRaw.count)
                let ret = deflate(&stream, Z_FINISH)
                producedCount = dstRaw.count - Int(stream.avail_out)
                return ret
            }
        }
        guard status == Z_STREAM_END else {
            throw NSError(domain: "zlib", code: Int(status))
        }
        compressed.count = producedCount
        return compressed
    }
}
