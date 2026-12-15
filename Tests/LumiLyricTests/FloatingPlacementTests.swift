import AppKit
import XCTest
@testable import LumiLyricCore

final class FloatingPlacementTests: XCTestCase {
    private let visible = CGRect(x: -1200, y: 54, width: 1200, height: 806)
    private let size = CGSize(width: 560, height: 68)

    func testSixAnchorsRespectDockAndVisibleFrame() {
        let anchors = FloatingAnchor.allCases.filter { $0 != .custom }
        XCTAssertEqual(anchors.count, 6)
        for anchor in anchors {
            let frame = FloatingPlacement.anchored(anchor, size: size, in: visible)
            XCTAssertTrue(visible.contains(frame))
            XCTAssertEqual(FloatingPlacement.snap(frame, in: visible), anchor)
        }
        let bottom = FloatingPlacement.anchored(.bottomCenter, size: size, in: visible)
        XCTAssertEqual(bottom.minY, visible.minY + 14)
        XCTAssertEqual(bottom.midX, visible.midX)
    }

    func testSnapThresholdIsEighteenPoints() {
        let center = FloatingPlacement.anchored(.bottomCenter, size: size, in: visible)
        XCTAssertEqual(FloatingPlacement.snap(center.offsetBy(dx: 18, dy: 0), in: visible), .bottomCenter)
        XCTAssertNil(FloatingPlacement.snap(center.offsetBy(dx: 18.01, dy: 0), in: visible))
        XCTAssertNil(FloatingPlacement.snap(center.offsetBy(dx: 15, dy: 15), in: visible))
    }

    func testCustomPositionRemainsRelativeAfterDisplayResize() {
        let point = CGPoint(x: 0.21, y: 0.73)
        let source = FloatingPlacement.restored(point, size: size, in: visible)
        let relative = FloatingPlacement.relative(source, in: visible)
        let newDisplay = CGRect(x: 200, y: -400, width: 900, height: 720)
        let restored = FloatingPlacement.restored(relative, size: size, in: newDisplay)
        XCTAssertTrue(newDisplay.contains(restored))
        XCTAssertEqual(FloatingPlacement.relative(restored, in: newDisplay).x, point.x, accuracy: 0.0001)
        XCTAssertEqual(FloatingPlacement.relative(restored, in: newDisplay).y, point.y, accuracy: 0.0001)
    }

    func testClampFitsFrameLargerThanVisibleArea() {
        let frame = CGRect(x: 2000, y: -500, width: 1600, height: 900)
        XCTAssertEqual(FloatingPlacement.clamp(frame, to: visible), visible)
    }

    @MainActor
    func testDefaultThemeUsesSubtitleAndCardHeightsAreBounded() throws {
        let suite = "test.floating.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ThemeStore(userDefaults: defaults)
        let theme = store.config
        XCTAssertEqual(theme.presetID, .minimalSubtitle)
        XCTAssertEqual(theme.resolvedFloatingStyle, .subtitle)
        XCTAssertLessThanOrEqual(FloatingLyricsController.targetHeight(for: theme), 68)
        XCTAssertGreaterThanOrEqual(FloatingLyricsController.targetHeight(for: theme), 48)
        store.config.showTranslation = false
        XCTAssertEqual(FloatingLyricsController.targetHeight(for: store.config), 48)
        store.applyPreset(.appleMusicGlass)
        XCTAssertEqual(FloatingLyricsController.targetHeight(for: store.config), 140)
        store.config.primaryFontSize = 80
        XCTAssertEqual(FloatingLyricsController.targetHeight(for: store.config), 170)
    }

    @MainActor
    func testTargetHeightNeverClipsAcrossFullFontSliderRange() {
        let styles: [FloatingStyle] = [.subtitle, .glassStrip, .immersiveCard]
        for style in styles {
            for primary in stride(from: 18.0, through: 40.0, by: 2.0) {
                for trans in stride(from: 11.0, through: 24.0, by: 3.0) {
                    var config = ThemeConfig.preset(.minimalSubtitle)
                    config.floatingStyle = style
                    config.primaryFontSize = primary
                    config.translationFontSize = trans
                    config.showTranslation = true

                    let primaryH = FloatingLyricsController.fontLineHeight(config.makeNSFont(sizeOverride: primary))
                    let transH = FloatingLyricsController.fontLineHeight(config.makeTranslationNSFont(sizeOverride: trans))
                    let height = FloatingLyricsController.targetHeight(for: config)

                    if style == .immersiveCard {
                        let surroundingH = FloatingLyricsController.fontLineHeight(NSFont.systemFont(ofSize: 15, weight: .medium))
                        let showPrev = primary <= 28
                        let spacing: CGFloat = showPrev ? 7 : 9
                        let minRequired = (showPrev ? surroundingH + spacing : 0) + primaryH + transH + 2 + spacing + surroundingH + 24
                        XCTAssertGreaterThanOrEqual(height, minRequired,
                                                    "ImmersiveCard clipped at primary=\(primary), trans=\(trans)")
                    } else {
                        // 2pt VStack spacing + 8pt vertical padding + 6pt safety
                        let minRequired = primaryH + transH + 2 + 14
                        XCTAssertGreaterThanOrEqual(height, minRequired,
                                                    "Style \(style) clipped at primary=\(primary), trans=\(trans)")
                    }
                }
            }
        }
    }

    func testDragPolicyBlocksNonDraggablePillAndExcludedRegions() {
        // Non-draggable pill must NEVER begin drag even if hit test isn't excluded
        XCTAssertFalse(FloatingDragPolicy.shouldBeginDrag(allowsDrag: false, hasDragHandler: false, excludedByHitTest: false))
        XCTAssertFalse(FloatingDragPolicy.shouldBeginDrag(allowsDrag: false, hasDragHandler: true, excludedByHitTest: false))
        // Panel without drag handlers must not begin drag
        XCTAssertFalse(FloatingDragPolicy.shouldBeginDrag(allowsDrag: true, hasDragHandler: false, excludedByHitTest: false))
        // Panel with excluded region must not begin drag
        XCTAssertFalse(FloatingDragPolicy.shouldBeginDrag(allowsDrag: true, hasDragHandler: true, excludedByHitTest: true))
        // Main lyrics panel over active content area can drag
        XCTAssertTrue(FloatingDragPolicy.shouldBeginDrag(allowsDrag: true, hasDragHandler: true, excludedByHitTest: false))
    }

    func testPointerPollingStateStopsPollingAfterExitLinger() {
        var state = PointerPollingState(dwellDuration: 0.25, lingerDuration: 0.60)
        XCTAssertFalse(state.isActive)
        XCTAssertFalse(state.needsPolling)

        // 1. Pointer enters content at t=10.0 -> waiting for 0.25s dwell
        XCTAssertFalse(state.step(now: 10.0, eligible: true, nearTrigger: true, insideActiveRegion: true))
        XCTAssertTrue(state.needsPolling)
        XCTAssertNotNil(state.enteredAt)

        // 2. At t=10.26 -> dwell reached -> pill becomes active
        XCTAssertTrue(state.step(now: 10.26, eligible: true, nearTrigger: true, insideActiveRegion: true))
        XCTAssertTrue(state.isActive)
        XCTAssertTrue(state.needsPolling)
        XCTAssertNil(state.exitedAt)

        // 3. Pointer leaves at t=11.0 -> lingering for 0.6s
        XCTAssertTrue(state.step(now: 11.0, eligible: true, nearTrigger: false, insideActiveRegion: false))
        XCTAssertTrue(state.isActive)
        XCTAssertTrue(state.needsPolling)
        XCTAssertNotNil(state.exitedAt)

        // 4. Still lingering at t=11.5
        XCTAssertTrue(state.step(now: 11.5, eligible: true, nearTrigger: false, insideActiveRegion: false))
        XCTAssertTrue(state.isActive)

        // 5. Linger expired at t=11.65 -> inactive, exitedAt cleared, polling STOPPED!
        XCTAssertFalse(state.step(now: 11.65, eligible: true, nearTrigger: false, insideActiveRegion: false))
        XCTAssertFalse(state.isActive)
        XCTAssertNil(state.enteredAt)
        XCTAssertNil(state.exitedAt)
        XCTAssertFalse(state.needsPolling)

        // 6. Brief hover that leaves before dwell expires must also stop polling immediately
        XCTAssertFalse(state.step(now: 20.0, eligible: true, nearTrigger: true, insideActiveRegion: true))
        XCTAssertTrue(state.needsPolling)
        XCTAssertFalse(state.step(now: 20.1, eligible: true, nearTrigger: false, insideActiveRegion: false))
        XCTAssertFalse(state.needsPolling)
    }

    func testMenuBarNotchAvoidanceNeverLocksDisplayLimitToZero() {
        // Step 1: 240pt overlaps notch -> shrink by 40pt to 200pt, not iconOnly
        let r1 = NotchAvoidancePolicy.nextLimit(currentRenderedWidth: 240, configuredMaxWidth: 260, overlapsNotch: true)
        XCTAssertEqual(r1.displayLimit, 200)
        XCTAssertFalse(r1.iconOnly)

        // Step 2: 140pt overlaps notch -> clamp to minimum 120pt, not iconOnly
        let r2 = NotchAvoidancePolicy.nextLimit(currentRenderedWidth: 140, configuredMaxWidth: 260, overlapsNotch: true)
        XCTAssertEqual(r2.displayLimit, 120)
        XCTAssertFalse(r2.iconOnly)

        // Step 3: 120pt still overlaps -> enter recoverable iconOnly with non-zero floor limit (120)
        let r3 = NotchAvoidancePolicy.nextLimit(currentRenderedWidth: 120, configuredMaxWidth: 260, overlapsNotch: true)
        XCTAssertEqual(r3.displayLimit, 120)
        XCTAssertTrue(r3.iconOnly)

        // Step 4: Overlap clears (e.g. shorter lyric / display change) -> full recovery
        let r4 = NotchAvoidancePolicy.nextLimit(currentRenderedWidth: 120, configuredMaxWidth: 260, overlapsNotch: false)
        XCTAssertNil(r4.displayLimit)
        XCTAssertFalse(r4.iconOnly)
    }

    func testMenuBarTickerPolicyCapsRateAndStopsWhenNoOverflowOrMinimal() {
        XCTAssertGreaterThanOrEqual(MenuBarTickerPolicy.targetInterval, 1.0 / 12.0 - 0.0001)

        // Overflowing + playing + visible + followScroll + vivid -> runs
        XCTAssertTrue(MenuBarTickerPolicy.shouldRunTicker(
            showMenuBarLyrics: true, isPlaying: true, hasText: true, textOverflows: true,
            followScroll: true, animationIntensity: .vivid, isStatusItemVisible: true, isIconOnly: false
        ))

        // No text overflow -> 0 fps!
        XCTAssertFalse(MenuBarTickerPolicy.shouldRunTicker(
            showMenuBarLyrics: true, isPlaying: true, hasText: true, textOverflows: false,
            followScroll: true, animationIntensity: .vivid, isStatusItemVisible: true, isIconOnly: false
        ))

        // Minimal power-saving mode -> 0 fps!
        XCTAssertFalse(MenuBarTickerPolicy.shouldRunTicker(
            showMenuBarLyrics: true, isPlaying: true, hasText: true, textOverflows: true,
            followScroll: true, animationIntensity: .minimal, isStatusItemVisible: true, isIconOnly: false
        ))

        // followScroll disabled -> 0 fps!
        XCTAssertFalse(MenuBarTickerPolicy.shouldRunTicker(
            showMenuBarLyrics: true, isPlaying: true, hasText: true, textOverflows: true,
            followScroll: false, animationIntensity: .vivid, isStatusItemVisible: true, isIconOnly: false
        ))

        // Status item hidden or icon-only -> 0 fps!
        XCTAssertFalse(MenuBarTickerPolicy.shouldRunTicker(
            showMenuBarLyrics: true, isPlaying: true, hasText: true, textOverflows: true,
            followScroll: true, animationIntensity: .vivid, isStatusItemVisible: false, isIconOnly: false
        ))
        XCTAssertFalse(MenuBarTickerPolicy.shouldRunTicker(
            showMenuBarLyrics: true, isPlaying: true, hasText: true, textOverflows: true,
            followScroll: true, animationIntensity: .vivid, isStatusItemVisible: true, isIconOnly: true
        ))
    }

    func testLegacyConfigDecodesWithoutNewPlacementKeys() throws {
        var legacy = ThemeConfig.preset(.appleMusicGlass)
        legacy.floatingStyle = nil
        legacy.floatingOriginX = -350
        legacy.floatingOriginY = 110
        let restored = try JSONDecoder().decode(ThemeConfig.self, from: JSONEncoder().encode(legacy))
        XCTAssertEqual(restored.resolvedFloatingStyle, .immersiveCard)
        XCTAssertNil(restored.floatingAnchor)
        XCTAssertEqual(restored.floatingOriginX, -350)
        XCTAssertEqual(restored.floatingOriginY, 110)
    }

    func testNotchGeometryIsFlushWithSymmetricEarsAndFullWidthExpansion() {
        let mbp = NotchGeometry(midX: 756, top: 982, hardwareWidth: 185, menuHeight: 32, screenWidth: 1512)
        let collapsed = mbp.frame(for: .collapsed)
        XCTAssertEqual(collapsed.maxY, 982)
        XCTAssertEqual(collapsed.height, 32)
        XCTAssertEqual((collapsed.width - mbp.hardwareWidth) / 2, 32)
        XCTAssertEqual(collapsed.midX, 756)
        let compactPath = mbp.shape(for: .collapsed).path(in: CGRect(origin: .zero, size: collapsed.size))
        for center in [16.0, Double(collapsed.width) - 16] {
            XCTAssertTrue(compactPath.contains(CGPoint(x: center, y: 6)))
            XCTAssertTrue(compactPath.contains(CGPoint(x: center, y: 26)))
            XCTAssertFalse(compactPath.contains(CGPoint(x: center, y: 33)))
        }
        XCTAssertTrue(compactPath.contains(CGPoint(x: 3, y: 0.25)))
        XCTAssertFalse(compactPath.contains(CGPoint(x: 3, y: 8)))

        let expanded = mbp.frame(for: .expanded)
        XCTAssertEqual(expanded.maxY, 982)
        XCTAssertEqual(expanded.height, 148)
        XCTAssertEqual(expanded.width, 421)
        var withPreview = mbp
        withPreview.showsNextLine = true
        XCTAssertEqual(withPreview.frame(for: .expanded).maxY, expanded.maxY)
        XCTAssertEqual(withPreview.frame(for: .expanded).height, expanded.height + 22)
        XCTAssertEqual(withPreview.frame(for: .collapsed), collapsed)
        let path = mbp.shape(for: .expanded).path(in: CGRect(origin: .zero, size: expanded.size))
        XCTAssertTrue(path.contains(CGPoint(x: expanded.width / 2, y: 4)))
        XCTAssertTrue(path.contains(CGPoint(x: 20, y: 20)))
        XCTAssertTrue(path.contains(CGPoint(x: 20, y: 50)))

        let external = NotchGeometry(midX: 960, top: 1080, hardwareWidth: 0, menuHeight: 24, screenWidth: 1920)
        let extCollapsed = external.frame(for: .collapsed)
        XCTAssertEqual(extCollapsed.maxY, 1080)
        XCTAssertEqual(extCollapsed.height, 24)
        XCTAssertEqual(extCollapsed.width, 200)
    }

    func testNotchIslandShapePathFitsWithinBounds() {
        let rect = CGRect(x: 0, y: 0, width: 289, height: 32)
        let path = NotchIslandShape(bottomRadius: 10).path(in: rect)
        XCTAssertTrue(path.contains(CGPoint(x: 144, y: 16)))
        XCTAssertFalse(path.contains(CGPoint(x: 2, y: 28)))
    }

    func testFloatingPlacementAvoidsOnlyPhysicalOverlapAndStaysOnItsDisplay() throws {
        let visible = CGRect(x: -900, y: 40, width: 900, height: 600)
        let preferred = CGRect(x: -750, y: 570, width: 600, height: 56)
        let separate = CGRect(x: -600, y: 40, width: 340, height: 460)
        XCTAssertEqual(FloatingPlacement.avoiding([], from: preferred, in: visible), preferred)
        XCTAssertEqual(FloatingPlacement.avoiding([separate], from: preferred, in: visible), preferred)
        let otherDisplay = CGRect(x: 20, y: 160, width: 340, height: 460)
        XCTAssertEqual(FloatingPlacement.avoiding([otherDisplay], from: preferred, in: visible), preferred)

        let overlap = separate.offsetBy(dx: 0, dy: 126)
        let avoided = try XCTUnwrap(FloatingPlacement.avoiding([overlap], from: preferred, in: visible))
        XCTAssertEqual(avoided.maxY, overlap.minY - 12)
        XCTAssertFalse(avoided.intersects(overlap))
        XCTAssertTrue(visible.contains(avoided))
        XCTAssertNil(FloatingPlacement.avoiding([visible], from: preferred, in: visible))
    }

    func testDesktopLyricsFitAroundCompactCaptionAndControls() throws {
        let visible = CGRect(x: 0, y: 60, width: 1512, height: 890)
        let geometry = NotchGeometry(midX: 756, top: 982, hardwareWidth: 185, screenWidth: 1512)
        let shell = geometry.frame(for: .collapsed)
        let caption = geometry.compactLyricFrame
        XCTAssertEqual(caption.midX, shell.midX)
        XCTAssertEqual(caption.height, 22)
        XCTAssertEqual(caption.maxY, shell.minY - 2)
        let preferred = FloatingPlacement.anchored(.topCenter, size: CGSize(width: 760, height: 67), in: visible)
        let controls = CGRect(x: 586, y: 380, width: 340, height: 495)
        let frame = try XCTUnwrap(FloatingPlacement.avoiding([caption, controls], from: preferred, in: visible))
        XCTAssertTrue(visible.contains(frame))
        XCTAssertFalse(frame.intersects(caption))
        XCTAssertFalse(frame.intersects(controls))
    }
}
