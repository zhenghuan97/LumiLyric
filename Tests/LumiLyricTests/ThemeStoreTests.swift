import XCTest
@testable import LumiLyricCore

@MainActor
final class ThemeStoreTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "com.zhenghuan.LumiLyric.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    func testMeloReadsExistingThemeAndDemoOffsets() throws {
        let config = ThemeConfig.preset(.cyberNeon)
        let offsets = ["lumilyric:demo:starlight_resonance": 0.35]
        defaults.set(try JSONEncoder().encode(config), forKey: "com.zhenghuan.LumiLyric.themeConfig.v1")
        defaults.set(try JSONEncoder().encode(offsets), forKey: "com.zhenghuan.LumiLyric.trackOffsets.v1")

        let store = ThemeStore(userDefaults: defaults)
        XCTAssertEqual(store.config.presetID, .cyberNeon)
        XCTAssertEqual(DemoTrackProvider.track.artist, "Melo Studio")
        XCTAssertEqual(store.offset(for: DemoTrackProvider.track.id), 0.35, accuracy: 0.001)
    }

    func testAllEightPresetsExistAndDifferentiate() {
        XCTAssertEqual(ThemePresetID.allCases.count, 8)
        let presets = ThemePresetID.allCases.map { ThemeConfig.preset($0) }
        XCTAssertEqual(Set(presets.map(\.presetID)).count, 8)
        XCTAssertTrue(ThemeConfig.preset(.morningFrost).isLightSurface)
        XCTAssertEqual(ThemeConfig.preset(.minimalSubtitle).cardOpacity, 0.0, accuracy: 0.001)
        XCTAssertTrue(ThemeConfig.preset(.albumFlowGradient).useArtworkAccent)
        XCTAssertTrue(ThemeConfig.preset(.liquidGlass).usesLiquidGlassFinish)
        XCTAssertEqual(ThemeConfig.preset(.liquidGlass).textEffect, .crispOutline)
        XCTAssertEqual(ThemeConfig.preset(.auroraDuo).textEffect, .crispOutline)
        // Verify zero Apple trademark or exclamation marks in preset copy
        for preset in ThemePresetID.allCases {
            XCTAssertFalse(preset.displayName.contains("Apple"))
            XCTAssertFalse(preset.subtitle.contains("!"))
            XCTAssertFalse(preset.subtitle.contains("！"))
        }
    }

    func testPersistenceAcrossStoreReloads() {
        let store1 = ThemeStore(userDefaults: defaults)
        store1.applyPreset(.cyberNeon)
        store1.config.primaryFontSize = 34
        store1.config.showNotchPill = true
        store1.config.menuBarMaxWidth = 220
        store1.saveFloatingPosition(origin: CGPoint(x: 320, y: 180), width: 640)
        store1.adjustOffset(for: "spotify:track:abc", delta: 0.3)
        store1.flushPendingSave()

        let store2 = ThemeStore(userDefaults: defaults)
        XCTAssertEqual(store2.config.presetID, .cyberNeon)
        XCTAssertEqual(store2.config.primaryFontSize, 34, accuracy: 0.01)
        XCTAssertTrue(store2.config.showNotchPill)
        XCTAssertEqual(store2.config.menuBarMaxWidth, 220, accuracy: 0.01)
        XCTAssertEqual(store2.config.floatingOriginX ?? 0, 320, accuracy: 0.01)
        XCTAssertEqual(store2.config.floatingWidth, 640, accuracy: 0.01)
        XCTAssertEqual(store2.offset(for: "spotify:track:abc"), 0.3, accuracy: 0.001)
    }

    func testNotchPinAndNextLineDefaultOffAndSurvivePresetsAndReload() throws {
        let store = ThemeStore(userDefaults: defaults)
        let legacy = try JSONDecoder().decode(ThemeConfig.self, from: JSONEncoder().encode(store.config))
        XCTAssertNil(legacy.notchIslandPinned)
        XCTAssertNil(legacy.notchShowNextLine)
        XCTAssertNil(legacy.notchCompactLyricEnabled)
        XCTAssertFalse(legacy.resolvedNotchIslandPinned)
        XCTAssertFalse(legacy.resolvedNotchShowNextLine)
        XCTAssertTrue(legacy.resolvedNotchCompactLyricEnabled)
        store.config.notchIslandPinned = true
        store.config.notchShowNextLine = true
        store.config.notchCompactLyricEnabled = false
        store.applyPreset(.liquidGlass)
        store.flushPendingSave()
        let loaded = ThemeStore(userDefaults: defaults).config
        XCTAssertTrue(loaded.resolvedNotchIslandPinned)
        XCTAssertTrue(loaded.resolvedNotchShowNextLine)
        XCTAssertFalse(loaded.resolvedNotchCompactLyricEnabled)
    }

    func testReloadClampsLegacyFontSizesToTheSliderRanges() {
        let legacy = ThemeStore(userDefaults: defaults, saveDebounceInterval: 0)

        legacy.config.primaryFontSize = 48
        legacy.config.translationFontSize = 8
        let firstReload = ThemeStore(userDefaults: defaults)
        XCTAssertEqual(firstReload.config.primaryFontSize, 40)
        XCTAssertEqual(firstReload.config.translationFontSize, 11)

        legacy.config.primaryFontSize = 12
        legacy.config.translationFontSize = 32
        let secondReload = ThemeStore(userDefaults: defaults)
        XCTAssertEqual(secondReload.config.primaryFontSize, 18)
        XCTAssertEqual(secondReload.config.translationFontSize, 24)
    }

    func testApplyingPresetPreservesDisplayTogglesPlacementAndTextEffect() {
        let store = ThemeStore(userDefaults: defaults)
        store.config.showNotchPill = true
        store.config.floatingClickThrough = true
        store.config.textEffect = .softGlow
        store.config.previewBackdrop = .light
        store.config.showInterludeDots = false
        store.saveFloatingPosition(origin: CGPoint(x: 150, y: 240), width: 700)

        store.applyPreset(.warmGlow)

        XCTAssertEqual(store.config.presetID, .warmGlow)
        XCTAssertTrue(store.config.showNotchPill)
        XCTAssertTrue(store.config.floatingClickThrough)
        XCTAssertEqual(store.config.textEffect, .softGlow)
        XCTAssertEqual(store.config.previewBackdrop, .light)
        XCTAssertFalse(store.config.showInterludeDots)
        XCTAssertEqual(store.config.floatingOriginX ?? 0, 150, accuracy: 0.01)
        XCTAssertEqual(store.config.floatingWidth, 700, accuracy: 0.01)

        store.config.textEffect = LyricTextEffect.none
        store.applyPreset(.appleMusicGlass)
        XCTAssertEqual(store.config.textEffect, LyricTextEffect.none)
    }

    func testDebouncedPersistenceCoalescesRapidSliderUpdates() async throws {
        let store = ThemeStore(userDefaults: defaults, saveDebounceInterval: 0.08)
        XCTAssertEqual(store.persistedWriteCount, 0)

        for size in 20...38 {
            store.config.primaryFontSize = Double(size)
        }
        // Rapid updates must not synchronously hammer UserDefaults on every tick
        XCTAssertEqual(store.persistedWriteCount, 0)

        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(store.persistedWriteCount, 1)

        let reloaded = ThemeStore(userDefaults: defaults)
        XCTAssertEqual(reloaded.config.primaryFontSize, 38, accuracy: 0.01)
    }
}
