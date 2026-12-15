import AppKit
import XCTest
@testable import LumiLyricCore

final class NotchPlaylistTabTests: XCTestCase {
    func testHorizontalSwipeSwitchesTabsWithNaturalScrollingOnAndOff() {
        var detector = HorizontalTabSwipeDetector(threshold: 22, cooldown: 0.25)

        // Natural scrolling ON: physical swipe LEFT produces negative scrollingDeltaX
        let toPlaylist = detector.process(
            deltaX: -26,
            deltaY: 2,
            isDirectionInvertedFromDevice: true,
            phase: .changed,
            momentumPhase: [],
            now: 1.0,
            currentTab: .lyrics
        )
        XCTAssertEqual(toPlaylist, .playlist)

        // Cooldown prevents immediate double-flip
        let blockedByCooldown = detector.process(
            deltaX: 30,
            deltaY: 0,
            isDirectionInvertedFromDevice: true,
            phase: .changed,
            momentumPhase: [],
            now: 1.1,
            currentTab: .playlist
        )
        XCTAssertNil(blockedByCooldown)

        // After cooldown, physical swipe RIGHT (positive deltaX with natural scrolling ON) returns to lyrics
        let backToLyrics = detector.process(
            deltaX: 28,
            deltaY: -3,
            isDirectionInvertedFromDevice: true,
            phase: .changed,
            momentumPhase: [],
            now: 1.4,
            currentTab: .playlist
        )
        XCTAssertEqual(backToLyrics, .lyrics)

        // Natural scrolling OFF: physical swipe LEFT produces positive scrollingDeltaX
        let standardLeft = detector.process(
            deltaX: 26,
            deltaY: 1,
            isDirectionInvertedFromDevice: false,
            phase: .changed,
            momentumPhase: [],
            now: 2.0,
            currentTab: .lyrics
        )
        XCTAssertEqual(standardLeft, .playlist)
    }

    func testVerticalScrollAndMomentumAreIgnoredBySwipeDetector() {
        var detector = HorizontalTabSwipeDetector(threshold: 20, cooldown: 0.2)

        // Vertical scroll dominant while browsing playlist must not flip tabs
        let vertical = detector.process(
            deltaX: 12,
            deltaY: 40,
            isDirectionInvertedFromDevice: true,
            phase: .changed,
            momentumPhase: [],
            now: 1.0,
            currentTab: .playlist
        )
        XCTAssertNil(vertical)

        // Momentum coasting must not flip tabs
        let momentum = detector.process(
            deltaX: -50,
            deltaY: 0,
            isDirectionInvertedFromDevice: true,
            phase: [],
            momentumPhase: .changed,
            now: 1.5,
            currentTab: .lyrics
        )
        XCTAssertNil(momentum)
    }

    func testNotchGeometryExpandsHeightForPlaylistTab() {
        var geometry = NotchGeometry(midX: 756, top: 982, hardwareWidth: 180, menuHeight: 37, screenWidth: 1512, screenHeight: 982)
        geometry.activeTab = .lyrics
        let lyricsFrame = geometry.frame(for: .expanded)

        geometry.activeTab = .playlist
        let playlistFrame = geometry.frame(for: .expanded)

        XCTAssertGreaterThan(playlistFrame.height, lyricsFrame.height)
        XCTAssertEqual(playlistFrame.maxY, lyricsFrame.maxY, accuracy: 0.1)
    }

    func testParseAppleMusicPlaylistParsesRowsAndDeduplicates() {
        let sep = String(UnicodeScalar(31))
        let rowSep = String(UnicodeScalar(30))
        let raw = [
            "深夜歌单",
            ["101", "PID_101", "Midnight Rain", "Taylor Swift", "Midnights", "174.5"].joined(separator: sep),
            ["102", "PID_102", "Starlight", "Muse", "Black Holes", "240"].joined(separator: sep),
            ["101", "PID_101", "Midnight Rain", "Taylor Swift", "Midnights", "174.5"].joined(separator: sep)
        ].joined(separator: rowSep)

        let parsed = SpotifyBridge.parseAppleMusicPlaylist(raw)
        XCTAssertEqual(parsed?.title, "深夜歌单")
        XCTAssertEqual(parsed?.isLiveQueue, true)
        XCTAssertEqual(parsed?.entries.count, 2)
        XCTAssertEqual(parsed?.entries[0].id, "appleMusic:101")
        XCTAssertEqual(parsed?.entries[0].appleMusicPersistentID, "PID_101")
        XCTAssertEqual(parsed?.entries[1].title, "Starlight")
        XCTAssertTrue(parsed?.entries[0].canDirectSwitch == true)
    }

    @MainActor
    func testDemoPlaylistSwitchUpdatesTrackAndDocument() {
        let suite = "com.zhenghuan.LumiLyric.playlist.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let vm = LyricsViewModel(themeStore: ThemeStore(userDefaults: defaults), statsStore: temporaryStatsStore())
        vm.isDemoMode = true
        vm.refreshPlaylist()
        XCTAssertEqual(vm.playlistState.entries.count, 4)

        let second = vm.playlistState.entries[1]
        vm.selectPlaylistEntry(second)
        XCTAssertEqual(vm.currentTrack?.id, second.id)
        XCTAssertEqual(vm.currentTrack?.title, second.title)
    }
}
