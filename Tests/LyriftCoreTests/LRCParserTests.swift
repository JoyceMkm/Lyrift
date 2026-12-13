import Foundation
import XCTest
@testable import LyriftCore

final class LRCParserTests: XCTestCase {
    func testParsesStandardAndMillisecondTimestamps() {
        let raw = """
        [ar:Radiohead]
        [ti:Creep]
        [offset:+500]
        [00:16.50]When you were here before
        [00:21.125]Couldn't look you in the eye
        [01:02:20]You're just like an angel
        """

        let parsed = LRCParser.parse(raw)
        XCTAssertEqual(parsed.offset, 0.5, accuracy: 0.001)
        XCTAssertEqual(parsed.lines.count, 3)
        XCTAssertEqual(parsed.lines[0].time, 16.50, accuracy: 0.001)
        XCTAssertEqual(parsed.lines[0].text, "When you were here before")
        XCTAssertEqual(parsed.lines[1].time, 21.125, accuracy: 0.001)
        XCTAssertEqual(parsed.lines[2].time, 62.20, accuracy: 0.001)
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

    func testStripsEnhancedInlineWordTimestamps() {
        let raw = "[00:12.00]<00:12.00>Hello <00:12.50>world <00:13.00>again"
        let parsed = LRCParser.parse(raw)

        XCTAssertEqual(parsed.lines.count, 1)
        XCTAssertEqual(parsed.lines[0].text, "Hello world again")
    }

    func testMergesInterleavedBilingualLinesWithSameTimestamp() {
        let raw = """
        [00:15.00]Hello from the other side
        [00:15.00]来自彼岸的问候
        [00:20.00]I must've called a thousand times
        [00:20.00]我一定打过上千次电话
        """

        let parsed = LRCParser.parse(raw)
        XCTAssertEqual(parsed.lines.count, 2)
        XCTAssertEqual(parsed.lines[0].text, "Hello from the other side")
        XCTAssertEqual(parsed.lines[0].translation, "来自彼岸的问候")
        XCTAssertEqual(parsed.lines[1].translation, "我一定打过上千次电话")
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
}
