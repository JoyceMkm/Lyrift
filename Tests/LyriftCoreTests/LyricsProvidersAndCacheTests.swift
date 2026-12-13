import Foundation
import XCTest
@testable import LyriftCore

final class LyricsProvidersAndCacheTests: XCTestCase {
    func testTrackCleaningRemovesRemasterAndFeaturingTags() {
        let t1 = Track(id: "1", name: "Bohemian Rhapsody - Remastered 2011", artist: "Queen")
        XCTAssertEqual(t1.cleanedName, "Bohemian Rhapsody")

        let t2 = Track(id: "2", name: "Starboy (feat. Daft Punk)", artist: "The Weeknd, Daft Punk")
        XCTAssertEqual(t2.cleanedName, "Starboy")
        XCTAssertEqual(t2.primaryArtist, "The Weeknd")
    }

    func testLRCLIBCandidateSelectionPrefersSyncedAndMatchingDuration() {
        let track = Track(id: "sp1", name: "Yellow", artist: "Coldplay", duration: 266)
        let wrongLive = LRCLIBRecord(
            id: 1,
            trackName: "Yellow (Live in Buenos Aires)",
            artistName: "Coldplay",
            albumName: "Live",
            duration: 330,
            instrumental: false,
            plainLyrics: "Look at the stars",
            syncedLyrics: "[00:10.00]Look at the stars"
        )
        let studioSynced = LRCLIBRecord(
            id: 2,
            trackName: "Yellow",
            artistName: "Coldplay",
            albumName: "Parachutes",
            duration: 267,
            instrumental: false,
            plainLyrics: "Look at the stars",
            syncedLyrics: "[00:35.00]Look at the stars"
        )
        let studioPlain = LRCLIBRecord(
            id: 3,
            trackName: "Yellow",
            artistName: "Coldplay",
            albumName: "Parachutes",
            duration: 266,
            instrumental: false,
            plainLyrics: "Look at the stars",
            syncedLyrics: nil
        )

        let selected = LRCLIBProvider.selectBestCandidate([wrongLive, studioPlain, studioSynced], for: track)
        XCTAssertEqual(selected?.id, 2)
    }

    func testNetEaseLyricConversionMergesTranslations() {
        let track = Track(id: "sp2", name: "Lemon", artist: "Kenshi Yonezu", duration: 255)
        let response = NetEaseLyricResponse(
            nolyric: false,
            uncollected: false,
            lrc: NetEaseLyricPayload(lyric: "[00:01.00]夢ならばどれほどよかったでしょう"),
            tlyric: NetEaseLyricPayload(lyric: "[00:01.00]如果这一切都是梦境该有多好")
        )

        let doc = NetEaseProvider.convertLyricResponse(response, for: track)
        XCTAssertEqual(doc?.provider, .netease)
        XCTAssertEqual(doc?.kind, .synced)
        XCTAssertEqual(doc?.hasTranslation, true)
        XCTAssertEqual(doc?.lines.first?.translation, "如果这一切都是梦境该有多好")
    }

    func testLyricsCachePersistsDocumentsAndOffsetsSeparately() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cache = LyricsCache(
            baseCacheDirectory: tempDir.appendingPathComponent("cache"),
            baseSupportDirectory: tempDir.appendingPathComponent("support")
        )

        let track = Track(id: "spotify:track:abc123", name: "晴天", artist: "周杰伦", duration: 269)
        let doc = LyricsDocument(
            trackID: track.id,
            trackName: track.name,
            artistName: track.artist,
            provider: .netease,
            kind: .synced,
            lines: [LyricLine(time: 28.0, text: "故事的小黄花")]
        )

        await cache.saveLyrics(doc, for: track)
        await cache.saveOffset(0.5, for: track)

        let loaded = await cache.loadLyrics(for: track)
        XCTAssertEqual(loaded?.lines.first?.text, "故事的小黄花")
        let loadedOffset = await cache.loadOffset(for: track)
        XCTAssertEqual(loadedOffset, 0.5, accuracy: 0.001)

        // Clearing lyrics cache must keep per-track user offsets intact.
        await cache.clearLyricsCache()
        let afterClear = await cache.loadLyrics(for: track)
        XCTAssertNil(afterClear)
        let offsetAfterClear = await cache.loadOffset(for: track)
        XCTAssertEqual(offsetAfterClear, 0.5, accuracy: 0.001)
    }

    func testLyricsCacheEnforcesInMemoryLRUBoundWhileKeepingDiskCache() async {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cache = LyricsCache(
            baseCacheDirectory: tempDir.appendingPathComponent("cache"),
            baseSupportDirectory: tempDir.appendingPathComponent("support"),
            maxMemoryEntries: 2
        )

        let tracks = (1...3).map { Track(id: "t\($0)", name: "Song \($0)", artist: "Artist") }
        for track in tracks {
            let doc = LyricsDocument(
                trackID: track.id,
                trackName: track.name,
                artistName: track.artist,
                provider: .lrclib,
                kind: .synced,
                lines: [LyricLine(time: 1.0, text: track.name)]
            )
            await cache.saveLyrics(doc, for: track)
        }

        let inMemory = await cache.inMemoryEntryCount
        let onDisk = await cache.cachedTrackCount()
        XCTAssertEqual(inMemory, 2)
        XCTAssertEqual(onDisk, 3)

        // Evicted first track still loads cleanly from disk.
        let reloaded = await cache.loadLyrics(for: tracks[0])
        XCTAssertEqual(reloaded?.trackName, "Song 1")
    }

    func testSpotifyDurationNormalization() {
        // Normal Spotify ms value (3m 45s = 225000 ms)
        XCTAssertEqual(AppleScriptSpotifyBridge.normalizeDuration(225_000, position: 40), 225.0, accuracy: 0.01)
        // Defensive fallback if a future client ever reports seconds directly
        XCTAssertEqual(AppleScriptSpotifyBridge.normalizeDuration(225, position: 40), 225.0, accuracy: 0.01)
    }

    func testAllSpotifyAppleScriptsCompileCleanly() {
        for source in AppleScriptSpotifyBridge.allScriptSources {
            let script = NSAppleScript(source: source)
            XCTAssertNotNil(script)
            var compileError: NSDictionary?
            let compiled = script?.compileAndReturnError(&compileError) ?? false
            XCTAssertTrue(compiled, "AppleScript failed to compile: \(String(describing: compileError))")
        }
    }

    func testAppSettingsMigratesLegacyV01AccentColorSafely() throws {
        let legacyJSON = """
        {
            "isOverlayVisible": true,
            "isClickThroughLocked": false,
            "hideWhenPaused": false,
            "showOverFullscreen": true,
            "displayMode": "dualLine",
            "backdropStyle": "frostedPill",
            "showTranslation": true,
            "fontSize": 32,
            "backdropOpacity": 0.65,
            "maxOverlayWidth": 820,
            "accentColor": "mintGreen",
            "providerPreference": "auto"
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
        XCTAssertEqual(decoded.fontSize, 32)
        XCTAssertEqual(decoded.primaryColor, AccentColorPreset.mintGreen.rgba)
        XCTAssertEqual(decoded.fontFamily, .rounded)
        XCTAssertEqual(decoded.fontWeight, .semibold)
        XCTAssertEqual(decoded.secondaryColor, .softSecondary)
    }
}
