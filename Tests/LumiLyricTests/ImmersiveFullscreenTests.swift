import AppKit
import XCTest
@testable import LumiLyricCore

final class ImmersiveFullscreenTests: XCTestCase {
    @MainActor
    func testShortcutFiltering() {
        for modifier: NSEvent.ModifierFlags in [.control, .shift, .option, .command] {
            for key: UInt16 in [49, 53, 123, 124, 125, 126] {
                XCTAssertFalse(ImmersiveFullscreenController.acceptsShortcut(
                    keyCode: key, characters: nil, modifiers: modifier, isRepeat: false
                ))
            }
        }
        XCTAssertTrue(ImmersiveFullscreenController.acceptsShortcut(
            keyCode: 13, characters: "w", modifiers: .command, isRepeat: false
        ))
        XCTAssertFalse(ImmersiveFullscreenController.acceptsShortcut(
            keyCode: 13, characters: "w", modifiers: [.shift, .command], isRepeat: false
        ))
        for key: UInt16 in [49, 53, 123, 124, 125, 126, 8, 17] {
            XCTAssertTrue(ImmersiveFullscreenController.acceptsShortcut(
                keyCode: key, characters: nil, modifiers: [.function, .numericPad], isRepeat: false
            ))
            XCTAssertEqual(ImmersiveFullscreenController.acceptsShortcut(
                keyCode: key, characters: nil, modifiers: [], isRepeat: true
            ), key == 125 || key == 126)
        }
    }

    @MainActor
    func testImmersiveControllerLifecycleAndVisibilityState() async throws {
        let app = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ThemeStore(userDefaults: defaults, saveDebounceInterval: 0)
        store.config.showMenuBarLyrics = true
        store.config.excludedAppBundleIDs = ["us.zoom.xos"]
        let vm = LyricsViewModel(
            themeStore: store,
            audioDeviceManager: AudioDeviceManager(backend: SimulatedAudioBackend()),
            statsStore: temporaryStatsStore()
        )
        vm.isDemoMode = true
        let controller = ImmersiveFullscreenController(viewModel: vm)

        defer { controller.shutdown(); vm.stop() }
        XCTAssertTrue(vm.isMenuBarTickerRunning)
        XCTAssertFalse(controller.isVisible)
        controller.show()
        XCTAssertTrue(controller.isVisible)

        controller.toggle()
        XCTAssertFalse(controller.isVisible)

        controller.toggle()
        XCTAssertTrue(controller.isVisible)

        try await Task.sleep(for: .milliseconds(450))
        let window = try XCTUnwrap(app.windows.first { $0.title == "LumiLyric 全屏沉浸歌词" })
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(vm.isImmersiveModeActive)
        XCTAssertFalse(vm.isSuppressedByExcludedApp)
        XCTAssertFalse(vm.isMenuBarTickerRunning)
        XCTAssertTrue(vm.menuBarDisplayText.isEmpty)
        vm.setFrontmostAppBundleIDForTesting("us.zoom.xos")
        XCTAssertTrue(vm.isSuppressedByExcludedApp)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(vm.isImmersiveModeActive)
        XCTAssertFalse(vm.isMenuBarTickerRunning)
        controller.show()
        XCTAssertFalse(controller.isVisible)
        vm.setFrontmostAppBundleIDForTesting("com.apple.Finder")
        XCTAssertTrue(vm.isMenuBarTickerRunning)
        XCTAssertFalse(vm.menuBarDisplayText.isEmpty)
    }
}
