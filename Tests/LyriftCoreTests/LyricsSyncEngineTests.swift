import Foundation
import XCTest
@testable import LyriftCore

final class LyricsSyncEngineTests: XCTestCase {
    private func makeDocument(lrcOffset: TimeInterval = 0) -> LyricsDocument {
        LyricsDocument(
            trackID: "spotify:track:test",
            trackName: "Test Song",
            artistName: "Test Artist",
            provider: .lrclib,
            kind: .synced,
            lines: [
                LyricLine(time: 10.0, text: "Line one"),
                LyricLine(time: 20.0, text: "Line two", translation: "第二行"),
                LyricLine(time: 30.0, text: ""),
                LyricLine(time: 40.0, text: "Line four")
            ],
            lrcOffset: lrcOffset
        )
    }

    func testIntroBeforeFirstLineAndNextTransitionTime() {
        let doc = makeDocument(lrcOffset: 0.5)
        let frame = LyricsSyncEngine.resolve(document: doc, at: 5.0, userOffset: -1.0)
        XCTAssertNil(frame.currentIndex)
        XCTAssertNil(frame.currentLine)
        XCTAssertEqual(frame.nextLine?.text, "Line one")
        // Transition to lines[0] (10.0) occurs at playback = 10.0 - 0.5 - (-1.0) = 10.5
        XCTAssertEqual(frame.nextTransitionTime ?? -1, 10.5, accuracy: 0.001)
    }

    func testNegativeUserOffsetDelaysZeroTimestampOpeningLine() {
        let doc = LyricsDocument(
            trackID: "spotify:track:zero",
            trackName: "Zero Start",
            artistName: "Artist",
            provider: .lrclib,
            kind: .synced,
            lines: [
                LyricLine(time: 0.0, text: "Immediate opening line"),
                LyricLine(time: 8.0, text: "Second line")
            ]
        )

        // At playback 0.5s with userOffset -2.0s, effectiveTime is -1.5s (< 0.0s),
        // so opening line must NOT show yet and nextTransitionTime must be 2.0s.
        let beforeOpening = LyricsSyncEngine.resolve(document: doc, at: 0.5, userOffset: -2.0)
        XCTAssertNil(beforeOpening.currentIndex)
        XCTAssertNil(beforeOpening.currentLine)
        XCTAssertEqual(beforeOpening.nextLine?.text, "Immediate opening line")
        XCTAssertEqual(beforeOpening.effectivePosition, -1.5, accuracy: 0.001)
        XCTAssertEqual(beforeOpening.nextTransitionTime ?? -1, 2.0, accuracy: 0.001)

        // At playback 2.0s with userOffset -2.0s, effectiveTime reaches 0.0s -> opening line activates.
        let atOpening = LyricsSyncEngine.resolve(document: doc, at: 2.0, userOffset: -2.0)
        XCTAssertEqual(atOpening.currentIndex, 0)
        XCTAssertEqual(atOpening.currentLine?.text, "Immediate opening line")
        XCTAssertEqual(atOpening.nextTransitionTime ?? -1, 10.0, accuracy: 0.001)
    }

    func testMidTrackResolutionProgressAndNextTransitionTime() {
        let doc = makeDocument()
        let frame = LyricsSyncEngine.resolve(document: doc, at: 25.0)
        XCTAssertEqual(frame.currentIndex, 1)
        XCTAssertEqual(frame.currentLine?.text, "Line two")
        XCTAssertEqual(frame.currentLine?.translation, "第二行")
        // Skips empty interlude line at 30.0 when computing next displayable line.
        XCTAssertEqual(frame.nextLine?.text, "Line four")
        XCTAssertEqual(frame.lineProgress, 0.5, accuracy: 0.001)
        // Next transition occurs at lines[2].time (30.0), even though it's an empty interlude line.
        XCTAssertEqual(frame.nextTransitionTime ?? -1, 30.0, accuracy: 0.001)

        // On final line, there is no further transition.
        let finalFrame = LyricsSyncEngine.resolve(document: doc, at: 42.0, trackDuration: 50.0)
        XCTAssertEqual(finalFrame.currentIndex, 3)
        XCTAssertEqual(finalFrame.currentLine?.text, "Line four")
        XCTAssertNil(finalFrame.nextLine)
        XCTAssertNil(finalFrame.nextTransitionTime)
    }

    func testAppliesLrcAndUserOffsetAndComputesAdjustedTransition() {
        let doc = makeDocument(lrcOffset: 0.5)
        // Playback at 19.0 + lrcOffset 0.5 + userOffset 0.6 = 20.1 -> matches Line two (20.0)
        let frame = LyricsSyncEngine.resolve(document: doc, at: 19.0, userOffset: 0.6)
        XCTAssertEqual(frame.currentIndex, 1)
        XCTAssertEqual(frame.currentLine?.text, "Line two")
        // Next line is at 30.0 -> playback transition = 30.0 - 0.5 - 0.6 = 28.9
        XCTAssertEqual(frame.nextTransitionTime ?? -1, 28.9, accuracy: 0.001)
    }

    func testNonSyncedDocumentHasNilNextTransitionTime() {
        let plain = LyricsDocument(
            trackID: "t",
            trackName: "Plain",
            artistName: "Artist",
            provider: .lrclib,
            kind: .plain,
            lines: [],
            plainText: "Just plain text"
        )
        let frame = LyricsSyncEngine.resolve(document: plain, at: 10.0)
        XCTAssertNil(frame.currentIndex)
        XCTAssertNil(frame.nextTransitionTime)
    }

    func testDriftResyncThreshold() {
        XCTAssertFalse(LyricsSyncEngine.shouldResync(estimatedPosition: 10.0, measuredPosition: 10.2))
        XCTAssertTrue(LyricsSyncEngine.shouldResync(estimatedPosition: 10.0, measuredPosition: 10.5))
        XCTAssertTrue(LyricsSyncEngine.shouldResync(estimatedPosition: 45.0, measuredPosition: 12.0))
    }

    func testSnapshotInterpolationOnlyAdvancesWhilePlaying() {
        let anchor = Date(timeIntervalSince1970: 1000)
        let track = Track(id: "t1", name: "Song", artist: "Artist", duration: 120)

        let playing = PlaybackSnapshot(status: .playing, track: track, position: 10, capturedAt: anchor)
        XCTAssertEqual(playing.interpolatedPosition(at: anchor.addingTimeInterval(3.5)), 13.5, accuracy: 0.001)

        let paused = PlaybackSnapshot(status: .paused, track: track, position: 10, capturedAt: anchor)
        XCTAssertEqual(paused.interpolatedPosition(at: anchor.addingTimeInterval(3.5)), 10.0, accuracy: 0.001)

        // Clamps to duration
        XCTAssertEqual(playing.interpolatedPosition(at: anchor.addingTimeInterval(200)), 120.0, accuracy: 0.001)
    }
}
