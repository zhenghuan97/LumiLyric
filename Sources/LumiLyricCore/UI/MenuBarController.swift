import AppKit
import Combine
import CoreImage
import QuartzCore
import SwiftUI

public struct NotchAvoidancePolicy {
    public static let minimumReadableWidth: CGFloat = 120
    public static let shrinkStep: CGFloat = 40

    public struct Result: Equatable, Sendable {
        public let displayLimit: CGFloat?
        public let iconOnly: Bool

        public init(displayLimit: CGFloat?, iconOnly: Bool) {
            self.displayLimit = displayLimit
            self.iconOnly = iconOnly
        }
    }

    /// Computes the adjusted width budget when the status item collides with a hardware notch.
    /// Never locks `displayLimit` to 0 permanently; instead enters a recoverable `iconOnly` state
    /// that automatically retries when text length, screen geometry, or status item placement changes.
    public static func nextLimit(
        currentRenderedWidth: CGFloat,
        configuredMaxWidth: CGFloat,
        overlapsNotch: Bool
    ) -> Result {
        guard overlapsNotch else {
            return Result(displayLimit: nil, iconOnly: false)
        }
        let clampedConfigured = max(minimumReadableWidth, configuredMaxWidth)
        let baseline = min(currentRenderedWidth, clampedConfigured)
        if baseline > minimumReadableWidth {
            let narrowed = max(minimumReadableWidth, baseline - shrinkStep)
            return Result(displayLimit: narrowed, iconOnly: false)
        }
        return Result(displayLimit: minimumReadableWidth, iconOnly: true)
    }
}

public struct MenuBarTickerPolicy {
    /// Hard cap of 12 fps for menu bar lyric progression.
    public static let targetInterval: TimeInterval = 1.0 / 12.0

    public static func shouldRunTicker(
        showMenuBarLyrics: Bool,
        isPlaying: Bool,
        hasText: Bool,
        textOverflows: Bool,
        followScroll: Bool,
        animationIntensity: AnimationIntensity,
        isStatusItemVisible: Bool,
        isIconOnly: Bool
    ) -> Bool {
        guard showMenuBarLyrics, isPlaying, hasText, isStatusItemVisible, !isIconOnly else {
            return false
        }
        guard followScroll, animationIntensity != .minimal else {
            return false
        }
        return textOverflows
    }
}

@MainActor
private final class MenuBarLyricView: NSView {
    private let font = NSFont.menuBarFont(ofSize: 0)
    private let fadeMask = CAGradientLayer()
    private(set) var text = ""
    private var textWidth: CGFloat = 0
    private var progress: Double = 1
    private var offset: CGFloat = 0

    var isOverflowing: Bool {
        guard !text.isEmpty, bounds.width > 0 else { return false }
        return textWidth > max(0, bounds.width - 4) + 0.5
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        fadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        fadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setText(_ text: String) {
        guard self.text != text else { return }
        self.text = text
        textWidth = text.isEmpty ? 0 : ceil((text as NSString).size(withAttributes: [.font: font]).width)
        update(progress: 1, follow: false)
    }

    func idealWidth(limit: CGFloat) -> CGFloat {
        text.isEmpty || limit <= 0 ? 0 : min(limit, textWidth + 4)
    }

    func update(progress: Double, follow: Bool) {
        let clamped = min(max(progress, 0), 1)
        let overflow = max(0, textWidth - max(0, bounds.width - 4))
        let p = min(max((clamped - 0.15) / 0.70, 0), 1)
        let newOffset = (follow && overflow > 0.5) ? overflow * p * p * (3 - 2 * p) : 0
        let changed = abs(self.progress - clamped) > 0.008 || abs(self.offset - newOffset) > 0.4
        self.progress = clamped
        self.offset = newOffset
        updateMask(overflow: overflow)
        if changed || !text.isEmpty {
            needsDisplay = true
        }
    }

    override func layout() {
        super.layout()
        updateMask(overflow: max(0, textWidth - bounds.width + 4))
    }

    private func updateMask(overflow: CGFloat) {
        guard let layer, bounds.width > 0 else { return }
        guard overflow > 0.5 else {
            layer.mask = nil
            return
        }
        let fade = min(0.25, 16 / bounds.width)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fadeMask.frame = bounds
        fadeMask.colors = [offset > 0.4 ? NSColor.clear.cgColor : NSColor.white.cgColor,
                           NSColor.white.cgColor, NSColor.white.cgColor,
                           overflow - offset > 0.4 ? NSColor.clear.cgColor : NSColor.white.cgColor]
        fadeMask.locations = [0, NSNumber(value: fade), NSNumber(value: 1 - fade), 1]
        layer.mask = fadeMask
        CATransaction.commit()
    }

    override var isFlipped: Bool { true }

    // The status item button handles clicks, including those over this view.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !text.isEmpty else { return }
        let value = text as NSString
        let textHeight = ceil(value.size(withAttributes: [.font: font]).height)
        let origin = CGPoint(x: 2 - offset, y: floor((bounds.height - textHeight) / 2.0))
        if progress >= 0.995 {
            value.draw(at: origin, withAttributes: [.font: font, .foregroundColor: NSColor.labelColor])
            return
        }
        value.draw(at: origin, withAttributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: CGRect(x: origin.x, y: 0, width: textWidth * progress, height: bounds.height)).addClip()
        value.draw(at: origin, withAttributes: [.font: font, .foregroundColor: NSColor.labelColor])
        NSGraphicsContext.restoreGraphicsState()
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? { text }
}

@MainActor
private final class PassiveImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
public final class PopoverVisibilityState: ObservableObject {
    @Published public var isOpen = false
    public init(isOpen: Bool = false) {
        self.isOpen = isOpen
    }
}

private final class ControlsFallbackPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

enum ControlsDismissalPolicy {
    static func isEscape(keyCode: UInt16) -> Bool { keyCode == 53 }

    static func shouldDismissAfterResign(isOpen: Bool, isActive: Bool) -> Bool {
        isOpen && !isActive
    }
}

@MainActor
public final class MenuBarController: NSObject, NSPopoverDelegate, NSWindowDelegate {
    static func canAnchorControls(frame: CGRect, screen: CGRect, notch: CGRect?,
                                  isVisible: Bool, isOnActiveSpace: Bool) -> Bool {
        isVisible && isOnActiveSpace && frame.width >= 20 && frame.height >= 16
            && screen.contains(frame) && notch?.intersects(frame) != true
    }

    private let viewModel: LyricsViewModel
    private let popoverState = PopoverVisibilityState()
    private let controlItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let iconView = PassiveImageView(frame: .zero)
    private let lyricView = MenuBarLyricView(frame: .zero)
    private var popover: NSPopover?
    private var controlsPanel: NSPanel?
    private var outsideClickMonitor: Any?
    private var localClickMonitor: Any?
    private var anchorValidation: Task<Void, Never>?
    private var resignValidation: Task<Void, Never>?
    private var openingDeadline: TimeInterval = 0
    private var presentationID = UUID()
    private var cancellables = Set<AnyCancellable>()
    private var ticker: Timer?
    private var pauseFade: Task<Void, Never>?
    private var pauseFadeGeneration: UInt64 = 0
    private var avoidance: Task<Void, Never>?
    private var displayLimit: CGFloat?
    private var temporarilyIconOnly = false
    private var lastRenderedText = ""
    private var requestedWidth: CGFloat = 0
    private var quitting = false

    public init(viewModel: LyricsViewModel) {
        self.viewModel = viewModel
        super.init()
        setupControlItem()
        observeState()
        updateLyricsStatusItem()
        viewModel.onCloseControls = { [weak self] in self?.closePopover() }
    }

    public func shutdown() {
        quitting = true
        stopTicker()
        pauseFadeGeneration &+= 1
        pauseFade?.cancel()
        pauseFade = nil
        avoidance?.cancel()
        avoidance = nil
        closePopover()
        popover = nil
    }

    private func setupControlItem() {
        // Keep the existing menu bar position when upgrading to Melo.
        controlItem.autosaveName = "LumiLyric_ControlItem"
        guard let button = controlItem.button else { return }
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        let image = NSImage(systemSymbolName: "music.quarternote.3", accessibilityDescription: "Melo")?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        iconView.image = image
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = .labelColor
        button.image = nil
        button.title = ""
        button.toolTip = "打开 Melo 主控面板"
        button.setAccessibilityLabel("打开 Melo 主控面板")
        button.target = self
        button.action = #selector(statusItemAction)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.addSubview(iconView)
        button.addSubview(lyricView)
    }

    private func makePopover() -> NSPopover {
        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.delegate = self
        popover.contentSize = NSSize(width: 340, height: 460)
        popover.contentViewController = makeControlsContent()
        return popover
    }

    private func makeControlsContent() -> NSViewController {
        NSHostingController(rootView: MenuBarPopoverView(
            viewModel: viewModel,
            popoverState: popoverState,
            onDismiss: { [weak self] in self?.closePopover() },
            onQuit: { [weak self] in self?.quit() }
        ))
    }

    private func observeState() {
        viewModel.$raisedNotchFrame.dropFirst()
            .sink { [weak self] frame in
                guard let self, let panel = self.controlsPanel, panel.isVisible, let screen = panel.screen else { return }
                self.positionControlsPanel(panel, on: screen, notchFrame: frame)
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.validateResignation() }
            .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.closePopover() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didHideNotification)
            .sink { [weak self] _ in self?.closePopover() }
            .store(in: &cancellables)

        viewModel.$menuBarDisplayText.receive(on: RunLoop.main)
            .sink { [weak self] newText in
                guard let self else { return }
                // When lyric text changes while icon-only due to notch overlap, retry fitting the new text
                if self.temporarilyIconOnly && !newText.isEmpty && newText != self.lastRenderedText {
                    self.temporarilyIconOnly = false
                    self.displayLimit = nil
                }
                self.updateLyricsStatusItem()
            }.store(in: &cancellables)

        viewModel.$isImmersiveModeActive.combineLatest(viewModel.$isSuppressedByExcludedApp)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateLyricsStatusItem() }.store(in: &cancellables)

        viewModel.$playbackStatus.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateLyricsStatusItem() }.store(in: &cancellables)

        viewModel.themeStore.$config
            .map { [
                $0.showMenuBarLyrics ? 1.0 : 0.0,
                $0.showNotchPill ? 1.0 : 0.0,
                $0.menuBarMaxWidth,
                $0.menuBarFollowScroll == false ? 0.0 : 1.0,
                $0.animationIntensity == .minimal ? 0.0 : 1.0
            ] }
            .removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.displayLimit = nil
                self?.temporarilyIconOnly = false
                self?.updateLyricsStatusItem()
            }.store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.displayLimit = nil
                self?.temporarilyIconOnly = false
                self?.updateLyricsStatusItem()
            }.store(in: &cancellables)
    }

    private func updateLyricsStatusItem() {
        guard !quitting else { return }
        let showLyrics = viewModel.menuBarLyricsEnabled
        let playing = viewModel.playbackStatus == .playing
        if playing || !showLyrics {
            pauseFadeGeneration &+= 1
            pauseFade?.cancel()
            pauseFade = nil
            lyricView.alphaValue = 1
        }
        if showLyrics && playing && !viewModel.menuBarDisplayText.isEmpty {
            let text = viewModel.menuBarDisplayText
            lastRenderedText = text
            lyricView.alphaValue = 1
            lyricView.setText(text)
            layoutLyric()
            syncTickerAndProgress()
        } else {
            stopTicker()
            if showLyrics && viewModel.playbackStatus == .paused && !lastRenderedText.isEmpty {
                if pauseFade == nil {
                    pauseFadeGeneration &+= 1
                    let expectedGen = pauseFadeGeneration
                    pauseFade = Task { @MainActor [weak self] in
                        defer {
                            if let self, self.pauseFadeGeneration == expectedGen {
                                self.pauseFade = nil
                            }
                        }
                        do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
                        guard let self, self.pauseFadeGeneration == expectedGen,
                              self.viewModel.playbackStatus == .paused else { return }
                        await NSAnimationContext.runAnimationGroup { context in
                            context.duration = 0.18
                            self.lyricView.animator().alphaValue = 0
                        }
                        guard !Task.isCancelled, self.pauseFadeGeneration == expectedGen,
                              self.viewModel.playbackStatus == .paused else {
                            self.lyricView.alphaValue = 1
                            return
                        }
                        self.clearLyric()
                        self.lyricView.alphaValue = 1
                    }
                }
            } else {
                clearLyric()
            }
        }
    }

    private func clearLyric() {
        lastRenderedText = ""
        lyricView.setText("")
        layoutLyric()
    }

    private func layoutLyric() {
        guard let button = controlItem.button else { return }
        let configuredMax = min(max(viewModel.themeStore.config.menuBarMaxWidth, 120), 360)
        let limit = temporarilyIconOnly ? 0 : (displayLimit ?? configuredMax)
        let width = lyricView.idealWidth(limit: limit)
        let barHeight = max(button.bounds.height, button.window?.frame.height ?? 0, NSStatusBar.system.thickness)
        let iconSize: CGFloat = 18
        let iconY = floor((barHeight - iconSize) / 2.0)
        let target: CGFloat
        if width > 0 {
            let iconX: CGFloat = 5
            let lyricX: CGFloat = iconX + iconSize + 5
            iconView.frame = CGRect(x: iconX, y: iconY, width: iconSize, height: iconSize)
            lyricView.frame = CGRect(x: lyricX, y: 0, width: width, height: barHeight)
            target = lyricX + width + 4
        } else {
            let compactWidth: CGFloat = 28
            iconView.frame = CGRect(x: floor((compactWidth - iconSize) / 2.0), y: iconY, width: iconSize, height: iconSize)
            lyricView.frame = .zero
            target = compactWidth
        }
        if requestedWidth != target {
            requestedWidth = target
            controlItem.length = target
        }
        avoidance?.cancel()
        if width > 0 {
            avoidance = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                self?.avoidNotch()
            }
        }
    }

    private func avoidNotch() {
        guard let window = controlItem.button?.window, let screen = window.screen,
              screen.safeAreaInsets.top > 0,
              let notchLeft = screen.auxiliaryTopLeftArea?.maxX,
              let notchRight = screen.auxiliaryTopRightArea?.minX,
              notchRight > notchLeft else { return }
        let clearance = viewModel.themeStore.config.showNotchPill ? NotchGeometry.collapsedEarWidth : 6
        let overlapsNotch = window.frame.minX < notchRight + clearance && window.frame.maxX > notchLeft - clearance
        let configuredMax = min(max(viewModel.themeStore.config.menuBarMaxWidth, 120), 360)
        let result = NotchAvoidancePolicy.nextLimit(
            currentRenderedWidth: lyricView.frame.width,
            configuredMaxWidth: configuredMax,
            overlapsNotch: overlapsNotch
        )
        guard overlapsNotch else { return }
        displayLimit = result.displayLimit
        temporarilyIconOnly = result.iconOnly
        layoutLyric()
        syncTickerAndProgress()
    }

    private func syncTickerAndProgress() {
        let config = viewModel.themeStore.config
        let windowVisible = controlItem.button?.window?.isVisible ?? false
        let shouldTick = MenuBarTickerPolicy.shouldRunTicker(
            showMenuBarLyrics: viewModel.menuBarLyricsEnabled,
            isPlaying: viewModel.playbackStatus == .playing,
            hasText: !lyricView.text.isEmpty,
            textOverflows: lyricView.isOverflowing,
            followScroll: config.menuBarFollowScroll != false,
            animationIntensity: config.animationIntensity,
            isStatusItemVisible: windowVisible,
            isIconOnly: temporarilyIconOnly
        )

        if shouldTick {
            refreshProgress()
            if ticker == nil {
                let timer = Timer(timeInterval: MenuBarTickerPolicy.targetInterval, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.refreshProgress() }
                }
                timer.tolerance = 0.02
                RunLoop.main.add(timer, forMode: .common)
                ticker = timer
            }
        } else {
            stopTicker()
            // Static line update on line change: render crisp full text with zero background ticking
            lyricView.update(progress: 1, follow: false)
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func refreshProgress() {
        let config = viewModel.themeStore.config
        let windowVisible = controlItem.button?.window?.isVisible ?? false
        guard MenuBarTickerPolicy.shouldRunTicker(
            showMenuBarLyrics: viewModel.menuBarLyricsEnabled,
            isPlaying: viewModel.playbackStatus == .playing,
            hasText: !lyricView.text.isEmpty,
            textOverflows: lyricView.isOverflowing,
            followScroll: config.menuBarFollowScroll != false,
            animationIntensity: config.animationIntensity,
            isStatusItemVisible: windowVisible,
            isIconOnly: temporarilyIconOnly
        ) else {
            stopTicker()
            lyricView.update(progress: 1, follow: false)
            return
        }
        let now = CACurrentMediaTime()
        let lines = viewModel.displayLyrics?.lines ?? []
        let index = viewModel.timeline.displayLineIndex(in: lines, at: now)
        let progress = index.flatMap { lines[$0].text == lyricView.text ? lines[$0] : nil }
            .map { viewModel.timeline.lineProgress(for: $0, at: now) } ?? 1
        lyricView.update(progress: progress, follow: true)
    }

    @objc private func statusItemAction() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            guard let button = controlItem.button else { return }
            makeStatusMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
        } else {
            togglePopover()
        }
    }

    func makeStatusMenu() -> NSMenu {
        let menu = NSMenu(title: "Melo")
        func add(_ title: String, _ action: Selector) {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        add("打开 Melo 主控面板", #selector(showPopover))
        menu.addItem(.separator())
        add(viewModel.themeStore.config.showFloatingWindow ? "隐藏桌面歌词" : "显示桌面歌词", #selector(toggleFloating))
        add("切换点击穿透", #selector(toggleClickThrough))
        add("听歌统计…", #selector(openListeningStats))
        add("Melo 设置…", #selector(openSettings))
        menu.addItem(.separator())
        add("关于 Melo", #selector(openAbout))
        add("退出 Melo", #selector(quit))
        return menu
    }

    @objc private func openAbout() {
        closePopover()
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "Melo"])
    }

    @objc private func toggleFloating() { viewModel.themeStore.config.showFloatingWindow.toggle() }
    @objc private func toggleClickThrough() { viewModel.themeStore.config.floatingClickThrough.toggle() }
    @objc private func openListeningStats() {
        Self.showListeningStats(for: viewModel, dismiss: closePopover)
    }

    static func showListeningStats(for viewModel: LyricsViewModel, dismiss: () -> Void) {
        dismiss()
        viewModel.onOpenSettingsSection?(SettingsTab.listeningStats.rawValue)
    }

    @objc private func openSettings() {
        closePopover()
        viewModel.onOpenSettings?()
    }

    @objc private func quit() {
        guard !quitting else { return }
        shutdown()
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }

    private func anchorButton() -> NSStatusBarButton? {
        guard controlItem.isVisible, let button = controlItem.button, !button.isHiddenOrHasHiddenAncestor,
              button.alphaValue > 0, let window = button.window, window.alphaValue > 0,
              let screen = window.screen else { return nil }
        let notch = screen.auxiliaryTopLeftArea.flatMap { left in
            screen.auxiliaryTopRightArea.map { right in
                CGRect(x: left.maxX, y: left.minY, width: right.minX - left.maxX, height: left.height)
            }
        }
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        guard Self.canAnchorControls(frame: frame, screen: screen.frame, notch: notch,
                                    isVisible: window.isVisible, isOnActiveSpace: window.isOnActiveSpace) else { return nil }
        return button
    }

    private func showControlsPanel() {
        let panel = controlsPanel ?? ControlsFallbackPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 460),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        if controlsPanel == nil {
            panel.title = "Melo 主控面板"
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isFloatingPanel = true
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            panel.isMovableByWindowBackground = true
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.contentViewController = makeControlsContent()
            panel.contentView?.wantsLayer = true
            panel.contentView?.layer?.cornerRadius = 18
            panel.contentView?.layer?.masksToBounds = true
            panel.setContentSize(NSSize(width: 340, height: 460))
            panel.delegate = self
            controlsPanel = panel
        }
        let pointer = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main {
            positionControlsPanel(panel, on: screen, notchFrame: viewModel.raisedNotchFrame)
        }
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        viewModel.controlPanelWindow = panel
        watchOutsideClicks()
    }

    private func positionControlsPanel(_ panel: NSPanel, on screen: NSScreen, notchFrame: CGRect?) {
        let work = screen.visibleFrame
        let top = notchFrame.flatMap { screen.frame.intersects($0) ? $0.minY - 12 : nil }
            ?? (work.maxY - max(0, min(120, work.height - panel.frame.height)))
        let topLeft = NSPoint(x: work.midX - panel.frame.width / 2, y: top)
        if topLeft != NSPoint(x: panel.frame.minX, y: panel.frame.maxY) {
            panel.setFrameTopLeftPoint(topLeft)
        }
    }

    private func setControlsOpen(_ isOpen: Bool) {
        if popoverState.isOpen != isOpen { popoverState.isOpen = isOpen }
        if !isOpen { viewModel.controlPanelWindow = nil }
    }

    private func validateResignation() {
        guard popoverState.isOpen else { return }
        resignValidation?.cancel()
        let delay = max(0, openingDeadline - CACurrentMediaTime())
        if delay == 0 {
            dismissControlsIfInactive(isActive: NSApp.isActive)
            return
        }
        resignValidation = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self else { return }
            self.resignValidation = nil
            self.dismissControlsIfInactive(isActive: NSApp.isActive)
        }
    }

    func dismissControlsIfInactive(isActive: Bool) {
        if ControlsDismissalPolicy.shouldDismissAfterResign(isOpen: popoverState.isOpen, isActive: isActive) {
            closePopover()
        }
    }

    func handleControlsKeyDown(_ keyCode: UInt16) -> Bool {
        guard popoverState.isOpen, ControlsDismissalPolicy.isEscape(keyCode: keyCode) else { return false }
        closePopover()
        return true
    }

    private func watchOutsideClicks() {
        guard outsideClickMonitor == nil, localClickMonitor == nil else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        let currentPresentation = presentationID
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.presentationID == currentPresentation else { return }
                self.closePopover()
            }
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
            guard let self, self.popoverState.isOpen else { return event }
            if event.type == .keyDown {
                return self.handleControlsKeyDown(event.keyCode) ? nil : event
            }
            if let window = event.window,
               window === self.controlItem.button?.window
                    || window === self.popover?.contentViewController?.view.window
                    || window === self.controlsPanel { return event }
            self.closePopover()
            return event
        }
    }

    private func stopWatchingOutsideClicks() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        outsideClickMonitor = nil
        localClickMonitor = nil
    }

    public func togglePopover() {
        if popover?.isShown == true || controlsPanel?.isVisible == true { closePopover() }
        else { showPopover() }
    }

    public func showControlsFromReopen() {
        guard !quitting else { return }
        openingDeadline = CACurrentMediaTime() + 0.25
        NSApp.activate()
        // Menu bar managers can hide the item without changing its AppKit visibility.
        showFallbackControls()
    }

    @objc public func showPopover() {
        guard !quitting else { return }
        openingDeadline = CACurrentMediaTime() + 0.25
        NSApp.activate(ignoringOtherApps: true)
        setControlsOpen(true)
        if controlsPanel?.isVisible == true {
            controlsPanel?.makeKeyAndOrderFront(nil)
            return
        }
        if let button = anchorButton() {
            let current = popover ?? makePopover()
            popover = current
            if !current.isShown { current.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
            if current.isShown {
                viewModel.controlPanelWindow = current.contentViewController?.view.window
                watchOutsideClicks()
                anchorValidation?.cancel()
                anchorValidation = Task { @MainActor [weak self, weak current] in
                    do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                    guard let self, let current, current.isShown else { return }
                    self.anchorValidation = nil
                    if self.anchorButton() == nil || current.contentViewController?.view.window?.isVisible != true {
                        self.showFallbackControls()
                    }
                }
                return
            }
        }
        showFallbackControls()
    }

    private func showFallbackControls() {
        resetPresentationObservers()
        setControlsOpen(true)
        showControlsPanel()
        popover?.close()
    }

    public func closePopover() {
        resetPresentationObservers()
        popover?.close()
        controlsPanel?.orderOut(nil)
        setControlsOpen(false)
    }

    private func resetPresentationObservers() {
        presentationID = UUID()
        resignValidation?.cancel()
        resignValidation = nil
        anchorValidation?.cancel()
        anchorValidation = nil
        stopWatchingOutsideClicks()
    }

    public func popoverDidShow(_ notification: Notification) {
        guard let shown = notification.object as? NSPopover, shown === popover,
              shown.isShown, controlsPanel?.isVisible != true else { return }
        viewModel.controlPanelWindow = shown.contentViewController?.view.window
    }

    public func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover, !closed.isShown,
              controlsPanel?.isVisible != true else { return }
        resetPresentationObservers()
        setControlsOpen(false)
    }

    public func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel, panel === controlsPanel else { return }
        closePopover()
    }
}

// MARK: - Iteration 3 Main Popover (340 x 460 Artwork-Diffusion, Zero Nested Cards)

public struct MenuBarPopoverView: View {
    @ObservedObject var viewModel: LyricsViewModel
    @ObservedObject var popoverState: PopoverVisibilityState
    let onDismiss: () -> Void
    let onQuit: () -> Void

    private var config: ThemeConfig { viewModel.themeStore.config }
    private var palette: ArtworkPalette { viewModel.artworkManager.palette }
    private var hasTrack: Bool {
        viewModel.currentTrack != nil && viewModel.playbackStatus != .notRunning
    }

    public init(
        viewModel: LyricsViewModel,
        popoverState: PopoverVisibilityState,
        onDismiss: @escaping () -> Void = {},
        onQuit: @escaping () -> Void = {}
    ) {
        self.viewModel = viewModel
        self.popoverState = popoverState
        self.onDismiss = onDismiss
        self.onQuit = onQuit
    }

    public var body: some View {
        Group {
            if popoverState.isOpen {
                popoverContent
            }
        }
        .frame(width: 340, height: 460)
        .clipped()
        .preferredColorScheme(.dark)
    }

    private var popoverContent: some View {
        ZStack {
            PopoverBackdrop(
                artwork: hasTrack ? viewModel.artworkManager.currentImage : nil,
                palette: palette,
                trackID: hasTrack ? viewModel.currentTrack?.id : nil,
                animating: popoverState.isOpen && viewModel.playbackStatus == .playing && config.animationIntensity != .minimal
            )

            VStack(spacing: 0) {
                PopoverHeader(
                    viewModel: viewModel,
                    hasTrack: hasTrack,
                    onDismiss: onDismiss,
                    onQuit: onQuit
                )
                .padding(.horizontal, LL.Space.l)
                .padding(.top, LL.Space.l)

                if let errorText = viewModel.quotesStore.saveError ?? viewModel.activeErrorBanner {
                    compactErrorStrip(errorText)
                        .padding(.horizontal, LL.Space.l)
                        .padding(.top, LL.Space.s)
                }

                if hasTrack {
                    PopoverScrubBar(
                        viewModel: viewModel,
                        popoverState: popoverState
                    )
                    .padding(.horizontal, LL.Space.l)
                    .padding(.top, 14)

                    PopoverTransportRow(viewModel: viewModel)
                        .padding(.top, 10)

                    PopoverFadingLyricsList(
                        viewModel: viewModel,
                        popoverState: popoverState,
                        config: config,
                        onDismiss: onDismiss
                    )
                    .padding(.top, 6)
                } else {
                    emptyPlaybackArea
                }

                PopoverToolbar(
                    viewModel: viewModel,
                    onDismiss: onDismiss
                )
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(LL.refractionRim.opacity(0.65), lineWidth: 0.75)
                .allowsHitTesting(false)
        )
    }

    private var emptyPlaybackArea: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "music.note")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.white.opacity(0.30))
            Text("打开 Spotify、Apple Music 或网易云音乐开始播放")
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.50))
            Button("先看看演示") {
                viewModel.isDemoMode = true
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.accentColor)
            .padding(.top, 2)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func compactErrorStrip(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                if viewModel.quotesStore.saveError != nil { viewModel.quotesStore.dismissSaveError() }
                else { viewModel.dismissErrorBanner() }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.65))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule().fill(Color.orange.opacity(0.20))
        )
    }
}

@MainActor
private final class DiffusedArtworkCache {
    private final class Entry {
        weak var source: NSImage?
        let image: NSImage

        init(source: NSImage, image: NSImage) {
            self.source = source
            self.image = image
        }
    }

    static let shared = DiffusedArtworkCache()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let cache = NSCache<NSString, Entry>()

    private init() {
        cache.countLimit = 12
        cache.totalCostLimit = 32 * 1024 * 1024
    }

    func diffusedImage(from source: NSImage) -> NSImage? {
        let size = source.size
        let cacheKey = "\(ObjectIdentifier(source))-\(size.width)x\(size.height)" as NSString
        if let cached = cache.object(forKey: cacheKey), cached.source === source {
            return cached.image
        }
        guard let artwork = source.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let thumbnail = downsample(artwork) else { return nil }
        let ciInput = CIImage(cgImage: thumbnail)

        let extent = ciInput.extent
        let clamped = ciInput.clampedToExtent()

        guard let satFilter = CIFilter(name: "CIColorControls") else { return nil }
        satFilter.setValue(clamped, forKey: kCIInputImageKey)
        satFilter.setValue(1.55, forKey: kCIInputSaturationKey)
        satFilter.setValue(1.05, forKey: kCIInputContrastKey)
        guard let saturated = satFilter.outputImage else { return nil }

        guard let blurFilter = CIFilter(name: "CIGaussianBlur") else { return nil }
        blurFilter.setValue(saturated, forKey: kCIInputImageKey)
        blurFilter.setValue(54.0, forKey: kCIInputRadiusKey)
        guard let blurred = blurFilter.outputImage?.cropped(to: extent) else { return nil }

        guard let cgImage = ciContext.createCGImage(blurred, from: extent) else { return nil }
        let result = NSImage(cgImage: cgImage, size: size)
        cache.setObject(
            Entry(source: source, image: result),
            forKey: cacheKey,
            cost: cgImage.bytesPerRow * cgImage.height
        )
        return result
    }

    private func downsample(_ image: CGImage) -> CGImage? {
        let largestSide = max(image.width, image.height)
        guard largestSide > 680 else { return image }
        let scale = 680.0 / Double(largestSide)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

private struct PopoverBackdrop: View {
    let artwork: NSImage?
    let palette: ArtworkPalette
    let trackID: String?
    let animating: Bool

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.07, blue: 0.11)

            if let artwork {
                let diffused = DiffusedArtworkCache.shared.diffusedImage(from: artwork) ?? artwork
                Image(nsImage: diffused)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 340, height: 460)
                    .scaleEffect(1.22)
                    .opacity(0.68)
                FluidAuroraBackground(palette: palette, animating: animating, intensity: 0.44)
                    .equatable()
                    .blendMode(.plusLighter)
                Color.black.opacity(0.42)
                LinearGradient(
                    colors: [.clear, .black.opacity(0.36)],
                    startPoint: .center,
                    endPoint: .bottom
                )
            } else {
                FluidAuroraBackground(palette: palette, animating: animating, intensity: 0.72)
                    .equatable()
                Color.black.opacity(0.44)
                LinearGradient(
                    colors: [.clear, .black.opacity(0.34)],
                    startPoint: .center,
                    endPoint: .bottom
                )
            }
        }
        .frame(width: 340, height: 460)
        .clipped()
        .animation(.easeInOut(duration: 0.8), value: trackID)
    }
}

private struct PopoverHeader: View {
    @ObservedObject var viewModel: LyricsViewModel
    let hasTrack: Bool
    let onDismiss: () -> Void
    let onQuit: () -> Void
    private var playing: Bool { viewModel.playbackStatus == .playing }

    var body: some View {
        HStack(spacing: LL.Space.m) {
            Button {
                viewModel.openActivePlayer()
                onDismiss()
            } label: {
                artworkView
                    .frame(width: 58, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(.white.opacity(0.15), lineWidth: LL.hairline)
                    )
                    .shadow(color: viewModel.artworkManager.palette.primary.color.opacity(playing ? 0.45 : 0.17),
                            radius: playing ? 14 : 7, y: playing ? 6 : 3)
                    .scaleEffect(playing ? 1 : 0.92)
                    .animation(LL.island, value: playing)
            }
            .buttonStyle(ArtworkLaunchButtonStyle(cornerRadius: 11, isCircular: false, showLaunchGlyph: true, hoverScale: 1.04))
            .help("打开当前音乐播放器")
            .accessibilityLabel("打开当前音乐播放器")

            VStack(alignment: .leading, spacing: 3) {
                Text(hasTrack ? (viewModel.displayTitle) : "暂无正在播放的音乐")
                    .font(LL.Typography.title)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 6) {
                    if hasTrack {
                        subtitleText
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else {
                        Text("等待播放")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.50))
                            .lineLimit(1)
                    }

                    if let sleepBadge = viewModel.sleepTimer.badgeText {
                        Button {
                            viewModel.cancelSleepTimer()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "moon.zzz.fill")
                                    .font(.system(size: 9, weight: .semibold))
                                Text(sleepBadge)
                                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            }
                            .foregroundStyle(viewModel.artworkManager.palette.accent.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(viewModel.artworkManager.palette.accent.color.opacity(0.16), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("睡眠定时运行中 · 点击取消")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            moreMenuButton
        }
        .frame(height: 58)
    }

    @ViewBuilder
    private var artworkView: some View {
        if hasTrack, let img = viewModel.artworkManager.currentImage {
            Image(nsImage: img)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                Color.white.opacity(0.08)
                Image(systemName: "music.note")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
    }

    private var subtitleText: Text {
        if viewModel.isDemoMode {
            return Text("演示 · ")
                .foregroundColor(.white.opacity(0.50))
                + Text(viewModel.displaySubtitle)
                .foregroundColor(.white.opacity(0.60))
        }
        return Text(viewModel.displaySubtitle)
            .foregroundColor(.white.opacity(0.60))
    }

    private var moreMenuButton: some View {
        Menu {
            Button("换一个歌词版本") {
                viewModel.switchToNextCandidate()
            }
            .disabled(!hasTrack)

            Button("导入 LRC 文件…") {
                onDismiss()
                viewModel.importLocalLRC()
            }
            .disabled(!hasTrack)

            Button("手动搜索歌词…") {
                onDismiss()
                viewModel.onOpenSettingsSection?("lyrics-search")
            }

            Button("生成歌词海报…") {
                onDismiss()
                LyricShareCardExporter.present(viewModel: viewModel, index: nil)
            }
            .disabled(!hasTrack || viewModel.displayLyrics?.lines.contains {
                PlaybackTimeline.hasLyricText($0.text)
            } != true)

            Button("复制当前歌词") {
                _ = viewModel.copyCurrentLyricLine(includeAttribution: true)
            }
            .disabled(!hasTrack || viewModel.displayLyrics == nil)

            Button("打开金句本…") {
                onDismiss()
                viewModel.onOpenSettingsSection?("quotes")
            }

            Button("听歌统计…") {
                MenuBarController.showListeningStats(for: viewModel, dismiss: onDismiss)
            }

            Button("全屏沉浸歌词（⌃⌥F）") {
                onDismiss()
                viewModel.onToggleImmersiveMode?()
            }

            Button("重新搜索歌词") {
                viewModel.refreshLyricsOnline()
            }
            .disabled(!hasTrack)

            Menu("睡眠定时") {
                Button("播完当前歌曲暂停") {
                    viewModel.setSleepTimer(.afterCurrentTrack)
                }
                .disabled(!hasTrack)

                Divider()

                ForEach([15, 30, 45, 60], id: \.self) { mins in
                    Button("\(mins) 分钟后暂停") {
                        viewModel.setSleepTimer(.minutes(mins))
                    }
                }

                if viewModel.sleepTimer.isActive {
                    Divider()
                    Button(viewModel.sleepTimer.cancellationTitle) {
                        viewModel.cancelSleepTimer()
                    }
                }
            }

            Divider()

            Button {
                viewModel.isDemoMode.toggle()
            } label: {
                if viewModel.isDemoMode {
                    Label("演示模式", systemImage: "checkmark")
                } else {
                    Text("演示模式")
                }
            }

            if viewModel.themeStore.config.showNotchPill {
                let compactOn = viewModel.themeStore.config.resolvedNotchCompactLyricEnabled
                Button {
                    viewModel.themeStore.config.notchCompactLyricEnabled = !compactOn
                } label: {
                    if compactOn {
                        Label("刘海下显示歌词", systemImage: "checkmark")
                    } else {
                        Text("刘海下显示歌词")
                    }
                }
            }

            Button("放回默认位置") {
                viewModel.onResetFloatingPosition?()
            }

            Divider()

            Button("退出 Melo") {
                onQuit()
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(.white.opacity(0.70))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多操作")
    }
}

/// Custom sleek capsule scrub bar (4pt idle → 6pt + 10pt thumb on hover/drag), ticking at 4Hz only while open & playing.
private struct PopoverScrubBar: View {
    @ObservedObject var viewModel: LyricsViewModel
    @ObservedObject var popoverState: PopoverVisibilityState

    @State private var isHovering = false
    @State private var isScrubbing = false
    @State private var scrubFraction: Double = 0

    private var shouldTick: Bool {
        popoverState.isOpen && viewModel.playbackStatus == .playing
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.25, paused: !shouldTick)) { _ in
            let now = CACurrentMediaTime()
            let duration = max(1, max(viewModel.timeline.duration, viewModel.currentTrack?.duration ?? 1))
            let rawPos = min(max(viewModel.rawPosition(at: now), 0), duration)
            let fraction = isScrubbing ? scrubFraction : (rawPos / duration)
            let displayedElapsed = fraction * duration
            let displayedRemaining = max(0, duration - displayedElapsed)
            let expanded = isHovering || isScrubbing

            VStack(spacing: 4) {
                GeometryReader { geo in
                    let width = max(1, geo.size.width)
                    let clamped = min(max(fraction, 0), 1)
                    let filledWidth = width * clamped

                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(.white.opacity(0.18))
                            .frame(height: expanded ? 6 : 4)

                        Capsule()
                            .fill(.white.opacity(0.90))
                            .frame(width: max(0, filledWidth), height: expanded ? 6 : 4)

                        if expanded {
                            Circle()
                                .fill(.white)
                                .frame(width: 10, height: 10)
                                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                                .offset(x: min(max(filledWidth - 5, 0), max(0, width - 10)))
                        }
                    }
                    .frame(height: 14)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                isScrubbing = true
                                scrubFraction = min(max(value.location.x / width, 0), 1)
                            }
                            .onEnded { value in
                                let finalFrac = min(max(value.location.x / width, 0), 1)
                                scrubFraction = finalFrac
                                isScrubbing = false
                                viewModel.seek(to: finalFrac * duration)
                            }
                    )
                }
                .frame(height: 14)
                .onHover { isHovering = $0 }
                .animation(LL.fade, value: expanded)

                HStack {
                    Text(formatTime(displayedElapsed))
                    Spacer()
                    Text("-\(formatTime(displayedRemaining))")
                }
                .font(LL.Typography.digits)
                .foregroundStyle(.white.opacity(isScrubbing ? 0.88 : 0.50))
                .animation(LL.fade, value: isScrubbing)
            }
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct PressScaleButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.92

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct PopoverTransportRow: View {
    @ObservedObject var viewModel: LyricsViewModel

    private var accentColor: Color { viewModel.artworkManager.palette.accent.color }

    var body: some View {
        HStack(spacing: 22) {
            Button(action: viewModel.toggleShuffle) {
                VStack(spacing: 2) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(viewModel.isShuffling ? accentColor : .white.opacity(viewModel.supportsPlaybackModes ? 0.56 : 0.25))
                    Circle()
                        .fill(accentColor)
                        .frame(width: 3.5, height: 3.5)
                        .opacity(viewModel.isShuffling ? 1 : 0)
                }
                .frame(width: 28, height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(HoverHaloButtonStyle(pressedScale: 0.90))
            .disabled(!viewModel.supportsPlaybackModes)
            .help(viewModel.isShuffling ? "关闭随机播放" : "开启随机播放")
            .accessibilityLabel("随机播放")

            Button(action: viewModel.previousTrack) {
                Image(systemName: "backward.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.90))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HoverHaloButtonStyle(pressedScale: 0.90))
            .help("上一首")

            Button(action: viewModel.playPause) {
                ZStack {
                    Circle()
                        .fill(.white)
                        .frame(width: 44, height: 44)
                        .shadow(color: .black.opacity(0.24), radius: 8, y: 3)
                    Image(systemName: viewModel.playbackStatus == .playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.black)
                        .offset(x: viewModel.playbackStatus == .playing ? 0 : 1)
                }
            }
            .buttonStyle(PressScaleButtonStyle(pressedScale: 0.90))
            .help("播放 / 暂停")

            Button(action: viewModel.nextTrack) {
                Image(systemName: "forward.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.90))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HoverHaloButtonStyle(pressedScale: 0.90))
            .help("下一首")

            Button(action: viewModel.cycleRepeat) {
                VStack(spacing: 2) {
                    Image(systemName: viewModel.repeatMode == .one ? "repeat.1" : "repeat")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(viewModel.repeatMode != .off ? accentColor : .white.opacity(viewModel.supportsPlaybackModes ? 0.56 : 0.25))
                    Circle()
                        .fill(accentColor)
                        .frame(width: 3.5, height: 3.5)
                        .opacity(viewModel.repeatMode != .off ? 1 : 0)
                }
                .frame(width: 28, height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(HoverHaloButtonStyle(pressedScale: 0.90))
            .disabled(!viewModel.supportsPlaybackModes)
            .help(repeatHelpText)
            .accessibilityLabel("循环播放")
        }
        .buttonRepeatBehavior(.disabled)
        .frame(height: 44)
    }

    private var repeatHelpText: String {
        switch viewModel.repeatMode {
        case .off: return "开启循环播放"
        case .all: return "列表循环（点击切换）"
        case .one: return "单曲循环（点击关闭）"
        }
    }
}

private final class ScrollWheelDetectorView: NSView {
    var onScrollWheel: (() -> Void)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cleanup()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let win = self.window, event.window === win else { return event }
            let localPt = self.convert(event.locationInWindow, from: nil)
            if self.bounds.contains(localPt) {
                self.onScrollWheel?()
            }
            return event
        }
    }

    override func removeFromSuperview() {
        cleanup()
        super.removeFromSuperview()
    }

    private func cleanup() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}

private struct ScrollWheelObserver: NSViewRepresentable {
    let onScroll: () -> Void

    func makeNSView(context: Context) -> ScrollWheelDetectorView {
        let view = ScrollWheelDetectorView()
        view.onScrollWheel = onScroll
        return view
    }

    func updateNSView(_ nsView: ScrollWheelDetectorView, context: Context) {
        nsView.onScrollWheel = onScroll
    }
}

/// Soft-edge masked lyrics list with 2Hz refresh when open & playing, hover source label, hover offset stepper, and manual scroll recovery pill.
private struct PopoverFadingLyricsList: View {
    @ObservedObject var viewModel: LyricsViewModel
    @ObservedObject var popoverState: PopoverVisibilityState
    let config: ThemeConfig
    let onDismiss: () -> Void

    @State private var isHoveringLyrics = false
    @State private var hoveredLineID: String?
    @State private var manualScrollActive = false
    @State private var manualScrollTimer: Task<Void, Never>?

    private var shouldTick: Bool {
        popoverState.isOpen && viewModel.playbackStatus == .playing
    }

    private func share(index: Int) {
        onDismiss()
        LyricShareCardExporter.present(viewModel: viewModel, index: index)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.5, paused: !shouldTick)) { _ in
            let now = CACurrentMediaTime()
            let doc = viewModel.displayLyrics
            let lines = doc?.lines ?? []
            let isSynced = doc?.isSynced ?? true
            let activeIdx = isSynced ? viewModel.timeline.displayLineIndex(in: lines, at: now) : nil
            let activeLine = activeIdx.map { lines[$0] }
            let followLineID = manualScrollActive ? nil : activeLine?.id
            let sourceText = doc?.source.shortLabel ?? ""

            ZStack {
                if lines.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: viewModel.isLoadingLyrics ? "waveform" : "text.quote")
                            .font(.system(size: 22, weight: .light))
                            .foregroundStyle(.white.opacity(0.35))
                        Text(viewModel.isLoadingLyrics ? "正在搜索歌词…" : "未找到同步歌词")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.50))
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                ForEach(Array(lines.enumerated()), id: \.element.id) { idx, line in
                                    let isCurrent = isSynced && (idx == activeIdx)
                                    let isLooped = viewModel.loopingLine?.id == line.id
                                    let hovered = hoveredLineID == line.id
                                    let shareable = PlaybackTimeline.hasLyricText(line.text)
                                    let isSaved = shareable && viewModel.isQuoteSaved(line: line)
                                    HStack(alignment: .top, spacing: 8) {
                                        if isLooped {
                                            Image(systemName: "repeat.1")
                                                .font(.system(size: 11, weight: .bold))
                                                .foregroundStyle(.orange)
                                                .padding(.top, 3)
                                        } else if isCurrent {
                                            Capsule()
                                                .fill(viewModel.artworkManager.palette.accent.color)
                                                .frame(width: 2.5)
                                                .padding(.vertical, 2)
                                                .shadow(color: viewModel.artworkManager.palette.accent.color.opacity(0.65), radius: 4)
                                                .transition(.opacity.combined(with: .scale(scale: 0.7)))
                                        }
                                        Button {
                                            guard isSynced else { return }
                                            resumeAutoFollow()
                                            viewModel.seek(to: max(0, line.startTime - viewModel.currentOffset))
                                        } label: {
                                            VStack(alignment: .leading, spacing: 2.5) {
                                                Text(line.text)
                                                    .font(.system(size: isCurrent ? 15.5 : 13.5, weight: isCurrent ? .semibold : .medium))
                                                    .foregroundStyle(isCurrent ? .white : .white.opacity(hovered || !isSynced ? 0.78 : 0.42))
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                                    .fixedSize(horizontal: false, vertical: true)
                                                if config.showRomanization == true, let romanization = line.romanization, !romanization.isEmpty {
                                                    Text(romanization)
                                                        .font(.system(size: isCurrent ? 12 : 11.5))
                                                        .foregroundStyle(.white.opacity(isCurrent ? 0.84 : 0.40))
                                                        .frame(maxWidth: .infinity, alignment: .leading)
                                                        .fixedSize(horizontal: false, vertical: true)
                                                }
                                                if config.showTranslation, let trans = line.translation, !trans.isEmpty {
                                                    Text(trans)
                                                        .font(.system(size: isCurrent ? 12 : 11.5))
                                                        .foregroundStyle(isCurrent ? .white.opacity(0.78) : .white.opacity(0.32))
                                                        .frame(maxWidth: .infinity, alignment: .leading)
                                                        .fixedSize(horizontal: false, vertical: true)
                                                }
                                            }
                                            .blur(radius: LyricDepthTreatment.radius(0.55, intensity: config.animationIntensity,
                                                                                     focused: isCurrent || hovered || !isSynced))
                                            .animation(LL.fade, value: hovered)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        if shareable {
                                            HStack(spacing: 1) {
                                                Button {
                                                    _ = viewModel.copyLyricLine(line, includeAttribution: false)
                                                } label: {
                                                    Image(systemName: "doc.on.doc")
                                                        .font(.system(size: 11))
                                                        .foregroundStyle(.white.opacity(0.74))
                                                        .frame(width: 21, height: 21)
                                                        .contentShape(Rectangle())
                                                }
                                                .buttonStyle(HoverHaloButtonStyle())
                                                .help("复制这句歌词")
                                                .accessibilityLabel("复制这句歌词")

                                                Button {
                                                    _ = viewModel.saveQuote(line: line)
                                                } label: {
                                                    Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                                                        .font(.system(size: 11))
                                                        .foregroundStyle(isSaved ? .orange : .white.opacity(0.74))
                                                        .frame(width: 21, height: 21)
                                                        .contentShape(Rectangle())
                                                }
                                                .buttonStyle(HoverHaloButtonStyle())
                                                .help(isSaved ? "已收藏到金句本" : "收藏到金句本")
                                                .accessibilityLabel("收藏到金句本")

                                                Button { share(index: idx) } label: {
                                                    Image(systemName: "square.and.arrow.up")
                                                        .font(.system(size: 11))
                                                        .foregroundStyle(.white.opacity(0.74))
                                                        .frame(width: 21, height: 21)
                                                        .contentShape(Rectangle())
                                                }
                                                .buttonStyle(HoverHaloButtonStyle())
                                                .help("生成歌词海报")
                                                .accessibilityLabel("生成歌词海报")
                                            }
                                            .opacity(hovered ? 1 : 0)
                                            .allowsHitTesting(hovered)
                                            .accessibilityHidden(!hovered)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, isCurrent ? 7 : 4)
                                    .background {
                                        if isLooped {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(Color.orange.opacity(0.14))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                        .strokeBorder(Color.orange.opacity(0.38), lineWidth: LL.hairline)
                                                )
                                        } else if isCurrent {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(.white.opacity(0.09))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                        .strokeBorder(.white.opacity(0.13), lineWidth: LL.hairline)
                                                )
                                        } else if hovered && isSynced {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(.white.opacity(0.055))
                                        }
                                    }
                                    .animation(LL.fade, value: hovered)
                                    .animation(LL.ui, value: isCurrent)
                                    .contextMenu {
                                        if shareable {
                                            Button("复制这句歌词") {
                                                _ = viewModel.copyLyricLine(line, includeAttribution: false)
                                            }
                                            Button("复制（附歌名与歌手）") {
                                                _ = viewModel.copyLyricLine(line, includeAttribution: true)
                                            }
                                            if isSynced {
                                                Divider()
                                                Button(isLooped ? "退出单句循环" : "单句循环这一句") {
                                                    viewModel.toggleLoop(line: line)
                                                }
                                            }
                                            Divider()
                                            Button(isSaved ? "已收藏到金句本" : "收藏到金句本") {
                                                _ = viewModel.saveQuote(line: line)
                                            }
                                            Button("生成歌词海报") { share(index: idx) }
                                        }
                                    }
                                    .onHover { inside in
                                        if inside { hoveredLineID = line.id }
                                        else if hoveredLineID == line.id { hoveredLineID = nil }
                                    }
                                    .id(line.id)
                                }
                            }
                            .padding(.horizontal, LL.Space.m - 2)
                            .padding(.vertical, 28)
                        }
                        .background(ScrollWheelObserver { triggerManualScrollPause() })
                        .mask {
                            GeometryReader { geometry in
                                let fade = min(0.35, 30 / max(1, geometry.size.height))
                                LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .black, location: fade),
                                    .init(color: .black, location: 1 - fade),
                                    .init(color: .clear, location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                                )
                            }
                        }
                        .onChange(of: followLineID, initial: true) { previousID, lineID in
                            guard let lineID else { return }
                            withAnimation(previousID == lineID ? nil : .easeInOut(duration: 0.30)) {
                                proxy.scrollTo(lineID, anchor: .center)
                            }
                        }
                        .padding(.bottom, viewModel.loopingLine == nil ? 0 : 24 + LL.Space.s)
                        .overlay(alignment: .bottomLeading) {
                            if viewModel.loopingLine != nil {
                                Button {
                                    viewModel.clearLoop()
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "repeat.1")
                                            .font(.system(size: 10, weight: .bold))
                                        Text("单句循环 · 退出")
                                            .font(.system(size: 11, weight: .medium))
                                    }
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 10)
                                    .frame(height: 24)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .overlay(Capsule().strokeBorder(Color.orange.opacity(0.45), lineWidth: LL.hairline))
                                }
                                .buttonStyle(.plain)
                                .padding(.leading, LL.Space.m)
                                .padding(.bottom, LL.Space.s)
                                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                            }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            VStack(alignment: .trailing, spacing: 6) {
                                if manualScrollActive, activeLine != nil {
                                    Button("回到当前", action: resumeAutoFollow)
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.92))
                                        .padding(.horizontal, 10)
                                        .frame(height: 24)
                                        .background(.ultraThinMaterial, in: Capsule())
                                        .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: LL.hairline))
                                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                                }

                                if isHoveringLyrics && isSynced {
                                    miniOffsetStepper
                                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                                }
                            }
                            .padding(.trailing, LL.Space.m)
                            .padding(.bottom, LL.Space.s)
                        }
                    }
                }

                // Top-right subtle source label shown only on hover
                if isHoveringLyrics && !sourceText.isEmpty {
                    VStack {
                        HStack {
                            Spacer()
                            Text(sourceText)
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.40))
                                .padding(.trailing, LL.Space.l)
                                .padding(.top, LL.Space.xs)
                        }
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onHover { hovering in
                withAnimation(LL.fade) {
                    isHoveringLyrics = hovering
                }
            }
            .onDisappear {
                manualScrollTimer?.cancel()
                manualScrollTimer = nil
            }
        }
    }

    private var miniOffsetStepper: some View {
        HStack(spacing: 2) {
            Button {
                viewModel.adjustOffset(by: -0.1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 18, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("歌词延后 0.1 秒")

            Button {
                viewModel.resetOffset()
            } label: {
                Text(String(format: "%+.1f 秒", viewModel.currentOffset))
                    .font(LL.Typography.digits)
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(minWidth: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击归零 · 正值提前，负值延后")

            Button {
                viewModel.adjustOffset(by: 0.1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 18, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("歌词提前 0.1 秒")
        }
        .padding(.horizontal, 4)
        .frame(height: 24)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: LL.hairline))
    }

    private func triggerManualScrollPause() {
        if !manualScrollActive {
            withAnimation(LL.fade) { manualScrollActive = true }
        }
        manualScrollTimer?.cancel()
        manualScrollTimer = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !Task.isCancelled else { return }
            manualScrollTimer = nil
            withAnimation(LL.fade) { manualScrollActive = false }
        }
    }

    private func resumeAutoFollow() {
        manualScrollTimer?.cancel()
        manualScrollTimer = nil
        withAnimation(LL.fade) { manualScrollActive = false }
    }
}

/// Single-row 36pt bottom icon toolbar: 3 display modes + lock + spacer + theme preset menu + settings.
private struct PopoverToolbar: View {
    @ObservedObject var viewModel: LyricsViewModel
    let onDismiss: () -> Void

    private var config: ThemeConfig { viewModel.themeStore.config }

    var body: some View {
        VStack(spacing: 0) {
            if config.showFloatingWindow, let message = viewModel.floatingLyricsStatusMessage {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.74))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, LL.Space.l)
                    .padding(.vertical, 5)
            }

            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: LL.hairline)

            HStack(spacing: 4) {
                HStack(spacing: 2) {
                    toolbarToggle(
                        icon: "rectangle.bottomthird.inset.filled",
                        isOn: config.showFloatingWindow,
                        help: config.showFloatingWindow ? "隐藏桌面歌词" : "显示桌面歌词",
                        title: "桌面歌词"
                    ) {
                        viewModel.themeStore.config.showFloatingWindow.toggle()
                    }

                    toolbarToggle(
                        icon: "menubar.rectangle",
                        isOn: config.showMenuBarLyrics,
                        help: config.showMenuBarLyrics ? "隐藏菜单栏歌词" : "显示菜单栏歌词"
                    ) {
                        viewModel.themeStore.config.showMenuBarLyrics.toggle()
                    }

                    toolbarToggle(
                        icon: "rectangle.topthird.inset.filled",
                        isOn: config.showNotchPill,
                        help: config.showNotchPill ? "隐藏刘海歌词岛" : "显示刘海歌词岛"
                    ) {
                        viewModel.themeStore.config.showNotchPill.toggle()
                    }
                }
                .padding(2)
                .background(.white.opacity(0.08), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))

                toolbarToggle(
                    icon: config.floatingClickThrough ? "lock.fill" : "lock.open",
                    isOn: config.floatingClickThrough,
                    help: config.floatingClickThrough ? "关闭点击穿透" : "开启点击穿透"
                ) {
                    viewModel.themeStore.config.floatingClickThrough.toggle()
                }

                Spacer(minLength: 4)

                Button {
                    onDismiss()
                    viewModel.onToggleImmersiveMode?()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.70))
                        .frame(width: 26, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoverHaloButtonStyle())
                .help("全屏沉浸歌词（⌃⌥F）")
                .accessibilityLabel("全屏沉浸歌词")

                audioOutputMenuButton

                themeMenuButton

                Button {
                    onDismiss()
                    viewModel.onOpenSettings?()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.70))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoverHaloButtonStyle())
                .help("打开设置")
                .accessibilityLabel("打开设置")
            }
            .padding(.horizontal, LL.Space.l)
            .frame(height: 36)
            .background(.ultraThinMaterial.opacity(0.20))
        }
    }

    private func toolbarToggle(icon: String, isOn: Bool, help: String, title: String? = nil, action: @escaping () -> Void) -> some View {
        let accent = viewModel.artworkManager.palette.primary.color
        return Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: isOn ? .semibold : .medium))
                if let title {
                    Text(title)
                        .font(.system(size: 11, weight: isOn ? .semibold : .medium))
                        .fixedSize()
                }
            }
            .padding(.horizontal, title == nil ? 0 : 8)
            .foregroundStyle(isOn ? .white : .white.opacity(0.52))
            .frame(minWidth: 28, minHeight: 26)
            .background {
                if isOn {
                    Capsule()
                        .fill(accent.opacity(0.34))
                        .overlay(Capsule().fill(.white.opacity(0.12)))
                        .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverHaloButtonStyle())
        .animation(LL.fade, value: isOn)
        .help(help)
        .accessibilityLabel(help)
    }

    private var audioOutputMenuButton: some View {
        let audio = viewModel.audioDeviceManager
        return Menu {
            if audio.supportsVolumeControl || audio.supportsMuteControl {
                Section("系统音量 · \(audio.volumeLabel)") {
                    Button("调高音量 (+10%)") { audio.adjustVolume(by: 0.10) }.disabled(!audio.supportsVolumeControl)
                    Button("调低音量 (-10%)") { audio.adjustVolume(by: -0.10) }.disabled(!audio.supportsVolumeControl)
                    Button(audio.isMuted ? "取消静音" : "静音") { audio.toggleMute() }.disabled(!audio.supportsMuteControl)
                }
            }
            if !audio.outputDevices.isEmpty {
                Section("音频输出设备") {
                    ForEach(audio.outputDevices) { device in
                        Button {
                            audio.selectOutputDevice(device.id)
                        } label: {
                            Label(
                                device.isDefault ? "\(device.name) ✓" : device.name,
                                systemImage: device.symbolName
                            )
                        }
                    }
                }
            }
            Divider()
            Button("刷新音频设备") { audio.refresh() }
        } label: {
            Image(systemName: audio.activeOutputDevice?.symbolName ?? audio.volumeSymbolName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(audio.isMuted ? .orange : .white.opacity(0.72))
                .frame(width: 28, height: 28)
                .modifier(HoverHalo())
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 28, height: 28)
        .help("调节音量与切换音频输出设备")
        .accessibilityLabel("音频输出设备与音量")
    }

    private var themeMenuButton: some View {
        Menu {
            ForEach(ThemePresetID.allCases) { preset in
                let isSelected = config.presetID == preset
                Button {
                    viewModel.themeStore.applyPreset(preset)
                } label: {
                    HStack {
                        Image(nsImage: Self.swatchDotImage(for: preset))
                        Text(isSelected ? "\(preset.displayName) ✓" : preset.displayName)
                    }
                }
            }
        } label: {
            Image(systemName: "paintpalette")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.70))
                .frame(width: 28, height: 28)
                .modifier(HoverHalo())
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("切换主题")
        .accessibilityLabel("切换主题")
    }

    private static func swatchDotImage(for preset: ThemePresetID) -> NSImage {
        let size = NSSize(width: 12, height: 12)
        let img = NSImage(size: size)
        img.lockFocus()
        let rect = NSRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(ovalIn: rect)
        preset.previewSwatchColors[1].nsColor.setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.35).setStroke()
        path.lineWidth = 0.75
        path.stroke()
        img.unlockFocus()
        img.isTemplate = false
        return img
    }
}
