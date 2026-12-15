import XCTest
@testable import LumiLyricCore

final class AutoHideAndHotkeysTests: XCTestCase {
    func testInstrumentalDetectorRecognizesChineseAndEnglishPlaceholders() {
        let cnDoc = LyricDocument(
            trackKey: "k1",
            source: .netease,
            sourceLabel: "网易云",
            lines: [
                LyricLine(startTime: 0, endTime: 5, text: "作曲 : 坂本龙一"),
                LyricLine(startTime: 5, endTime: 10, text: "纯音乐，请欣赏")
            ],
            isSynced: true
        )
        XCTAssertTrue(InstrumentalDetector.isInstrumental(document: cnDoc, track: nil))

        let enDoc = LyricDocument(
            trackKey: "k2",
            source: .lrclib,
            sourceLabel: "LRCLIB",
            lines: [LyricLine(startTime: 0, endTime: 10, text: "[Instrumental]")],
            isSynced: true
        )
        XCTAssertTrue(InstrumentalDetector.isInstrumental(document: enDoc, track: nil))

        let titleTrack = TrackInfo(id: "t1", title: "Sunset (Instrumental)", artist: "Lumi", album: "", duration: 180)
        XCTAssertTrue(InstrumentalDetector.isInstrumental(document: nil, track: titleTrack))

        // Full vocal song must NOT be flagged even if a line says "Instrumental"
        let vocalDoc = LyricDocument(
            trackKey: "k3",
            source: .lrclib,
            sourceLabel: "LRCLIB",
            lines: [
                LyricLine(startTime: 1, endTime: 4, text: "First verse line"),
                LyricLine(startTime: 4, endTime: 8, text: "Second verse line"),
                LyricLine(startTime: 8, endTime: 12, text: "Instrumental break"),
                LyricLine(startTime: 12, endTime: 16, text: "Chorus returns")
            ],
            isSynced: true
        )
        XCTAssertFalse(InstrumentalDetector.isInstrumental(document: vocalDoc, track: nil))
    }

    func testInstrumentalMarkersAreWholeLinesAndEmptyCreditsFallBackToTitle() {
        let track = TrackInfo(id: "t", title: "Prelude (Instrumental)", artist: "", album: "", duration: 120)
        func detect(_ lines: [String]) -> Bool {
            let doc = LyricDocument(trackKey: "t", source: .local, sourceLabel: "Local",
                                    lines: lines.map { LyricLine(startTime: 0, endTime: 5, text: $0) }, isSynced: true)
            return InstrumentalDetector.isInstrumental(document: doc, track: track)
        }
        XCTAssertFalse(detect(["不是纯音乐"]))
        XCTAssertFalse(detect(["There are no lyrics in my heart"]))
        XCTAssertTrue(detect(["純音樂，請欣賞"]))
        XCTAssertTrue(detect(["纯音乐", "请欣赏"]))
        XCTAssertTrue(detect(["作曲：Lumi", "♪"]))
        XCTAssertTrue(detect([]))
    }

    func testFocusAppExclusionPolicyMatchesCaseInsensitively() {
        let excluded = ["us.zoom.xos", "com.obsproject.obs-studio"]
        XCTAssertTrue(FocusAppExclusionPolicy.shouldSuppressOverlay(frontmostBundleID: "us.zoom.xos", excludedBundleIDs: excluded))
        XCTAssertTrue(FocusAppExclusionPolicy.shouldSuppressOverlay(frontmostBundleID: "US.ZOOM.XOS", excludedBundleIDs: excluded))
        XCTAssertFalse(FocusAppExclusionPolicy.shouldSuppressOverlay(frontmostBundleID: "com.apple.Safari", excludedBundleIDs: excluded))
        XCTAssertFalse(FocusAppExclusionPolicy.shouldSuppressOverlay(frontmostBundleID: nil, excludedBundleIDs: excluded))
        XCTAssertFalse(FocusAppExclusionPolicy.shouldSuppressOverlay(frontmostBundleID: "us.zoom.xos", excludedBundleIDs: []))
    }

    @MainActor
    func testThemeStorePreservesAutoHideSettingsAcrossPresetSwitches() {
        let suiteName = "com.zhenghuan.LumiLyric.autohide-test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ThemeStore(userDefaults: defaults, saveDebounceInterval: 0)
        XCTAssertTrue(store.config.resolvedAutoHideInstrumental)
        XCTAssertTrue(store.config.resolvedExcludedAppBundleIDs.isEmpty)

        store.config.autoHideInstrumental = false
        store.config.excludedAppBundleIDs = ["us.zoom.xos", "com.tencent.meeting"]
        store.applyPreset(.appleMusicGlass)

        XCTAssertFalse(store.config.resolvedAutoHideInstrumental)
        XCTAssertEqual(store.config.resolvedExcludedAppBundleIDs, ["us.zoom.xos", "com.tencent.meeting"])

        let reloaded = ThemeStore(userDefaults: defaults, saveDebounceInterval: 0)
        XCTAssertFalse(reloaded.config.resolvedAutoHideInstrumental)
        XCTAssertEqual(reloaded.config.resolvedExcludedAppBundleIDs, ["us.zoom.xos", "com.tencent.meeting"])
    }

    @MainActor
    func testViewModelToggleExcludedAppAndSuppressionState() {
        let suiteName = "com.zhenghuan.LumiLyric.vm-autohide.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = LyricsViewModel(
            themeStore: ThemeStore(userDefaults: defaults, saveDebounceInterval: 0),
            statsStore: temporaryStatsStore()
        )
        vm.setFrontmostAppBundleIDForTesting("us.zoom.xos")
        XCTAssertFalse(vm.isSuppressedByExcludedApp)

        vm.toggleExcludedApp(bundleID: "us.zoom.xos")
        XCTAssertTrue(vm.isSuppressedByExcludedApp)

        vm.setFrontmostAppBundleIDForTesting("com.apple.Finder")
        XCTAssertFalse(vm.isSuppressedByExcludedApp)

        vm.toggleExcludedApp(bundleID: "us.zoom.xos")
        vm.setFrontmostAppBundleIDForTesting("us.zoom.xos")
        XCTAssertFalse(vm.isSuppressedByExcludedApp)
        vm.stop()
    }
}
