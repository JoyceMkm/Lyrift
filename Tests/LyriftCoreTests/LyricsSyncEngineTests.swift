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

    func testIntroBeforeFirstLine() {
        let doc = makeDocument()
        let frame = LyricsSyncEngine.resolve(document: doc, at: 5.0)
        XCTAssertNil(frame.currentIndex)
        XCTAssertNil(frame.currentLine)
        XCTAssertEqual(frame.nextLine?.text, "Line one")
    }

    func testMidTrackResolutionAndProgress() {
        let doc = makeDocument()
        let frame = LyricsSyncEngine.resolve(document: doc, at: 25.0)
        XCTAssertEqual(frame.currentIndex, 1)
        XCTAssertEqual(frame.currentLine?.text, "Line two")
        XCTAssertEqual(frame.currentLine?.translation, "第二行")
        // Skips empty interlude line at 30.0 when computing next displayable line.
        XCTAssertEqual(frame.nextLine?.text, "Line four")
        XCTAssertEqual(frame.lineProgress, 0.5, accuracy: 0.001)
    }

    func testAppliesLrcAndUserOffset() {
        let doc = makeDocument(lrcOffset: 0.5)
        // Playback at 19.0 + lrcOffset 0.5 + userOffset 0.6 = 20.1 -> matches Line two (20.0)
        let frame = LyricsSyncEngine.resolve(document: doc, at: 19.0, userOffset: 0.6)
        XCTAssertEqual(frame.currentIndex, 1)
        XCTAssertEqual(frame.currentLine?.text, "Line two")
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
