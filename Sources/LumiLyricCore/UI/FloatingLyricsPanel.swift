import AppKit
import Combine
import QuartzCore
import SwiftUI

enum FloatingDragPolicy {
    static func shouldBeginDrag(
        allowsDrag: Bool,
        hasDragHandler: Bool,
        excludedByHitTest: Bool
    ) -> Bool {
        allowsDrag && hasDragHandler && !excludedByHitTest
    }
}

/// Dedicated non-draggable panel for the hover micro-control pill so button clicks never turn into window drags.
private final class HoverPillPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FloatingHostingView: NSHostingView<FloatingLyricsContainerView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class FloatingNSPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var allowsWindowDrag: Bool = false
    /// Return `true` if a click at `windowPoint` targets an excluded area and should NOT drag.
    var shouldExcludeFromDrag: ((NSPoint, NSSize) -> Bool)?
    /// Clamps a proposed panel frame strictly inside the target screen's `visibleFrame`.
    var clampProposedOrigin: ((NSPoint, NSSize) -> NSPoint)?
    /// Called once when a real drag begins.
    var onDragStarted: (() -> Void)?
    /// Called once on `leftMouseUp` after a real drag occurred.
    var onDragFinished: ((NSPoint, CGFloat) -> Void)?

    private var dragAnchorScreenPoint: NSPoint?
    private var dragAnchorOrigin: NSPoint?
    private var didMoveDuringDrag: Bool = false

    var isDragging: Bool { dragAnchorScreenPoint != nil }

    override func sendEvent(_ event: NSEvent) {
        if ignoresMouseEvents {
            super.sendEvent(event)
            return
        }

        let hasDragHandler = (onDragFinished != nil || clampProposedOrigin != nil)

        switch event.type {
        case .leftMouseDown:
            let localPt = event.locationInWindow
            let excluded = shouldExcludeFromDrag?(localPt, frame.size) == true
            if FloatingDragPolicy.shouldBeginDrag(
                allowsDrag: allowsWindowDrag,
                hasDragHandler: hasDragHandler,
                excludedByHitTest: excluded
            ) {
                dragAnchorScreenPoint = convertPoint(toScreen: localPt)
                dragAnchorOrigin = frame.origin
                didMoveDuringDrag = false
            } else {
                dragAnchorScreenPoint = nil
                dragAnchorOrigin = nil
                didMoveDuringDrag = false
            }
            super.sendEvent(event)

        case .leftMouseDragged:
            if allowsWindowDrag,
               let anchorScreen = dragAnchorScreenPoint,
               let anchorOrigin = dragAnchorOrigin {
                let currentScreen = convertPoint(toScreen: event.locationInWindow)
                let dx = currentScreen.x - anchorScreen.x
                let dy = currentScreen.y - anchorScreen.y
                if didMoveDuringDrag || hypot(dx, dy) >= 3.0 {
                    if !didMoveDuringDrag {
                        didMoveDuringDrag = true
                        onDragStarted?()
                    }
                    let proposed = NSPoint(x: anchorOrigin.x + dx, y: anchorOrigin.y + dy)
                    let clamped = clampProposedOrigin?(proposed, frame.size) ?? proposed
                    setFrameOrigin(clamped)
                }
                // Consume drag events so SwiftUI never fights manual window positioning
                return
            }
            super.sendEvent(event)

        case .leftMouseUp:
            let moved = didMoveDuringDrag
            dragAnchorScreenPoint = nil
            dragAnchorOrigin = nil
            didMoveDuringDrag = false
            if moved, let onDragFinished {
                onDragFinished(frame.origin, frame.width)
                return
            }
            super.sendEvent(event)

        default:
            super.sendEvent(event)
        }
    }
}

@MainActor
public final class HoverBridge: ObservableObject {
    @Published public var isHovered = false
    @Published public var isVisible = false
    @Published var isDimmed = false
    @Published public var sampledBackdropIsLight: Bool? = nil
    public init() {}
}

enum FloatingPlacement {
    static func clamp(_ frame: CGRect, to visible: CGRect) -> CGRect {
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        return CGRect(
            x: min(max(frame.minX, visible.minX), visible.maxX - width),
            y: min(max(frame.minY, visible.minY), visible.maxY - height),
            width: width, height: height
        )
    }

    static func anchored(_ anchor: FloatingAnchor, size: CGSize, in visible: CGRect) -> CGRect {
        let x: CGFloat
        switch anchor {
        case .bottomLeading, .topLeading: x = visible.minX + 20
        case .bottomTrailing, .topTrailing: x = visible.maxX - 20 - size.width
        default: x = visible.midX - size.width / 2
        }
        let top = [.topCenter, .topLeading, .topTrailing].contains(anchor)
        let y = top ? visible.maxY - 14 - size.height : visible.minY + 14
        return clamp(CGRect(origin: CGPoint(x: x, y: y), size: size), to: visible)
    }

    static func snap(_ frame: CGRect, in visible: CGRect) -> FloatingAnchor? {
        var nearest: FloatingAnchor?
        var bestDistance: CGFloat = 18
        for anchor in FloatingAnchor.allCases where anchor != .custom {
            let target = anchored(anchor, size: frame.size, in: visible)
            let distance = hypot(target.minX - frame.minX, target.minY - frame.minY)
            if distance <= bestDistance {
                nearest = anchor
                bestDistance = distance
            }
        }
        return nearest
    }

    static func relative(_ frame: CGRect, in visible: CGRect) -> CGPoint {
        CGPoint(x: (frame.minX - visible.minX) / max(1, visible.width - frame.width),
                y: (frame.minY - visible.minY) / max(1, visible.height - frame.height))
    }

    static func restored(_ origin: CGPoint, size: CGSize, in visible: CGRect) -> CGRect {
        clamp(CGRect(x: visible.minX + origin.x * (visible.width - size.width),
                     y: visible.minY + origin.y * (visible.height - size.height),
                     width: size.width, height: size.height), to: visible)
    }

    static func avoiding(_ obstacles: [CGRect], from preferred: CGRect, in visible: CGRect) -> CGRect? {
        guard obstacles.contains(where: { preferred.intersects($0) }) else { return preferred }
        let gap: CGFloat = 12
        let xPositions = [preferred.minX] + obstacles.flatMap { [$0.minX - preferred.width - gap, $0.maxX + gap] }
        let yPositions = [preferred.minY] + obstacles.flatMap { [$0.minY - preferred.height - gap, $0.maxY + gap] }
        let candidates = xPositions.flatMap { x in
            yPositions.map { y in
                clamp(CGRect(origin: CGPoint(x: x, y: y), size: preferred.size), to: visible)
            }
        }
        return candidates
            .filter { frame in !obstacles.contains(where: { frame.intersects($0) }) }
            .min {
                hypot($0.minX - preferred.minX, $0.minY - preferred.minY)
                    < hypot($1.minX - preferred.minX, $1.minY - preferred.minY)
            }
    }
}

@MainActor
public final class FloatingLyricsController: NSObject {
    private let viewModel: LyricsViewModel
    private let state = HoverBridge()
    private let pointer = LyricPointerMonitor()
    private let panel: FloatingNSPanel
    private let pill: HoverPillPanel
    private let pillHostingView: NSHostingView<FloatingControls>
    private var cancellables = Set<AnyCancellable>()
    private var content = CGRect.zero
    private var hoverState = PointerPollingState(dwellDuration: 0.25, lingerDuration: 0.60)
    private var pillAttached = false
    private var pillMeasurement: (content: FloatingControls.WidthContent, width: CGFloat)?
    private var pillHideGeneration: UInt64 = 0
    private var fallbackExpiry: Task<Void, Never>?
    private var fullScreenTask: Task<Void, Never>?
    private var expiredTrackID: String?
    private var fallbackTrackID: String?
    private var fallbackLoading = false
    private var visibleFrame = CGRect.zero
    private var isFullScreen = false
    private var snapping = false
    private var wasFloatingEnabled: Bool

    public init(viewModel: LyricsViewModel) {
        self.viewModel = viewModel
        wasFloatingEnabled = viewModel.themeStore.config.showFloatingWindow
        panel = Self.makeLyricsPanel()
        pill = Self.makePillPanel()
        pillHostingView = NSHostingView(rootView: FloatingControls(viewModel: viewModel))
        super.init()

        let lyrics = FloatingHostingView(rootView: FloatingLyricsContainerView(viewModel: viewModel, hoverBridge: state) {
            [weak self] rect in
            self?.content = rect
            self?.updatePointer()
        })
        lyrics.sizingOptions = []
        panel.contentView = lyrics

        pillHostingView.sizingOptions = []
        pill.contentView = pillHostingView
        pill.hasShadow = true
        pill.alphaValue = 0

        panel.allowsWindowDrag = true
        panel.shouldExcludeFromDrag = { [weak self] point, size in
            guard let self else { return true }
            let hit = self.content.isEmpty ? CGRect(origin: .zero, size: size) : self.content
            return !hit.insetBy(dx: -8, dy: -6).contains(point)
        }
        panel.clampProposedOrigin = { origin, size in
            Self.clampFrame(CGRect(origin: origin, size: size)).origin
        }
        panel.onDragStarted = { [weak self] in
            guard let self else { return }
            self.hoverState.reset()
            self.state.isHovered = false
            self.hidePill(immediately: true)
            self.pointer.setPollingActive(false)
        }
        panel.onDragFinished = { [weak self] _, _ in self?.saveDrag() }

        viewModel.themeStore.$config.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.applyPanelAttributes()
        }.store(in: &cancellables)
        viewModel.backdropSampler.$isLightBackdrop.receive(on: RunLoop.main).sink { [weak self] isLight in
            guard let self else { return }
            let next: Bool? = self.viewModel.backdropSampler.isSampling ? isLight : nil
            if self.state.sampledBackdropIsLight != next {
                self.state.sampledBackdropIsLight = next
            }
        }.store(in: &cancellables)
        viewModel.backdropSampler.$hasPermission.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.syncBackdropSampling()
        }.store(in: &cancellables)
        viewModel.$currentTrack.map { $0?.id }.removeDuplicates().sink { [weak self] _ in
            self?.scheduleSync()
        }.store(in: &cancellables)
        viewModel.$lyricDocument.sink { [weak self] _ in self?.scheduleSync() }.store(in: &cancellables)
        viewModel.$isLoadingLyrics.sink { [weak self] _ in self?.scheduleSync() }.store(in: &cancellables)
        viewModel.$playbackStatus.sink { [weak self] _ in self?.scheduleSync() }.store(in: &cancellables)
        viewModel.controlPanelGeometryDidChange
            .sink { [weak self] in self?.applyPanelAttributes() }
            .store(in: &cancellables)
        viewModel.$compactNotchLyricFrame.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyPanelAttributes() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSWindow.didMoveNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didResizeNotification))
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification))
            .sink { [weak self] notification in
                guard let self, let window = notification.object as? NSWindow,
                      window === self.viewModel.controlPanelWindow else { return }
                self.applyPanelAttributes()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                self?.refreshFullScreenState()
                self?.scheduleSync()
            }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.viewModel.backdropSampler.refreshPermissionStatus()
                self?.syncBackdropSampling()
            }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didHideNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification))
            .sink { [weak self] _ in self?.applyPanelAttributes() }
            .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .merge(with: NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification))
            .sink { [weak self] _ in
                self?.refreshFullScreenState()
                self?.applyPanelAttributes()
            }.store(in: &cancellables)
        viewModel.$frontmostAppBundleID
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyPanelAttributes() }
            .store(in: &cancellables)
        viewModel.$isImmersiveModeActive
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyPanelAttributes() }
            .store(in: &cancellables)

        refreshFullScreenState()
        applyPanelAttributes()
    }

    private static func makeLyricsPanel() -> FloatingNSPanel {
        let window = FloatingNSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
        window.title = "LumiLyric 桌面歌词"
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return window
    }

    private static func makePillPanel() -> HoverPillPanel {
        let window = HoverPillPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return window
    }

    private func refreshFullScreenState() {
        fullScreenTask?.cancel()
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let targetDisplayBounds: CGRect? = configuredScreen.flatMap { Self.displayID(for: $0) }.map { CGDisplayBounds($0) }
        guard let pid, let targetDisplayBounds else {
            if isFullScreen {
                isFullScreen = false
                applyPanelAttributes()
            }
            return
        }
        fullScreenTask = Task.detached(priority: .utility) { [weak self] in
            let fullScreen = Self.checkFullScreenOnDisplay(pid: pid, displayBounds: targetDisplayBounds)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.isFullScreen != fullScreen else { return }
                self.isFullScreen = fullScreen
                self.applyPanelAttributes()
            }
        }
    }

    nonisolated private static func checkFullScreenOnDisplay(pid: pid_t, displayBounds: CGRect) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return false }
        return list.contains { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            return abs(frame.minX - displayBounds.minX) < 2 &&
                abs(frame.minY - displayBounds.minY) < 2 &&
                abs(frame.width - displayBounds.width) < 2 &&
                abs(frame.height - displayBounds.height) < 2
        }
    }

    private func scheduleSync() {
        Task { @MainActor [weak self] in self?.applyPanelAttributes() }
    }

    public func shutdown() {
        fallbackExpiry?.cancel()
        fullScreenTask?.cancel()
        viewModel.backdropSampler.stop()
        hoverState.reset()
        pointer.stop()
        state.isVisible = false
        state.isHovered = false
        state.sampledBackdropIsLight = nil
        hidePill(immediately: true)
        panel.orderOut(nil)
    }

    private func syncBackdropSampling() {
        let config = viewModel.themeStore.config
        let shouldSample = state.isVisible
            && panel.isVisible
            && viewModel.playbackStatus == .playing
            && config.wantsAutoContrastSampling
            && viewModel.backdropSampler.hasPermission
        if shouldSample {
            viewModel.backdropSampler.start(
                windowNumberProvider: { [weak self] in self?.panel.windowNumber ?? 0 },
                screenRectProvider: { [weak self] in
                    guard let self, self.panel.isVisible else { return nil }
                    let localRect = self.content.isEmpty ? CGRect(origin: .zero, size: self.panel.frame.size) : self.content
                    return self.panel.convertToScreen(localRect)
                }
            )
            let sampled = viewModel.backdropSampler.isLightBackdrop
            if state.sampledBackdropIsLight != sampled {
                state.sampledBackdropIsLight = sampled
            }
        } else {
            if viewModel.backdropSampler.isSampling {
                viewModel.backdropSampler.stop()
            }
            if state.sampledBackdropIsLight != nil {
                state.sampledBackdropIsLight = nil
            }
        }
    }

    public func applyPanelAttributes() {
        let config = viewModel.themeStore.config
        let justEnabled = config.showFloatingWindow && !wasFloatingEnabled
        wasFloatingEnabled = config.showFloatingWindow
        let track = viewModel.currentTrack
        let synced = viewModel.displayLyrics?.isSynced == true
        if synced || fallbackTrackID != track?.id || fallbackLoading != viewModel.isLoadingLyrics {
            fallbackExpiry?.cancel()
            fallbackExpiry = nil
            expiredTrackID = nil
            fallbackTrackID = track?.id
            fallbackLoading = viewModel.isLoadingLyrics
        }
        if let track, !synced, expiredTrackID != track.id, fallbackExpiry == nil {
            let delay: Duration = viewModel.isLoadingLyrics ? .milliseconds(2500) : .seconds(5)
            fallbackExpiry = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: delay) } catch { return }
                self?.expiredTrackID = track.id
                self?.fallbackExpiry = nil
                self?.applyPanelAttributes()
            }
        }

        guard !NSApp.isHidden, config.showFloatingWindow else {
            hideLyrics()
            return
        }
        guard !viewModel.isImmersiveModeActive else {
            hideLyrics(message: "已进入沉浸模式，退出后恢复桌面歌词")
            return
        }
        guard !viewModel.isSuppressedByExcludedApp else {
            hideLyrics(message: "当前应用已开启自动避让")
            return
        }
        guard let track, viewModel.playbackStatus == .playing else {
            hideLyrics(message: "桌面歌词已开启，播放时自动显示")
            return
        }
        guard !(config.resolvedAutoHideInstrumental && viewModel.isCurrentTrackInstrumental) else {
            hideLyrics(message: "当前为纯音乐，已自动隐藏桌面歌词")
            return
        }
        guard synced || expiredTrackID != track.id else {
            hideLyrics(message: "桌面歌词已开启，找到逐行歌词后显示")
            return
        }
        guard !isFullScreen || config.showFloatingInFullScreen == true else {
            hideLyrics(message: "桌面歌词已开启，退出全屏后显示")
            return
        }

        if !panel.isDragging && !snapping && !positionPanel() {
            if justEnabled { viewModel.onCloseControls?() }
            guard positionPanel() else {
                hideLyrics(message: viewModel.controlPanelFrame == nil ? nil : "关闭主控面板后显示桌面歌词")
                return
            }
        }

        panel.level = config.floatingAlwaysOnTop ? .statusBar : .floating
        panel.hasShadow = config.resolvedFloatingStyle == .immersiveCard
        pill.level = panel.level
        updateStatusMessage(nil)
        if !panel.isVisible {
            panel.orderFrontRegardless()
            state.isVisible = true
            pointer.start { [weak self] in self?.updatePointer() }
        }
        syncBackdropSampling()
        updatePointer()
    }

    private func hideLyrics(message: String? = nil) {
        updateStatusMessage(message)
        state.isVisible = false
        state.isHovered = false
        state.isDimmed = false
        hoverState.reset()
        pointer.stop()
        hidePill(immediately: true)
        if panel.isVisible { panel.orderOut(nil) }
        syncBackdropSampling()
    }

    private func updateStatusMessage(_ message: String?) {
        if viewModel.floatingLyricsStatusMessage != message {
            viewModel.floatingLyricsStatusMessage = message
        }
    }

    private func positionPanel() -> Bool {
        let config = viewModel.themeStore.config
        guard let screen = configuredScreen else { return false }
        let visible = screen.visibleFrame
        visibleFrame = visible
        let width: CGFloat
        switch config.resolvedFloatingStyle {
        case .vinylMini: width = VinylPlaybackPolicy.width(config.vinylWidth ?? 500)
        case .immersiveCard: width = min(max(config.floatingWidth, 440), 760)
        case .subtitle, .glassStrip:
            width = min(min(max(config.subtitleMaxWidth ?? 760, 440), 1100), visible.width * 0.68)
        }
        let size = CGSize(width: min(width, visible.width), height: min(Self.targetHeight(for: config), visible.height))
        let preferred: CGRect
        if config.floatingAnchor == .custom, let relative = config.floatingRelativeOrigin {
            preferred = FloatingPlacement.restored(relative, size: size, in: visible)
        } else if config.floatingAnchor == nil, let x = config.floatingOriginX, let y = config.floatingOriginY {
            preferred = FloatingPlacement.clamp(CGRect(origin: CGPoint(x: x, y: y), size: size), to: visible)
        } else {
            preferred = FloatingPlacement.anchored(config.floatingAnchor ?? .bottomCenter, size: size, in: visible)
        }
        let obstacles = [viewModel.controlPanelFrame, viewModel.compactNotchLyricFrame].compactMap { $0 }
        guard let target = FloatingPlacement.avoiding(obstacles, from: preferred, in: visible) else {
            return false
        }
        if panel.frame != target { panel.setFrame(target, display: true) }
        return true
    }

    private var configuredScreen: NSScreen? {
        let config = viewModel.themeStore.config
        if let id = config.floatingScreenID, let screen = NSScreen.screens.first(where: { Self.displayID(for: $0) == id }) {
            return screen
        }
        if config.floatingAnchor == nil, let x = config.floatingOriginX, let y = config.floatingOriginY {
            return Self.preferredScreen(for: CGRect(x: x, y: y, width: 1, height: 1))
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private static func displayID(for screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func saveDrag() {
        guard let screen = Self.preferredScreen(for: panel.frame) else { return }
        let visible = screen.visibleFrame
        let anchor = FloatingPlacement.snap(panel.frame, in: visible)
        var config = viewModel.themeStore.config
        config.floatingAnchor = anchor ?? .custom
        config.floatingScreenID = Self.displayID(for: screen)
        config.floatingRelativeOrigin = anchor == nil ? FloatingPlacement.relative(panel.frame, in: visible) : nil
        if let anchor {
            let target = FloatingPlacement.anchored(anchor, size: panel.frame.size, in: visible)
            config.floatingOriginX = Double(target.minX)
            config.floatingOriginY = Double(target.minY)
            snapping = true
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(target, display: true)
            } completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.snapping = false
                    self?.applyPanelAttributes()
                }
            }
        } else {
            config.floatingOriginX = Double(panel.frame.minX)
            config.floatingOriginY = Double(panel.frame.minY)
        }
        viewModel.themeStore.config = config
    }

    private func updatePointer() {
        guard state.isVisible, !panel.isDragging, !snapping else { return }
        if let screen = configuredScreen, screen.visibleFrame != visibleFrame, !positionPanel() {
            scheduleSync()
            return
        }
        let config = viewModel.themeStore.config
        let point = NSEvent.mouseLocation
        let option = NSEvent.modifierFlags.contains(.option)
        let now = CACurrentMediaTime()
        let localRect = content.isEmpty ? CGRect(origin: .zero, size: panel.frame.size) : content
        let rect = panel.convertToScreen(localRect)
        guard !rect.isEmpty else {
            hoverState.reset()
            pointer.setPollingActive(false)
            return
        }
        let hitRect = rect.insetBy(dx: -8, dy: -6)
        let near = hitRect.contains(point)
        let eligible = !config.floatingClickThrough || option
        let revealControls = config.hoverRevealControls != false
        let avoidByDim = !eligible || (!revealControls && !option)
        let dimmed = avoidByDim && rect.insetBy(dx: -24, dy: -24).contains(point)
        if state.isDimmed != dimmed { state.isDimmed = dimmed }

        let overPill = state.isHovered && pill.frame.contains(point)
        let inBridge = state.isHovered && hitRect.union(pill.frame).contains(point)

        let active: Bool
        if revealControls || option {
            active = hoverState.step(
                now: now,
                eligible: eligible,
                nearTrigger: near,
                insideActiveRegion: near || overPill || inBridge,
                forceImmediate: option
            )
        } else {
            hoverState.reset()
            active = false
        }

        let overVinylDisc = config.resolvedFloatingStyle == .vinylMini
            && eligible
            && CGRect(x: rect.minX + 12, y: rect.midY - 36, width: 72, height: 72).contains(point)

        // The panel takes events over rendered content when active (allows dragging),
        // or immediately over the vinyl record so a direct click opens the music player without waiting for hover dwell.
        panel.ignoresMouseEvents = (!active && !overVinylDisc) || !hitRect.contains(point)

        let wantsPill = revealControls && active
        if wantsPill {
            positionPill(around: rect)
            showPill()
            pill.ignoresMouseEvents = !(overPill && CapsuleHitTest.contains(point, in: pill.frame))
        } else if state.isHovered || pillAttached {
            state.isHovered = false
            hidePill(immediately: false)
        }

        pointer.setPollingActive(hoverState.needsPolling)
    }

    private func positionPill(around rect: CGRect) {
        guard let screen = Self.preferredScreen(for: panel.frame) else { return }
        let visible = screen.visibleFrame
        let content = pillHostingView.rootView.widthContent
        if pillMeasurement?.content != content {
            pillMeasurement = (content, pillHostingView.fittingSize.width)
        }
        let measured = pillMeasurement?.width ?? 250
        let width = max(250, min(visible.width - 16, ceil(measured)))
        let above = rect.maxY + LL.gap
        let below = rect.minY - LL.gap - LL.pillHeight
        let preferBelow = [.topCenter, .topLeading, .topTrailing].contains(viewModel.themeStore.config.floatingAnchor)
        let y: CGFloat
        if preferBelow {
            y = below >= visible.minY ? below : above
        } else {
            y = above + LL.pillHeight <= visible.maxY ? above : below
        }
        let target = FloatingPlacement.clamp(
            CGRect(x: rect.midX - width / 2, y: y, width: width, height: LL.pillHeight), to: visible
        )
        if target != pill.frame { pill.setFrame(target, display: true) }
    }

    private func showPill() {
        pillHideGeneration &+= 1
        if !state.isHovered {
            state.isHovered = true
        }
        if !pillAttached {
            panel.addChildWindow(pill, ordered: .above)
            pillAttached = true
        }
        if !pill.isVisible {
            pill.orderFrontRegardless()
        }
        if pill.alphaValue < 0.99 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                pill.animator().alphaValue = 1
            }
        }
    }

    private func hidePill(immediately: Bool) {
        pillHideGeneration &+= 1
        let expectedGen = pillHideGeneration
        pill.ignoresMouseEvents = true
        if pillAttached {
            panel.removeChildWindow(pill)
            pillAttached = false
        }
        guard pill.isVisible || pill.alphaValue > 0 else { return }
        if immediately {
            pill.alphaValue = 0
            pill.orderOut(nil)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                pill.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.pillHideGeneration == expectedGen, !self.pillAttached else { return }
                    self.pill.orderOut(nil)
                }
            }
        }
    }

    public func resetPositionToDefault() {
        var config = viewModel.themeStore.config
        config.floatingAnchor = .bottomCenter
        config.floatingRelativeOrigin = nil
        config.floatingScreenID = nil
        config.floatingOriginX = nil
        config.floatingOriginY = nil
        viewModel.themeStore.config = config
    }

    public func panelFrame() -> NSRect { panel.frame }

    public static func fontLineHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    public static func targetHeight(for config: ThemeConfig) -> CGFloat {
        if config.resolvedFloatingStyle == .vinylMini {
            return VinylPlaybackPolicy.height(primaryFontSize: config.primaryFontSize)
        }
        let primarySize = min(max(config.primaryFontSize, 18), 40)
        let transSize = min(max(config.translationFontSize, 11), 24)
        let primaryH = fontLineHeight(config.makeNSFont(sizeOverride: primarySize))
        let transH = fontLineHeight(config.makeTranslationNSFont(sizeOverride: transSize))

        let romanizationHeight: CGFloat = config.showRomanization == true ? transH + 2 : 0

        if config.resolvedFloatingStyle == .immersiveCard {
            let showPrev = primarySize <= 28
            let surroundingH = fontLineHeight(NSFont.systemFont(ofSize: 15, weight: .medium))
            let spacing: CGFloat = showPrev ? 7 : 9
            let subH: CGFloat = (config.showTranslation ? (transH + 2) : 0) + romanizationHeight
            let needed = ceil((showPrev ? surroundingH + spacing : 0) + primaryH + subH + spacing + surroundingH + 24)
            let scaled = ceil(140 + max(0, primarySize - 24) * 1.875)
            return max(140, max(needed, min(170, scaled)))
        }

        let hasSecondLine = config.showTranslation || config.showNextLine == true
        let secondLineH: CGFloat = hasSecondLine ? (transH + 2) : 0
        // .padding(.vertical, 4) = 8pt + 8pt vertical breathing room (ensures zero bottom clipping at any font size)
        return max(48, ceil(primaryH + secondLineH + romanizationHeight + 16))
    }

    private static func preferredScreen(for frame: CGRect) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }
            ?? NSScreen.main ?? NSScreen.screens.first
    }

    public static func clampFrame(_ frame: NSRect, on screen: NSScreen? = nil) -> NSRect {
        guard let screen = screen ?? preferredScreen(for: frame) else { return frame }
        return FloatingPlacement.clamp(frame, to: screen.visibleFrame)
    }
}

private enum CapsuleHitTest {
    static func contains(_ point: CGPoint, in frame: CGRect) -> Bool {
        CGPath(roundedRect: frame, cornerWidth: frame.height / 2,
               cornerHeight: frame.height / 2, transform: nil).contains(point)
    }
}

private final class BoundsReporterView: NSView {
    var onWindowRect: ((CGRect) -> Void)?
    private var lastReported: CGRect = .zero
    private var pendingRect: CGRect?

    override func layout() {
        super.layout()
        report()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        report()
    }

    func report() {
        guard window != nil else { return }
        let rect = convert(bounds, to: nil)
        guard !rect.isEmpty, rect != lastReported else { return }
        lastReported = rect
        let shouldDispatch = (pendingRect == nil)
        pendingRect = rect
        if shouldDispatch {
            DispatchQueue.main.async { [weak self] in
                guard let self, let rect = self.pendingRect else { return }
                self.pendingRect = nil
                self.onWindowRect?(rect)
            }
        }
    }
}

private struct FloatingContentBoundsReporter: NSViewRepresentable {
    let onWindowRect: (CGRect) -> Void

    func makeNSView(context: Context) -> BoundsReporterView {
        let view = BoundsReporterView()
        view.onWindowRect = onWindowRect
        return view
    }

    func updateNSView(_ nsView: BoundsReporterView, context: Context) {
        nsView.onWindowRect = onWindowRect
        nsView.report()
    }
}

private struct SoftFocusTransitionModifier: ViewModifier {
    let blurRadius: CGFloat
    let yOffset: CGFloat
    let scale: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .blur(radius: blurRadius)
            .scaleEffect(scale)
            .offset(y: yOffset)
            .opacity(opacity)
    }
}

private extension AnyTransition {
    static func softFocusLine(enableBlur: Bool) -> AnyTransition {
        let insertion = AnyTransition.modifier(
            active: SoftFocusTransitionModifier(blurRadius: enableBlur ? 3.2 : 0, yOffset: 6, scale: 0.975, opacity: 0),
            identity: SoftFocusTransitionModifier(blurRadius: 0, yOffset: 0, scale: 1.0, opacity: 1)
        )
        let removal = AnyTransition.modifier(
            active: SoftFocusTransitionModifier(blurRadius: enableBlur ? 2.4 : 0, yOffset: -6, scale: 0.985, opacity: 0),
            identity: SoftFocusTransitionModifier(blurRadius: 0, yOffset: 0, scale: 1.0, opacity: 1)
        )
        return .asymmetric(insertion: insertion, removal: removal)
    }
}

public struct FloatingLyricsContainerView: View {
    @ObservedObject public var viewModel: LyricsViewModel
    @ObservedObject public var hoverBridge: HoverBridge
    var onBounds: (CGRect) -> Void = { _ in }

    private var baseConfig: ThemeConfig { viewModel.themeStore.config }
    private var palette: ArtworkPalette { viewModel.artworkManager.palette }
    private var resolvedInk: ResolvedLyricInk {
        baseConfig.resolvedInk(
            sampledBackdropIsLight: baseConfig.wantsAutoContrastSampling ? hoverBridge.sampledBackdropIsLight : nil
        )
    }
    private var config: ThemeConfig {
        baseConfig.applyingInk(resolvedInk, accent: palette.primary)
    }
    private var style: FloatingStyle { config.resolvedFloatingStyle }
    private var isPlaying: Bool { viewModel.playbackStatus == .playing }
    private var animatesRichly: Bool { hoverBridge.isVisible && isPlaying && config.animationIntensity != .minimal }

    private var alignment: Alignment {
        if style == .immersiveCard || style == .vinylMini { return .leading }
        switch config.floatingAnchor {
        case .bottomLeading, .topLeading: return .leading
        case .bottomTrailing, .topTrailing: return .trailing
        default: return .center
        }
    }

    public var body: some View {
        GeometryReader { geometry in
            TimelineView(.animation(minimumInterval: config.animationIntensity.frameInterval,
                                    paused: !hoverBridge.isVisible || !isPlaying)) { _ in
                let now = CACurrentMediaTime()
                let lines = viewModel.displayLyrics?.isSynced == true ? viewModel.displayLyrics?.lines ?? [] : []
                let index = viewModel.timeline.displayLineIndex(in: lines, at: now)
                renderedSurface(lines: lines, index: index, now: now, width: geometry.size.width)
                    .background {
                        FloatingContentBoundsReporter(onWindowRect: onBounds)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                    .padding(.horizontal, style == .immersiveCard || style == .vinylMini ? 0 : 24)
            }
        }
        .opacity(hoverBridge.isDimmed ? 0.25 : 1)
        .animation(LL.fade, value: hoverBridge.isDimmed)
        .animation(.easeInOut(duration: 0.32), value: resolvedInk)
    }

    @ViewBuilder
    private func renderedSurface(lines: [LyricLine], index: Int?, now: Double, width: CGFloat) -> some View {
        if style == .vinylMini {
            HStack(spacing: 15) {
                Button(action: viewModel.openActivePlayer) {
                    VinylDiscView(artwork: viewModel.artworkManager.currentImage, tint: palette.primary.color,
                                  playing: isPlaying, visible: hoverBridge.isVisible,
                                  intensity: config.animationIntensity, now: now)
                        .contentShape(Circle())
                }
                .buttonStyle(ArtworkLaunchButtonStyle(isCircular: true, showLaunchGlyph: true, hoverScale: 1.05))
                .help("打开当前音乐播放器")
                .accessibilityLabel("打开当前音乐播放器")
                let lyricWidth = max(1, width - 111)
                if config.showInterludeDots, let interlude = viewModel.timeline.interludeState(in: lines, at: now) {
                    InterludeDotsView(progress: interlude.progress, accentColor: palette.accent.color,
                                     inactiveColor: config.inactiveColor.color, phase: animatesRichly ? now : 0)
                } else if let index {
                    let next = viewModel.timeline.nextDisplayLineIndex(in: lines, after: index).map { lines[$0] }
                    active(lines[index], next: next, now: now, width: lyricWidth)
                        .id(lines[index].id)
                        .transition(.opacity)
                } else if viewModel.currentTrack != nil {
                    Text(viewModel.displayTitle)
                        .font(.system(size: 21, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(config.highlightColor.color)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background {
                LyricGlass(shape: RoundedRectangle(cornerRadius: 20),
                           tint: palette.primary.color, shade: 0.26, isLight: config.isLightSurface,
                           liquid: true, flowTint: palette.primary.color, aurora: palette)
            }
            .animation(config.animationIntensity.springAnimation, value: index)
        } else {
            surface(lines: lines, index: index, now: now, width: width)
        }
    }

    private func liquidFlowPhase(at now: TimeInterval) -> Double? {
        guard config.usesLiquidGlassFinish, animatesRichly else { return nil }
        return (now * 0.14).truncatingRemainder(dividingBy: 1.0)
    }

    @ViewBuilder
    private func surface(lines: [LyricLine], index: Int?, now: TimeInterval, width: CGFloat) -> some View {
        let interlude = config.showInterludeDots ? viewModel.timeline.interludeState(in: lines, at: now) : nil
        if let interlude {
            interludeSurface(interlude: interlude, now: now)
        } else if let index, lines.indices.contains(index) {
            let line = lines[index]
            let lineTransition: AnyTransition = config.animationIntensity == .minimal
                ? .opacity
                : .softFocusLine(enableBlur: config.animationIntensity.enablesDepthBlur)
            if style == .immersiveCard {
                let primarySize = min(max(config.primaryFontSize, 18), 40)
                let showPrev = primarySize <= 28
                VStack(alignment: .leading, spacing: showPrev ? 7 : 9) {
                    if showPrev {
                        let previous = viewModel.timeline.previousDisplayLineIndex(in: lines, before: index)
                        surrounding(lines, at: previous ?? lines.endIndex, opacity: 0.42, width: max(1, width - 40))
                    }
                    ZStack(alignment: .leading) {
                        active(line, next: nil, now: now, width: max(1, width - 40))
                            .id(line.id)
                            .transition(lineTransition)
                    }
                    .animation(config.animationIntensity.springAnimation, value: line.id)
                    surrounding(lines, at: viewModel.timeline.nextDisplayLineIndex(in: lines, after: index) ?? lines.endIndex,
                                opacity: 0.52, width: max(1, width - 40))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                             .init(color: .black, location: 0.16),
                                             .init(color: .black, location: 0.84),
                                             .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .background {
                    LyricGlass(
                        shape: RoundedRectangle(cornerRadius: 20, style: .continuous),
                        tint: config.useArtworkAmbientBackground ? palette.primary.color : nil,
                        shade: min(max(config.cardOpacity, 0.12), 0.30),
                        isLight: config.isLightSurface,
                        liquid: config.usesLiquidGlassFinish,
                        flowPhase: liquidFlowPhase(at: now),
                        flowTint: palette.primary.color,
                        aurora: config.useArtworkAmbientBackground ? palette : nil,
                        auroraAnimating: animatesRichly
                    )
                }
            } else {
                let padding: CGFloat = style == .glassStrip ? 20 : 0
                ZStack(alignment: alignment) {
                    active(line, next: viewModel.timeline.nextDisplayLineIndex(in: lines, after: index).map { lines[$0] },
                           now: now, width: max(1, width - 48 - 2 * padding))
                        .id(line.id)
                        .transition(lineTransition)
                }
                .animation(config.animationIntensity.springAnimation, value: line.id)
                .padding(.horizontal, padding)
                .padding(.vertical, 4)
                .background {
                    if style == .glassStrip {
                        LyricGlass(
                            shape: RoundedRectangle(cornerRadius: 14, style: .continuous),
                            tint: config.useArtworkAmbientBackground ? palette.primary.color : nil,
                            shade: min(max(config.cardOpacity, 0.14), 0.28),
                            isLight: config.isLightSurface,
                            liquid: config.usesLiquidGlassFinish,
                            flowPhase: liquidFlowPhase(at: now),
                            flowTint: palette.primary.color
                        )
                    }
                }
            }
        } else if viewModel.currentTrack != nil {
            placeholderLine(now: now)
        }
    }

    @ViewBuilder
    private func interludeSurface(interlude: InterludeState, now: TimeInterval) -> some View {
        let accent: Color = config.isLightSurface
            ? config.highlightColor.color
            : (config.useArtworkAccent ? palette.accent.color : config.highlightColor.color)
        let inactive: Color = config.isLightSurface ? .black.opacity(0.32) : .white.opacity(0.45)
        let dots = InterludeDotsView(
            progress: interlude.progress,
            accentColor: accent,
            inactiveColor: inactive,
            phase: isPlaying ? now : 0
        )

        if style == .immersiveCard {
            dots
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .background {
                    LyricGlass(
                        shape: RoundedRectangle(cornerRadius: 20, style: .continuous),
                        tint: config.useArtworkAmbientBackground ? palette.primary.color : nil,
                        shade: min(max(config.cardOpacity, 0.12), 0.30),
                        isLight: config.isLightSurface,
                        liquid: config.usesLiquidGlassFinish,
                        flowPhase: liquidFlowPhase(at: now),
                        flowTint: palette.primary.color,
                        aurora: config.useArtworkAmbientBackground ? palette : nil,
                        auroraAnimating: animatesRichly
                    )
                }
        } else if style == .glassStrip {
            dots
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
                .background {
                    LyricGlass(
                        shape: Capsule(),
                        tint: config.useArtworkAmbientBackground ? palette.primary.color : nil,
                        shade: min(max(config.cardOpacity, 0.14), 0.28),
                        isLight: config.isLightSurface,
                        liquid: config.usesLiquidGlassFinish,
                        flowPhase: liquidFlowPhase(at: now),
                        flowTint: palette.primary.color
                    )
                }
        } else {
            dots
                .modifier(LyricTextEffectModifier(
                    effect: config.textEffect ?? .cinemaShadow,
                    subtle: false,
                    isLight: config.isLightSurface,
                    glowColor: accent
                ))
        }
    }

    @ViewBuilder
    private func placeholderLine(now: TimeInterval) -> some View {
        let textColor: Color = config.isLightSurface ? LL.inkCharcoal.opacity(0.82) : .white.opacity(0.78)
        let label = Text("\(viewModel.displayTitle) — \(viewModel.displayArtist)")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(textColor)
            .lineLimit(1)
            .truncationMode(.tail)
            .modifier(LyricTextEffectModifier(
                effect: config.textEffect ?? .cinemaShadow,
                subtle: style != .subtitle,
                isLight: config.isLightSurface,
                glowColor: config.useArtworkAccent ? palette.accent.color : config.highlightColor.color
            ))

        if style == .glassStrip {
            label
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
                .background {
                    LyricGlass(
                        shape: Capsule(),
                        tint: config.useArtworkAmbientBackground ? palette.primary.color : nil,
                        shade: min(max(config.cardOpacity, 0.14), 0.28),
                        isLight: config.isLightSurface,
                        liquid: config.usesLiquidGlassFinish,
                        flowPhase: liquidFlowPhase(at: now),
                        flowTint: palette.primary.color
                    )
                }
        } else if style == .immersiveCard {
            label
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background {
                    LyricGlass(
                        shape: RoundedRectangle(cornerRadius: 20, style: .continuous),
                        tint: config.useArtworkAmbientBackground ? palette.primary.color : nil,
                        shade: min(max(config.cardOpacity, 0.12), 0.30),
                        isLight: config.isLightSurface,
                        liquid: config.usesLiquidGlassFinish,
                        flowPhase: liquidFlowPhase(at: now),
                        flowTint: palette.primary.color,
                        aurora: config.useArtworkAmbientBackground ? palette : nil,
                        auroraAnimating: animatesRichly
                    )
                }
        } else {
            label
        }
    }

    private func active(_ line: LyricLine, next: LyricLine?, now: Double, width: CGFloat) -> some View {
        let progress = viewModel.timeline.lineProgress(for: line, at: now)
        let primarySize = min(max(config.primaryFontSize, 18), style == .vinylMini ? 29 : 40)
        let transSize = min(max(config.translationFontSize, 11), style == .vinylMini ? 14 : 24)
        let font = config.makePrimaryFont(sizeOverride: primarySize)
        let nsFont = config.makeNSFont(sizeOverride: primarySize)
        let translation = config.showTranslation ? line.translation.flatMap { PlaybackTimeline.hasLyricText($0) ? $0 : nil } : nil
        let sub = translation ?? (style != .immersiveCard && config.showNextLine == true ? next?.text : nil)
        var theme = config
        if !config.isLightSurface && style == .subtitle {
            theme.inactiveColor = RGBA(hex: 0xFFFFFF, alpha: 0.56)
        }
        theme.enableTextShadow = false
        let effect = config.textEffect ?? .cinemaShadow
        theme.enableTextGlow = (effect == .softGlow)
        let glowColor = config.useArtworkAccent ? palette.accent.color : config.highlightColor.color
        let subColor: Color = config.isLightSurface
            ? config.translationColor.color
            : (style == .subtitle ? .white.opacity(0.84) : config.translationColor.color)

        return VStack(alignment: alignment.horizontal, spacing: 2) {
            FollowLyricLine(text: line.text, progress: progress, width: width, font: nsFont) {
                KaraokeTextView(line: line, currentTime: viewModel.effectivePosition(at: now),
                                progress: progress, isActive: true, font: font, config: theme,
                                palette: palette, singleLineOnly: true)
            }
            if config.showRomanization == true, let romanization = line.romanization,
               PlaybackTimeline.hasLyricText(romanization) {
                FollowLyricLine(text: romanization, progress: progress, width: width,
                                font: config.makeTranslationNSFont(sizeOverride: transSize)) {
                    Text(romanization)
                        .font(config.makeTranslationFont(sizeOverride: transSize))
                        .foregroundStyle(subColor)
                        .lineLimit(1)
                }
                .frame(maxWidth: width, alignment: alignment)
            }
            if let sub, PlaybackTimeline.hasLyricText(sub) {
                FollowLyricLine(text: sub, progress: translation == nil ? 0 : progress, width: width,
                                font: config.makeNSFont(sizeOverride: transSize)) {
                    Text(sub)
                        .font(config.makeTranslationFont(sizeOverride: transSize))
                        .foregroundStyle(subColor)
                        .lineLimit(1)
                }
                .frame(maxWidth: width, alignment: alignment)
            }
        }
        .modifier(LyricTextEffectModifier(
            effect: effect,
            subtle: style != .subtitle,
            isLight: config.isLightSurface,
            glowColor: glowColor
        ))
    }

    private func surrounding(_ lines: [LyricLine], at index: Int, opacity: Double, width: CGFloat) -> some View {
        let textColor: Color = config.isLightSurface
            ? .black.opacity(opacity)
            : .white.opacity(opacity)
        let text = lines.indices.contains(index) && PlaybackTimeline.hasLyricText(lines[index].text) ? lines[index].text : " "
        return FollowLyricLine(text: text, progress: 0, width: width,
                              font: .systemFont(ofSize: 15, weight: .medium)) {
            Text(text)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(textColor)
                .lineLimit(1)
        }
            .scaleEffect(0.96, anchor: .leading)
            .blur(radius: LyricDepthTreatment.radius(0.6, intensity: config.animationIntensity))
    }
}

private final class LyricWidthCache: @unchecked Sendable {
    static let shared = LyricWidthCache()
    private let cache = NSCache<NSString, NSNumber>()

    private init() {
        cache.countLimit = 256
    }

    func width(for text: String, font: NSFont) -> CGFloat {
        let key = "\(font.fontName)|\(font.pointSize)|\(text)" as NSString
        if let cached = cache.object(forKey: key) {
            return CGFloat(cached.doubleValue)
        }
        let measured = max(1, ceil((text as NSString).size(withAttributes: [.font: font]).width) + 4)
        cache.setObject(NSNumber(value: Double(measured)), forKey: key)
        return measured
    }
}

struct FollowLyricLine<Content: View>: View {
    let text: String
    let progress: Double
    let width: CGFloat
    let font: NSFont
    @ViewBuilder var content: () -> Content

    var body: some View {
        let natural = LyricWidthCache.shared.width(for: text, font: font)
        let scale = min(1, max(0.86, width / natural))
        let measured = natural * scale
        let visible = min(width, measured)
        let overflow = max(0, measured - visible)
        let p = min(max(progress, 0), 1)
        let offset = overflow * p * p * (3 - 2 * p)
        let fade = min(0.25, 24 / max(visible, 1))
        let base = content()
            .fixedSize(horizontal: true, vertical: false)
            .scaleEffect(scale, anchor: .leading)
            .offset(x: -offset)
            .frame(width: visible, alignment: .leading)

        if overflow > 0.5 {
            base.mask {
                LinearGradient(stops: [
                    .init(color: offset > 0.5 ? .clear : .black, location: 0),
                    .init(color: .black, location: fade),
                    .init(color: .black, location: 1 - fade),
                    .init(color: overflow - offset > 0.5 ? .clear : .black, location: 1)
                ], startPoint: .leading, endPoint: .trailing)
            }
        } else {
            base
        }
    }
}

struct FloatingControls: View {
    struct WidthContent: Equatable {
        let demo: Bool
        let offsetText: String
    }

    var widthContent: WidthContent {
        WidthContent(demo: viewModel.isDemoMode, offsetText: String(format: "%+.1f 秒", viewModel.currentOffset))
    }
    @ObservedObject var viewModel: LyricsViewModel

    var body: some View {
        HStack(spacing: 0) {
            if viewModel.isDemoMode {
                Text("演示")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize()
                    .padding(.leading, 4)
                    .padding(.trailing, 4)
            }
            PillIconButton(icon: "backward.fill", label: "上一首", action: viewModel.previousTrack)
            PillIconButton(icon: viewModel.playbackStatus == .playing ? "pause.fill" : "play.fill",
                           label: "播放 / 暂停", action: viewModel.playPause)
            PillIconButton(icon: "forward.fill", label: "下一首", action: viewModel.nextTrack)
            divider
            PillIconButton(icon: "chevron.left", label: "歌词延后 0.1 秒（按住 ⌥ 调 0.5 秒）", width: 18) { adjust(-1) }
            Text(widthContent.offsetText)
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .fixedSize()
                .frame(minWidth: 38)
                .help("双击归零 · 正值提前，负值延后")
                .onTapGesture(count: 2) { viewModel.resetOffset() }
            PillIconButton(icon: "chevron.right", label: "歌词提前 0.1 秒（按住 ⌥ 调 0.5 秒）", width: 18) { adjust(1) }
            divider
            PillIconButton(icon: "character.bubble", label: "显示译文",
                           selected: viewModel.themeStore.config.showTranslation) {
                viewModel.themeStore.config.showTranslation.toggle()
            }
            let inkMode = viewModel.themeStore.config.resolvedInkMode
            PillIconButton(
                icon: inkMode.symbolName,
                label: "文字明暗：\(inkMode.displayName)（点击切换）",
                selected: inkMode != .auto
            ) {
                viewModel.themeStore.config.inkOverride = inkMode.next
            }
            PillIconButton(icon: "rectangle.inset.filled", label: "切换桌面歌词样式") {
                let style = viewModel.themeStore.config.resolvedFloatingStyle.next
                viewModel.themeStore.config.floatingStyle = style
            }
            let locked = viewModel.themeStore.config.floatingClickThrough
            PillIconButton(icon: locked ? "lock.fill" : "lock.open",
                           label: locked ? "关闭点击穿透" : "开启点击穿透", selected: locked) {
                viewModel.themeStore.config.floatingClickThrough.toggle()
            }
            PillIconButton(icon: "gearshape", label: "设置") { viewModel.onOpenSettings?() }
        }
        .padding(.horizontal, 6)
        .foregroundStyle(.white.opacity(0.88))
        .frame(height: LL.pillHeight)
        .fixedSize(horizontal: true, vertical: false)
        .background { LyricGlass(shape: Capsule(), tint: nil, shade: 0.22) }
    }

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 12).padding(.horizontal, 2)
    }

    private func adjust(_ direction: Double) {
        viewModel.adjustOffset(by: direction * (NSEvent.modifierFlags.contains(.option) ? 0.5 : 0.1))
    }
}

private struct PillIconButton: View {
    let icon: String
    let label: String
    var width: CGFloat = 26
    var selected: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(selected ? Color.accentColor : .white.opacity(0.88))
                .frame(width: width, height: 22)
                .background {
                    if isHovered {
                        Capsule().fill(.white.opacity(0.14))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonRepeatBehavior(.disabled)
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(label)
        .help(label)
    }
}
