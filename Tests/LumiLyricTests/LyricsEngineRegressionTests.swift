import CoreFoundation
import Foundation
import XCTest
@testable import LumiLyricCore

final class LyricsEngineRegressionTests: XCTestCase {
    func testNetEaseWithYRCAndTranslationRanksAbovePlainSyncedLRCLIB() {
        let track = TrackInfo(
            id: "spotify:track:123",
            title: "Starlight",
            artist: "Aurora",
            album: "Night",
            duration: 210
        )

        let neteaseDoc = LyricDocument(
            trackKey: track.cacheKey,
            source: .netease,
            sourceLabel: "网易云音乐（逐字）",
            lines: [
                LyricLine(
                    startTime: 10,
                    endTime: 14,
                    text: "Starlight",
                    translation: "星光",
                    words: [LyricWord(startTime: 10, duration: 4, text: "Starlight")]
                )
            ],
            isSynced: true
        )
        let lrclibDoc = LyricDocument(
            trackKey: track.cacheKey,
            source: .lrclib,
            sourceLabel: "LRCLIB",
            lines: [LyricLine(startTime: 10, endTime: 14, text: "Starlight")],
            isSynced: true
        )

        let lrclibCandidate = LyricCandidate(
            id: "lrclib_1",
            source: .lrclib,
            title: "Starlight",
            artist: "Aurora",
            duration: 210,
            hasWordTiming: false,
            hasTranslation: false,
            document: lrclibDoc
        )
        let neteaseCandidate = LyricCandidate(
            id: "netease_1",
            source: .netease,
            title: "Starlight",
            artist: "Aurora",
            duration: 210,
            hasWordTiming: true,
            hasTranslation: true,
            neteaseSongID: 1,
            document: neteaseDoc
        )

        let ranked = LyricsService.rankCandidates([lrclibCandidate, neteaseCandidate], for: track, includeDocumentBonuses: true)
        XCTAssertEqual(ranked.first?.id, "netease_1")
    }

    func testDecodeLyricsDataSupportsUTF8UTF16AndGB18030() throws {
        let sample = "[00:01.00]星海流光"

        let utf8Data = sample.data(using: .utf8)!
        XCTAssertEqual(try LyricsService.decodeLyricsData(utf8Data), sample)

        let utf16Data = sample.data(using: .utf16)!
        XCTAssertEqual(try LyricsService.decodeLyricsData(utf16Data), sample)

        let gbEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        ))
        let gbData = sample.data(using: gbEncoding)!
        XCTAssertEqual(try LyricsService.decodeLyricsData(gbData), sample)
    }

    func testOSAScriptWatchdogEnforcesTimeout() {
        let start = Date()
        let result = SpotifyBridge.executeOSAScript("delay 4", timeout: 0.45)
        let elapsed = Date().timeIntervalSince(start)

        switch result {
        case .failure(let error):
            XCTAssertEqual(error, .timeout)
        case .success:
            XCTFail("Expected timeout error for sleeping osascript")
        }
        XCTAssertLessThan(elapsed, 2.0)
    }

    @MainActor
    func testTrackChangeImmediatelyClearsStaleLyricsAndNilResetsLoading() {
        let suite = "com.zhenghuan.LumiLyric.vmtests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempCache = FileManager.default.temporaryDirectory.appendingPathComponent("lumilyric-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempCache) }

        let store = ThemeStore(userDefaults: defaults)
        let vm = LyricsViewModel(
            themeStore: store, lyricsService: LyricsService(cacheDirectory: tempCache),
            statsStore: temporaryStatsStore()
        )

        // Start in Demo mode so a real LyricDocument is populated
        vm.isDemoMode = true
        XCTAssertNotNil(vm.currentTrack)

        // Exit demo and apply Track A -> Track B change
        vm.isDemoMode = false
        let trackA = TrackInfo(id: "spotify:track:A", title: "Song A", artist: "Artist A", album: "Alb", duration: 180)
        vm.applySpotifySnapshot(SpotifySnapshot(status: .playing, track: trackA, position: 10, sampledAt: 100), forceSnap: true)
        XCTAssertEqual(vm.currentTrack?.id, "spotify:track:A")
        XCTAssertNil(vm.lyricDocument)
        XCTAssertTrue(vm.isLoadingLyrics)

        // Switch immediately to Track B -> must clear candidates/document cleanly
        let trackB = TrackInfo(id: "spotify:track:B", title: "Song B", artist: "Artist B", album: "Alb", duration: 200)
        vm.applySpotifySnapshot(SpotifySnapshot(status: .playing, track: trackB, position: 5, sampledAt: 101), forceSnap: true)
        XCTAssertEqual(vm.currentTrack?.id, "spotify:track:B")
        XCTAssertNil(vm.lyricDocument)
        XCTAssertTrue(vm.candidates.isEmpty)

        // Switch to nil track (Spotify stopped) -> must reset isLoadingLyrics = false
        vm.applySpotifySnapshot(SpotifySnapshot(status: .notRunning, track: nil, position: 0, sampledAt: 102), forceSnap: true)
        XCTAssertNil(vm.currentTrack)
        XCTAssertFalse(vm.isLoadingLyrics)
    }

    @MainActor
    func testDemoTrackHasConsistentBilingualLinesAndSingleStepNext() {
        for line in DemoTrackProvider.document.lines {
            XCTAssertFalse(line.text.isEmpty)
            XCTAssertNotNil(line.translation)
            // Every demo primary line should contain ASCII letters (English) paired with Chinese translation
            XCTAssertTrue(line.text.unicodeScalars.contains(where: { $0.isASCII && CharacterSet.letters.contains($0) }),
                          "Expected English primary lyric for \(line.id): \(line.text)")
        }

        let suite = "com.zhenghuan.LumiLyric.demostep.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let vm = LyricsViewModel(themeStore: ThemeStore(userDefaults: defaults), statsStore: temporaryStatsStore())
        vm.isDemoMode = true
        vm.seek(to: DemoTrackProvider.document.lines[0].startTime + 0.1)
        vm.nextTrack()
        let jumpedPos = vm.rawPosition()
        XCTAssertEqual(jumpedPos, DemoTrackProvider.document.lines[1].startTime, accuracy: 0.25)
    }
}
