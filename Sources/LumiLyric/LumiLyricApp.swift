import AppKit
import Combine
import Foundation
import LumiLyricCore

@MainActor
final class LumiLyricAppDelegate: NSObject, NSApplicationDelegate {
    private let viewModel: LyricsViewModel
    private var floatingController: FloatingLyricsController?
    private var menuBarController: MenuBarController?
    private var notchController: NotchPillController?
    private var settingsController: SettingsWindowController?
    private var immersiveController: ImmersiveFullscreenController?
    private let hotKeyManager = GlobalHotKeyManager()
    private var cancellables = Set<AnyCancellable>()

    init(viewModel: LyricsViewModel, menuBarController: MenuBarController? = nil) {
        self.viewModel = viewModel
        self.menuBarController = menuBarController
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let floating = FloatingLyricsController(viewModel: viewModel)
        let menuBar = MenuBarController(viewModel: viewModel)
        let notch = NotchPillController(viewModel: viewModel)
        let settings = SettingsWindowController(viewModel: viewModel) { [weak floating] in
            floating?.resetPositionToDefault()
        }
        let immersive = ImmersiveFullscreenController(viewModel: viewModel)

        self.floatingController = floating
        self.menuBarController = menuBar
        self.notchController = notch
        self.settingsController = settings
        self.immersiveController = immersive

        viewModel.onOpenSettings = { [weak self] in
            self?.settingsController?.showWindow()
        }
        viewModel.onOpenSettingsSection = { [weak self] section in
            self?.settingsController?.showWindow(sectionRawValue: section)
        }
        viewModel.onOpenPopover = { [weak menuBar] in
            menuBar?.showPopover()
        }
        viewModel.onResetFloatingPosition = { [weak floating] in
            floating?.resetPositionToDefault()
        }
        viewModel.onToggleImmersiveMode = { [weak immersive] in
            immersive?.toggle()
        }

        viewModel.themeStore.$config
            .map(\.globalHotkeysEnabled)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                self?.updateHotKeys(enabled: enabled)
            }
            .store(in: &cancellables)

        updateHotKeys(enabled: viewModel.themeStore.config.globalHotkeysEnabled)
        viewModel.start()

        let args = CommandLine.arguments
        let argSet = Set(args)
        if argSet.contains("--demo") {
            viewModel.isDemoMode = true
        }
        if argSet.contains("--enable-notch") {
            viewModel.themeStore.config.showNotchPill = true
        }
        if let backdropArg = args.first(where: { $0.hasPrefix("--backdrop=") }) {
            let value = String(backdropArg.dropFirst("--backdrop=".count))
            if let backdrop = PreviewBackdrop(rawValue: value) {
                viewModel.themeStore.config.previewBackdrop = backdrop
            }
        }
        let settingsTab = args.first(where: { $0.hasPrefix("--settings-tab=") })
            .map { String($0.dropFirst("--settings-tab=".count)) }
        if argSet.contains("--open-settings") || settingsTab != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.settingsController?.showWindow(sectionRawValue: settingsTab)
            }
        }
        if argSet.contains("--open-popover") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                self?.menuBarController?.showPopover()
            }
        }
        if argSet.contains("--open-immersive") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
                self?.immersiveController?.show()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        menuBarController?.showControlsFromReopen()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await viewModel.prepareSyncForTermination()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKeyManager.unregister()
        menuBarController?.shutdown()
        floatingController?.shutdown()
        notchController?.shutdown()
        immersiveController?.shutdown()
        settingsController?.closeWindow()
        viewModel.stop()
        viewModel.themeStore.flushPendingSave()
    }

    private func updateHotKeys(enabled: Bool) {
        if enabled {
            hotKeyManager.register(callbacks: GlobalHotKeyManager.Callbacks(
                onToggleFloating: { [weak self] in
                    self?.viewModel.themeStore.config.showFloatingWindow.toggle()
                },
                onToggleClickThrough: { [weak self] in
                    self?.viewModel.themeStore.config.floatingClickThrough.toggle()
                },
                onTogglePlayPause: { [weak self] in
                    self?.viewModel.playPause()
                },
                onPreviousTrack: { [weak self] in
                    self?.viewModel.previousTrack()
                },
                onNextTrack: { [weak self] in
                    self?.viewModel.nextTrack()
                },
                onOffsetBackward: { [weak self] in
                    self?.viewModel.adjustOffset(by: -0.1)
                },
                onOffsetForward: { [weak self] in
                    self?.viewModel.adjustOffset(by: 0.1)
                },
                onToggleTranslation: { [weak self] in
                    self?.viewModel.themeStore.config.showTranslation.toggle()
                },
                onCopyCurrentLyric: { [weak self] in
                    _ = self?.viewModel.copyCurrentLyricLine(includeAttribution: true)
                },
                onToggleImmersiveMode: { [weak self] in
                    self?.viewModel.onToggleImmersiveMode?()
                }
            ))
        } else {
            hotKeyManager.unregister()
        }
    }
}

@main
enum LumiLyricEntry {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = LumiLyricAppDelegate(viewModel: LyricsViewModel())
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
