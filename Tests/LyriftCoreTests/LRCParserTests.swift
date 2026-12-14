import Foundation
import XCTest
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
}
