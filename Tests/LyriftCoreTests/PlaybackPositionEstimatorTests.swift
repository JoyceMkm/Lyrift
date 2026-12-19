import Foundation
import XCTest
@testable import LyriftCore

final class PlaybackPositionEstimatorTests: XCTestCase {
    private let track = Track(id: "spotify:track:estimator", name: "Song", artist: "Artist", album: "Album", duration: 240)
    private let t0 = Date(timeIntervalSinceReferenceDate: 10_000)

    private func playing(_ position: TimeInterval, at date: Date, track: Track? = nil) -> PlaybackSnapshot {
        PlaybackSnapshot(status: .playing, track: track ?? self.track, position: position, capturedAt: date)
    }

    func testFollowsSnapshotWhenNoCorrectionIsNeeded() {
        var estimator = PlaybackPositionEstimator()
        estimator.update(with: playing(30, at: t0), at: t0)
        XCTAssertEqual(estimator.position(at: t0.addingTimeInterval(2)), 32, accuracy: 0.0001)
        XCTAssertEqual(estimator.timeUntil(position: 35, from: t0.addingTimeInterval(2)) ?? -1, 3, accuracy: 0.0001)
    }

    func testJumpsForwardImmediatelyWhenDisplayIsBehind() {
        var estimator = PlaybackPositionEstimator()
        estimator.update(with: playing(30, at: t0), at: t0)
        let t1 = t0.addingTimeInterval(3)
        // Spotify reports 33.2 while the estimate says 33.0: lyrics were 0.2s late.
        estimator.update(with: playing(33.2, at: t1), at: t1)
        XCTAssertEqual(estimator.position(at: t1), 33.2, accuracy: 0.0001)
        XCTAssertFalse(estimator.isSlewing(at: t1))
    }

    func testSlewsWithoutMovingBackwardsWhenDisplayIsSlightlyAhead() {
        var estimator = PlaybackPositionEstimator()
        estimator.update(with: playing(30, at: t0), at: t0)
        let t1 = t0.addingTimeInterval(3)
        // Spotify reports 32.8 while the estimate says 33.0: display is 0.2s ahead.
        estimator.update(with: playing(32.8, at: t1), at: t1)

        XCTAssertEqual(estimator.position(at: t1), 33.0, accuracy: 0.0001, "Correction must not jump backwards")
        XCTAssertTrue(estimator.isSlewing(at: t1))

        var previous = estimator.position(at: t1)
        for step in 1...20 {
            let now = t1.addingTimeInterval(Double(step) * 0.05)
            let current = estimator.position(at: now)
            XCTAssertGreaterThanOrEqual(current, previous, "Display position must be monotonic while slewing")
            previous = current
        }

        // Slew lasts lead / reduction = 0.2 / 0.25 = 0.8s, after which display equals measurement.
        let settled = t1.addingTimeInterval(1.0)
        XCTAssertFalse(estimator.isSlewing(at: settled))
        XCTAssertEqual(estimator.position(at: settled), 33.8, accuracy: 0.0001)
    }

    func testTimeUntilAccountsForSlowerClockWhileSlewing() {
        var estimator = PlaybackPositionEstimator()
        estimator.update(with: playing(30, at: t0), at: t0)
        let t1 = t0.addingTimeInterval(3)
        estimator.update(with: playing(32.8, at: t1), at: t1)

        // Within the slew: display runs at 0.75×, so 0.3s of lyrics takes 0.4s.
        let soon = estimator.timeUntil(position: 33.3, from: t1) ?? -1
        XCTAssertEqual(soon, 0.4, accuracy: 0.0001)
        XCTAssertEqual(estimator.position(at: t1.addingTimeInterval(soon)), 33.3, accuracy: 0.0001)

        // Beyond the slew: 0.8s of slewing covers 0.6s, the rest runs at 1×.
        let later = estimator.timeUntil(position: 35.0, from: t1) ?? -1
        XCTAssertEqual(later, 0.8 + 1.4, accuracy: 0.0001)
        XCTAssertEqual(estimator.position(at: t1.addingTimeInterval(later)), 35.0, accuracy: 0.0001)
    }

    func testSnapsForSeeksTrackChangesAndPause() {
        var estimator = PlaybackPositionEstimator()
        estimator.update(with: playing(30, at: t0), at: t0)
        let t1 = t0.addingTimeInterval(1)

        // Backward seek larger than the slew window snaps.
        estimator.update(with: playing(10, at: t1), at: t1)
        XCTAssertEqual(estimator.position(at: t1), 10, accuracy: 0.0001)

        // Track change snaps even for a tiny difference.
        let other = Track(id: "spotify:track:other", name: "Other", artist: "Artist", album: "Album", duration: 200)
        estimator.update(with: playing(10.9, at: t1.addingTimeInterval(1), track: other), at: t1.addingTimeInterval(1))
        XCTAssertEqual(estimator.position(at: t1.addingTimeInterval(1)), 10.9, accuracy: 0.0001)

        // Pausing freezes the position and stops scheduling.
        let paused = PlaybackSnapshot(status: .paused, track: other, position: 11.5, capturedAt: t1.addingTimeInterval(2))
        estimator.update(with: paused, at: t1.addingTimeInterval(2))
        XCTAssertEqual(estimator.position(at: t1.addingTimeInterval(10)), 11.5, accuracy: 0.0001)
        XCTAssertNil(estimator.timeUntil(position: 20, from: t1.addingTimeInterval(10)))
    }

    func testDisplayLeadShowsNextLineSlightlyEarly() {
        let document = LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .lrclib,
            kind: .synced,
            lines: [LyricLine(time: 10, text: "First"), LyricLine(time: 20, text: "Second")]
        )
        let lead = LyricsSyncEngine.defaultDisplayLeadTime
        let frame = LyricsSyncEngine.resolve(document: document, at: 20 - lead / 2, userOffset: lead)
        XCTAssertEqual(frame.currentLine?.text, "Second")
        let early = LyricsSyncEngine.resolve(document: document, at: 20 - lead * 2, userOffset: lead)
        XCTAssertEqual(early.currentLine?.text, "First")
        XCTAssertEqual(early.nextTransitionTime ?? 0, 20 - lead, accuracy: 0.0001)
    }

    func testPlaybackClockAdvancesMonotonically() async throws {
        let first = PlaybackClock.now()
        try await Task.sleep(nanoseconds: 20_000_000)
        let second = PlaybackClock.now()
        XCTAssertGreaterThan(second.timeIntervalSince(first), 0.01)
        XCTAssertLessThan(second.timeIntervalSince(first), 2.0)
    }
}
