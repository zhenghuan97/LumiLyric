import CoreGraphics
import XCTest
@testable import LumiLyricCore

final class Iteration5Tests: XCTestCase {
    // MARK: - 1. DesktopLuminanceSampler Hysteresis & Luminance Analysis

    func testBackdropLuminanceHysteresisThresholdsAndDeadband() {
        var hysteresis = BackdropLuminanceHysteresis(highThreshold: 0.64, lowThreshold: 0.52)
        XCTAssertFalse(hysteresis.isLightBackdrop)

        // At or below 0.64 stays dark
        XCTAssertFalse(hysteresis.update(luminance: 0.50))
        XCTAssertFalse(hysteresis.update(luminance: 0.64))

        // Strictly above 0.64 switches to light backdrop
        XCTAssertTrue(hysteresis.update(luminance: 0.65))
        XCTAssertTrue(hysteresis.isLightBackdrop)

        // Within deadband [0.52, 0.64] stays light (no flicker!)
        XCTAssertTrue(hysteresis.update(luminance: 0.60))
        XCTAssertTrue(hysteresis.update(luminance: 0.52))

        // Strictly below 0.52 switches back to dark backdrop
        XCTAssertFalse(hysteresis.update(luminance: 0.51))
        XCTAssertFalse(hysteresis.isLightBackdrop)

        // Reset restores dark state cleanly
        XCTAssertTrue(hysteresis.update(luminance: 0.90))
        hysteresis.reset()
        XCTAssertFalse(hysteresis.isLightBackdrop)
    }

    func testLuminanceAnalyzerMeasuresWhiteBlackAndCoordinateConversion() {
        func makeSolidImage(r: UInt8, g: UInt8, b: UInt8) -> CGImage {
            let w = 32, h = 16
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            for i in stride(from: 0, to: bytes.count, by: 4) {
                bytes[i] = r
                bytes[i + 1] = g
                bytes[i + 2] = b
                bytes[i + 3] = 255
            }
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CGContext(
                data: &bytes, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            return ctx.makeImage()!
        }

        let whiteLum = LuminanceAnalyzer.perceivedLuminance(from: makeSolidImage(r: 255, g: 255, b: 255))
        let blackLum = LuminanceAnalyzer.perceivedLuminance(from: makeSolidImage(r: 0, g: 0, b: 0))
        XCTAssertNotNil(whiteLum)
        XCTAssertNotNil(blackLum)
        XCTAssertGreaterThan(whiteLum ?? 0, 0.98)
        XCTAssertLessThan(blackLum ?? 1, 0.02)

        // AppKit bottom-left rect -> CoreGraphics top-left rect
        let cg = LuminanceAnalyzer.cgRect(
            fromAppKitScreenRect: CGRect(x: 100, y: 80, width: 500, height: 60),
            primaryScreenMaxY: 982
        )
        XCTAssertEqual(cg.minX, 100, accuracy: 0.01)
        XCTAssertEqual(cg.minY, 842, accuracy: 0.01)
        XCTAssertEqual(cg.width, 500, accuracy: 0.01)
        XCTAssertEqual(cg.height, 60, accuracy: 0.01)
    }

    // MARK: - 2. 8 Presets, Backward-Compatible Decoding & LyricInkMode Resolution

    func testLegacyThemeJSONDecodesWithoutIter5FieldsAndDefaultsSafely() throws {
        var config = ThemeConfig.preset(.minimalSubtitle)
        config.autoContrastBackdrop = nil
        config.inkOverride = nil
        config.textEffect = nil

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ThemeConfig.self, from: data)
        XCTAssertNil(decoded.autoContrastBackdrop)
        XCTAssertNil(decoded.inkOverride)
        XCTAssertEqual(decoded.resolvedInkMode, .auto)
        XCTAssertFalse(decoded.wantsAutoContrastSampling)
        XCTAssertEqual(decoded.naturalInk, .light)
    }

    func testUnknownPresetFallsBackWithoutDiscardingThemeConfig() throws {
        var expected = ThemeConfig.preset(.auroraDuo)
        expected.primaryFontSize = 37
        expected.inkOverride = .dark
        let data = try JSONEncoder().encode(expected)
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(payload["presetID"] as? String, "auroraDuo")
        payload["presetID"] = "futurePreset"
        expected.presetID = .minimalSubtitle

        let futureData = try JSONSerialization.data(withJSONObject: payload)
        XCTAssertEqual(try JSONDecoder().decode(ThemeConfig.self, from: futureData), expected)
    }

    func testLyricInkModeResolutionAndDarkInkRecoloring() {
        XCTAssertEqual(LyricInkMode.parse("dark"), .dark)
        XCTAssertEqual(LyricInkMode.parse("深字"), .dark)
        XCTAssertEqual(LyricInkMode.parse("light"), .light)
        XCTAssertEqual(LyricInkMode.parse("浅字"), .light)
        XCTAssertEqual(LyricInkMode.parse("unexpected_value"), .auto)
        XCTAssertEqual(LyricInkMode.auto.next, .light)
        XCTAssertEqual(LyricInkMode.light.next, .dark)
        XCTAssertEqual(LyricInkMode.dark.next, .auto)

        var cfg = ThemeConfig.preset(.minimalSubtitle)
        // Default: auto, no backdrop sampling -> natural light ink
        XCTAssertEqual(cfg.resolvedInk(sampledBackdropIsLight: true), .light)

        // Opt into auto-contrast sampling -> switches to dark ink on light backdrop
        cfg.autoContrastBackdrop = true
        XCTAssertTrue(cfg.wantsAutoContrastSampling)
        XCTAssertEqual(cfg.resolvedInk(sampledBackdropIsLight: true), .dark)
        XCTAssertEqual(cfg.resolvedInk(sampledBackdropIsLight: false), .light)

        // Explicit dark ink override works even without screen sampling permission
        cfg.autoContrastBackdrop = false
        cfg.inkOverride = .dark
        XCTAssertFalse(cfg.wantsAutoContrastSampling)
        XCTAssertEqual(cfg.resolvedInk(sampledBackdropIsLight: false), .dark)

        // Applying dark ink yields deep charcoal + contrast-clamped accent (luminance <= 0.16)
        let darkRecolored = cfg.applyingInk(.dark, accent: RGBA(hex: 0x7DF9FF))
        XCTAssertTrue(darkRecolored.isLightSurface)
        XCTAssertEqual(darkRecolored.highlightColor, RGBA(hex: 0x181B22))
        XCTAssertLessThanOrEqual(darkRecolored.highlightSecondaryColor.relativeLuminance, 0.16)

        // Quick color chip applies cleanly and disables useArtworkAccent
        var chipCfg = ThemeConfig.preset(.albumFlowGradient)
        XCTAssertTrue(chipCfg.useArtworkAccent)
        LyricColorPreset.charcoal.apply(to: &chipCfg)
        XCTAssertFalse(chipCfg.useArtworkAccent)
        XCTAssertTrue(chipCfg.isLightSurface)
        XCTAssertTrue(LyricColorPreset.charcoal.matches(chipCfg))
    }

    @MainActor
    func testFlagshipPresetsApplyCrispOutlineWhileLegacyKeepsUserEffect() throws {
        let suite = "test.iter5.flagship.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ThemeStore(userDefaults: defaults, saveDebounceInterval: 0)
        store.config.textEffect = .softGlow
        store.config.autoContrastBackdrop = true
        store.config.inkOverride = .dark

        store.applyPreset(.liquidGlass)
        XCTAssertEqual(store.config.textEffect, .crispOutline)
        XCTAssertEqual(store.config.autoContrastBackdrop, true)
        XCTAssertEqual(store.config.inkOverride, .dark)

        store.applyPreset(.auroraDuo)
        XCTAssertEqual(store.config.textEffect, .crispOutline)

        store.config.textEffect = .cinemaShadow
        store.applyPreset(.warmGlow)
        XCTAssertEqual(store.config.textEffect, .cinemaShadow)
    }

    // MARK: - 3. KaraokeWordMotion Curve & Power-Saving Gate

    func testKaraokeWordMotionCurveAndMinimalPowerGate() {
        // Peak lift & scale at midpoint (progress = 0.5)
        let vividMidLift = KaraokeWordMotion.verticalLift(progress: 0.5, intensity: .vivid)
        let gentleMidLift = KaraokeWordMotion.verticalLift(progress: 0.5, intensity: .gentle)
        XCTAssertEqual(Double(vividMidLift), -1.8, accuracy: 0.01)
        XCTAssertEqual(Double(gentleMidLift), -1.1, accuracy: 0.01)

        let vividMidScale = KaraokeWordMotion.scaleFactor(progress: 0.5, intensity: .vivid)
        XCTAssertEqual(Double(vividMidScale), 1.035, accuracy: 0.002)

        // Zero displacement at endpoints
        XCTAssertEqual(KaraokeWordMotion.verticalLift(progress: 0, intensity: .vivid), 0)
        XCTAssertEqual(KaraokeWordMotion.verticalLift(progress: 1, intensity: .vivid), 0)
        XCTAssertEqual(KaraokeWordMotion.scaleFactor(progress: 0, intensity: .vivid), 1.0)
        XCTAssertEqual(KaraokeWordMotion.scaleFactor(progress: 1, intensity: .vivid), 1.0)

        // Minimal power-saving mode disables lift, scale, and specular sweep completely
        XCTAssertEqual(KaraokeWordMotion.verticalLift(progress: 0.5, intensity: .minimal), 0)
        XCTAssertEqual(KaraokeWordMotion.scaleFactor(progress: 0.5, intensity: .minimal), 1.0)
        XCTAssertFalse(KaraokeWordMotion.enablesSpecularSweep(intensity: .minimal))
        XCTAssertTrue(KaraokeWordMotion.enablesSpecularSweep(intensity: .vivid))
        XCTAssertTrue(KaraokeWordMotion.enablesSpecularSweep(intensity: .gentle))
    }

    // MARK: - 4. NotchTrackBanner 2.8s Auto-Collapse State Machine

    func testNotchTrackBannerTriggersOnTrackChangeAndAutoCollapses() {
        var state = NotchTrackBannerState(duration: 2.8)

        // First observed track sets baseline without spuriously popping banner
        XCTAssertFalse(state.handleUpdate(trackID: "track-A", isPlaying: true, notchEnabled: true, isExpanded: false, now: 10.0))
        XCTAssertFalse(state.isActive)

        // Same track repeated does not trigger
        XCTAssertFalse(state.handleUpdate(trackID: "track-A", isPlaying: true, notchEnabled: true, isExpanded: false, now: 12.0))
        XCTAssertFalse(state.isActive)

        // Real track change A -> B while playing pops 2.8s banner
        XCTAssertTrue(state.handleUpdate(trackID: "track-B", isPlaying: true, notchEnabled: true, isExpanded: false, now: 20.0))
        XCTAssertTrue(state.isActive)

        // Remains active before 2.8s
        XCTAssertTrue(state.tick(now: 22.7, isPlaying: true, isHoveredOrExpanded: false))
        XCTAssertTrue(state.isActive)

        // Auto-collapses at >= 2.8s
        XCTAssertFalse(state.tick(now: 22.85, isPlaying: true, isHoveredOrExpanded: false))
        XCTAssertFalse(state.isActive)

        // New change B -> C cancelled immediately on pause or hover-expand
        XCTAssertTrue(state.handleUpdate(trackID: "track-C", isPlaying: true, notchEnabled: true, isExpanded: false, now: 30.0))
        XCTAssertFalse(state.tick(now: 30.5, isPlaying: false, isHoveredOrExpanded: false))
        XCTAssertFalse(state.isActive)

        XCTAssertTrue(state.handleUpdate(trackID: "track-D", isPlaying: true, notchEnabled: true, isExpanded: false, now: 40.0))
        XCTAssertFalse(state.tick(now: 40.5, isPlaying: true, isHoveredOrExpanded: true))
        XCTAssertFalse(state.isActive)

        // The banner spans the top edge, with its content below the notch.
        let mbp = NotchGeometry(midX: 756, top: 982, hardwareWidth: 185, menuHeight: 32, screenWidth: 1512)
        let bannerFrame = mbp.frame(for: .trackBanner)
        XCTAssertEqual(bannerFrame.maxY, 982)
        XCTAssertEqual(bannerFrame.height, 108)
        XCTAssertEqual(bannerFrame.width, 401)
    }

    func testLyricDepthTreatmentRespectsLowPowerAndFocus() {
        XCTAssertEqual(LyricDepthTreatment.radius(0.65, intensity: .gentle), 0.65)
        XCTAssertEqual(LyricDepthTreatment.radius(0.65, intensity: .vivid, focused: true), 0)
        XCTAssertEqual(LyricDepthTreatment.radius(0.6, intensity: .minimal), 0)
    }

    func testSettingsNotchPreviewFollowsVisibilityPinAndNextLine() {
        var config = ThemeConfig.preset(.liquidGlass)
        config.notchIslandPinned = true
        config.notchShowNextLine = true
        XCTAssertEqual(SettingsNotchPreviewState(config: config), .hardwareOnly)
        config.showNotchPill = true
        XCTAssertEqual(SettingsNotchPreviewState(config: config), .expanded(showNextLine: true))
        config.notchShowNextLine = false
        XCTAssertEqual(SettingsNotchPreviewState(config: config), .expanded(showNextLine: false))
        config.notchIslandPinned = false
        XCTAssertEqual(SettingsNotchPreviewState(config: config), .compact)
    }

    @MainActor
    func testControlsFallBackWhenStatusItemIsHiddenOffSpaceOrBehindTheNotch() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let notch = CGRect(x: 663.5, y: 950, width: 185, height: 32)
        let validFrame = CGRect(x: 870, y: 950, width: 28, height: 32)
        XCTAssertTrue(MenuBarController.canAnchorControls(frame: validFrame, screen: screen, notch: notch,
                                                           isVisible: true, isOnActiveSpace: true))
        XCTAssertFalse(MenuBarController.canAnchorControls(frame: validFrame, screen: screen, notch: notch,
                                                            isVisible: false, isOnActiveSpace: true))
        XCTAssertFalse(MenuBarController.canAnchorControls(frame: validFrame, screen: screen, notch: notch,
                                                            isVisible: true, isOnActiveSpace: false))
        XCTAssertFalse(MenuBarController.canAnchorControls(frame: notch, screen: screen, notch: notch,
                                                            isVisible: true, isOnActiveSpace: true))
        XCTAssertFalse(MenuBarController.canAnchorControls(frame: validFrame.offsetBy(dx: -2000, dy: 0),
                                                            screen: screen, notch: notch, isVisible: true, isOnActiveSpace: true))
    }

    func testNotchPinKeepsExpandedOnlyWhilePlaybackCanShow() {
        XCTAssertTrue(NotchIslandPolicy.canShow(enabled: true, status: .playing))
        XCTAssertTrue(NotchIslandPolicy.canShow(enabled: true, status: .paused))
        XCTAssertFalse(NotchIslandPolicy.canShow(enabled: true, status: .notRunning))
        XCTAssertFalse(NotchIslandPolicy.canShow(enabled: false, status: .playing))
        XCTAssertTrue(NotchIslandPolicy.keepsExpanded(pinned: true, pointerKeepsExpanded: false))
        XCTAssertTrue(NotchIslandPolicy.keepsExpanded(pinned: false, pointerKeepsExpanded: true))
        XCTAssertFalse(NotchIslandPolicy.keepsExpanded(pinned: false, pointerKeepsExpanded: false))
    }

    func testScrubWatchdogWaitsForLeftButtonRelease() {
        XCTAssertTrue(NotchIslandPolicy.scrubButtonIsDown(1))
        XCTAssertTrue(NotchIslandPolicy.scrubButtonIsDown(3))
        XCTAssertFalse(NotchIslandPolicy.scrubButtonIsDown(2))
        XCTAssertFalse(NotchIslandPolicy.scrubButtonIsDown(0))
    }

    func testPinnedNotchKeepsReceivingDragOutsideItsShape() {
        XCTAssertTrue(NotchIslandPolicy.keepsExpanded(pinned: true, pointerKeepsExpanded: false))
        XCTAssertFalse(NotchIslandPolicy.ignoresMouseEvents(inside: false, isScrubbing: true))
        XCTAssertTrue(NotchIslandPolicy.ignoresMouseEvents(inside: false, isScrubbing: false))
        XCTAssertFalse(NotchIslandPolicy.ignoresMouseEvents(inside: true, isScrubbing: false))
    }

    func testNotchTimeSupportsHoursWithoutChangingMinuteFormat() {
        XCTAssertEqual(NotchIslandPolicy.formatTime(59), "0:59")
        XCTAssertEqual(NotchIslandPolicy.formatTime(3599.9), "59:59")
        XCTAssertEqual(NotchIslandPolicy.formatTime(3600), "1:00:00")
        XCTAssertEqual(NotchIslandPolicy.formatTime(3680), "1:01:20")
        XCTAssertEqual(NotchIslandPolicy.formatTime(36_061), "10:01:01")
        XCTAssertEqual(NotchIslandPolicy.formatTime(.infinity), "0:00")
    }

    func testControlsCloseOnEscapeAndTrueResignation() {
        XCTAssertTrue(ControlsDismissalPolicy.isEscape(keyCode: 53))
        XCTAssertFalse(ControlsDismissalPolicy.isEscape(keyCode: 36))
        XCTAssertTrue(ControlsDismissalPolicy.shouldDismissAfterResign(isOpen: true, isActive: false))
        XCTAssertFalse(ControlsDismissalPolicy.shouldDismissAfterResign(isOpen: true, isActive: true))
        XCTAssertFalse(ControlsDismissalPolicy.shouldDismissAfterResign(isOpen: false, isActive: false))
    }

    func testNotchBannerRemembersTrackChangesWhileHidden() {
        var state = NotchTrackBannerState()
        XCTAssertFalse(state.handleUpdate(trackID: "A", isPlaying: true, notchEnabled: true, isExpanded: false, now: 1))
        XCTAssertTrue(state.handleUpdate(trackID: "B", isPlaying: true, notchEnabled: true, isExpanded: false, now: 2))
        XCTAssertFalse(state.handleUpdate(trackID: "C", isPlaying: false, notchEnabled: true, isExpanded: false, now: 3))
        XCTAssertFalse(state.isActive)
        XCTAssertFalse(state.handleUpdate(trackID: "C", isPlaying: true, notchEnabled: true, isExpanded: false, now: 4))
        XCTAssertTrue(state.handleUpdate(trackID: "D", isPlaying: true, notchEnabled: true, isExpanded: false, now: 5))
    }

    // MARK: - 5. Organic 4-Bar Equalizer & FluidAurora Controls

    func testOrganicEqualizerAndFluidAuroraHelpers() {
        // Paused state settles calmly
        XCTAssertEqual(AudioEqualizerBarsView.level(index: 0, phase: 4.2, isPlaying: false, organic: true), 0.18, accuracy: 0.001)
        // Playing state stays bounded in [0.18, 1.0]
        for idx in 0..<4 {
            let level = AudioEqualizerBarsView.level(index: idx, phase: 3.7, isPlaying: true, organic: true)
            XCTAssertGreaterThanOrEqual(level, 0.18)
            XCTAssertLessThanOrEqual(level, 1.0)
        }
        // FluidAuroraBackground 3x3 mesh corners stay pinned at exact [0,1] boundaries
        let pts = FluidAuroraBackground.meshPoints(t: 12.5)
        XCTAssertEqual(pts.count, 9)
        XCTAssertEqual(pts[0], SIMD2<Float>(0, 0))
        XCTAssertEqual(pts[2], SIMD2<Float>(1, 0))
        XCTAssertEqual(pts[6], SIMD2<Float>(0, 1))
        XCTAssertEqual(pts[8], SIMD2<Float>(1, 1))
    }
}
