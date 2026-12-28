import AppKit
import Combine
import QuartzCore
import SwiftUI

public enum NotchTiming {
    public static let trackBannerSeconds = 2.8
    public static let lyricPeekSeconds = 2.4
    static let trackChangeGraceSeconds = 6.5
}

private final class NotchNSPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

public enum NotchExpandedTab: Int, CaseIterable, Equatable, Sendable {
    case lyrics = 0
    case playlist = 1
    case audio = 2

    public var next: NotchExpandedTab? {
        NotchExpandedTab(rawValue: rawValue + 1)
    }

    public var previous: NotchExpandedTab? {
        NotchExpandedTab(rawValue: rawValue - 1)
    }
}

/// Pure horizontal trackpad swipe detector for switching expanded notch tabs (`lyrics <-> playlist`).
/// Normalizes macOS Natural Scrolling so a physical left swipe ALWAYS switches `.lyrics -> .playlist`
/// and a physical right swipe ALWAYS switches `.playlist -> .lyrics`, while ignoring vertical scrolls and momentum tails.
public struct HorizontalTabSwipeDetector: Sendable, Equatable {
    public let threshold: Double
    public let cooldown: TimeInterval
    private var accumulatedPhysicalX: Double = 0
    private var lastSwitchTime: TimeInterval = -.infinity

    public init(threshold: Double = 22.0, cooldown: TimeInterval = 0.28) {
        self.threshold = max(6.0, threshold)
        self.cooldown = max(0.05, cooldown)
    }

    public mutating func reset() {
        accumulatedPhysicalX = 0
    }

    /// Processes a scrollWheel event and returns the target tab if a horizontal swipe threshold was crossed.
    public mutating func process(
        deltaX: Double,
        deltaY: Double,
        isDirectionInvertedFromDevice: Bool,
        phase: NSEvent.Phase,
        momentumPhase: NSEvent.Phase,
        now: TimeInterval,
        currentTab: NotchExpandedTab
    ) -> NotchExpandedTab? {
        // Ignore momentum coasting so a single flick never double-flips tabs
        guard momentumPhase.isEmpty else { return nil }

        if phase.contains(.began) || phase.contains(.cancelled) {
            accumulatedPhysicalX = 0
        }

        // Only accumulate when horizontal movement dominates vertical scrolling
        guard abs(deltaX) > abs(deltaY) * 1.25, abs(deltaX) > 0.2 else {
            if phase.contains(.ended) || phase.contains(.cancelled) {
                accumulatedPhysicalX = 0
            }
            return nil
        }

        if now - lastSwitchTime < cooldown {
            if phase.contains(.ended) || phase.contains(.cancelled) {
                accumulatedPhysicalX = 0
            }
            return nil
        }

        // Physical finger direction:
        // Natural scrolling ON (`isDirectionInvertedFromDevice == true`): fingers left => deltaX < 0
        // Natural scrolling OFF (`isDirectionInvertedFromDevice == false`): fingers left => deltaX > 0
        let physicalDX = isDirectionInvertedFromDevice ? deltaX : -deltaX
        accumulatedPhysicalX += physicalDX

        var switched: NotchExpandedTab?
        if accumulatedPhysicalX <= -threshold {
            if let next = currentTab.next {
                switched = next
                lastSwitchTime = now
            }
            accumulatedPhysicalX = 0
        } else if accumulatedPhysicalX >= threshold {
            if let prev = currentTab.previous {
                switched = prev
                lastSwitchTime = now
            }
            accumulatedPhysicalX = 0
        }

        if phase.contains(.ended) || phase.contains(.cancelled) {
            accumulatedPhysicalX = 0
        }
        return switched
    }
}

private final class NotchHostingView: NSHostingView<NotchPillView> {
    var shouldHandleHorizontalSwipe: ((NSPoint, NSSize) -> Bool)?
    var onScrollWheelEvent: ((NSEvent) -> Bool)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
        if shouldHandleHorizontalSwipe?(event.locationInWindow, bounds.size) == true,
           onScrollWheelEvent?(event) == true {
            return
        }
        super.scrollWheel(with: event)
    }
}

/// Pure state machine governing the 2.8-second automatic track-change banner on the notch island.
public struct NotchTrackBannerState: Equatable, Sendable {
    public let duration: TimeInterval
    public private(set) var lastTrackID: String?
    public private(set) var isActive: Bool = false
    public private(set) var startedAt: TimeInterval?

    public init(duration: TimeInterval = NotchTiming.trackBannerSeconds) {
        self.duration = max(0.5, duration)
    }

    /// Evaluates a track/playback update. Returns `true` when a fresh track-change banner should pop open.
    @discardableResult
    public mutating func handleUpdate(
        trackID: String?,
        isPlaying: Bool,
        notchEnabled: Bool,
        isExpanded: Bool,
        now: TimeInterval
    ) -> Bool {
        guard notchEnabled, let trackID, !trackID.isEmpty else {
            cancel()
            if trackID == nil { lastTrackID = nil }
            return false
        }
        guard isPlaying else {
            cancel()
            lastTrackID = trackID
            return false
        }

        let previous = lastTrackID
        lastTrackID = trackID

        guard let previous, previous != trackID else {
            return false
        }
        guard !isExpanded else {
            cancel()
            return false
        }
        isActive = true
        startedAt = now
        return true
    }

    /// Returns `true` if the banner is still within its 2.8s display window; automatically collapses when elapsed.
    @discardableResult
    public mutating func tick(now: TimeInterval, isPlaying: Bool, isHoveredOrExpanded: Bool) -> Bool {
        guard isActive else { return false }
        if !isPlaying || isHoveredOrExpanded {
            cancel()
            return false
        }
        guard let startedAt else {
            cancel()
            return false
        }
        if now - startedAt >= duration {
            cancel()
            return false
        }
        return true
    }

    public mutating func cancel() {
        isActive = false
        startedAt = nil
    }
}

struct NotchIslandShape: Shape {
    var bottomRadius: CGFloat
    var earRadius: CGFloat = 8
    var continuousBottom = false

    var animatableData: CGFloat {
        get { bottomRadius }
        set { bottomRadius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let ear = min(earRadius, rect.height / 2, rect.width / 4)
        let radius = max(0, min(bottomRadius, rect.height - ear, (rect.width - 2 * ear) / 2))
        let left = rect.minX + ear
        let right = rect.maxX - ear
        let top = rect.minY
        let bottom = rect.maxY
        if continuousBottom {
            let body = UnevenRoundedRectangle(
                bottomLeadingRadius: radius,
                bottomTrailingRadius: radius,
                style: .continuous
            ).path(in: CGRect(x: left, y: top, width: right - left, height: rect.height))
            let tangent = ear * 0.55
            let shoulderY = top + ear
            let shoulders = Path { path in
                path.move(to: CGPoint(x: rect.minX, y: top))
                path.addCurve(to: CGPoint(x: left, y: shoulderY),
                              control1: CGPoint(x: rect.minX + tangent, y: top),
                              control2: CGPoint(x: left, y: shoulderY - tangent))
                path.addLine(to: CGPoint(x: right, y: shoulderY))
                path.addCurve(to: CGPoint(x: rect.maxX, y: top),
                              control1: CGPoint(x: right, y: shoulderY - tangent),
                              control2: CGPoint(x: rect.maxX - tangent, y: top))
                path.closeSubpath()
            }
            return body.union(shoulders)
        }
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: top))
        path.addQuadCurve(to: CGPoint(x: left, y: top + ear), control: CGPoint(x: left, y: top))
        path.addLine(to: CGPoint(x: left, y: bottom - radius))
        path.addQuadCurve(to: CGPoint(x: left + radius, y: bottom), control: CGPoint(x: left, y: bottom))
        path.addLine(to: CGPoint(x: right - radius, y: bottom))
        path.addQuadCurve(to: CGPoint(x: right, y: bottom - radius), control: CGPoint(x: right, y: bottom))
        path.addLine(to: CGPoint(x: right, y: top + ear))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: top), control: CGPoint(x: right, y: top))
        path.closeSubpath()
        return path
    }
}

struct NotchGeometry: Equatable {
    static let collapsedEarWidth: CGFloat = 32
    static let collapsedFlare: CGFloat = 5
    static let compactLyricGap: CGFloat = 2
    static let compactLyricHeight: CGFloat = 22

    var midX: CGFloat = 0
    var top: CGFloat = 0
    var hardwareWidth: CGFloat = 0
    var menuHeight: CGFloat = 32
    var screenWidth: CGFloat = 420
    var screenHeight: CGFloat = 900
    var screenMinX: CGFloat = 0

    var hasHardwareNotch: Bool { hardwareWidth > 0 }
    var showsNextLine = false
    var secondaryLineCount = 0
    var activeTab: NotchExpandedTab = .lyrics

    var topSafePadding: CGFloat { max(menuHeight, 32) + 12 }

    var expandedContentHeight: CGFloat {
        switch activeTab {
        case .lyrics:
            return topSafePadding + 104 + CGFloat(max(0, secondaryLineCount)) * 18 + (showsNextLine ? 22 : 0)
        case .playlist:
            return topSafePadding + 240
        case .audio:
            return topSafePadding + 206
        }
    }

    init(
        midX: CGFloat = 0,
        top: CGFloat = 0,
        hardwareWidth: CGFloat = 0,
        menuHeight: CGFloat = 32,
        screenWidth: CGFloat = 420,
        screenHeight: CGFloat = 900,
        screenMinX: CGFloat? = nil
    ) {
        self.midX = midX
        self.top = top
        self.hardwareWidth = hardwareWidth
        self.menuHeight = menuHeight
        self.screenWidth = screenWidth
        self.screenHeight = screenHeight
        self.screenMinX = screenMinX ?? (midX - screenWidth / 2)
    }

    static func current(requireHardwareNotch: Bool = true) -> Self? {
        let screens = NSScreen.screens
        let notchScreen = screens.first(where: { $0.safeAreaInsets.top > 0 })
        guard let screen = notchScreen ?? (requireHardwareNotch ? nil : (NSScreen.main ?? screens.first)) else {
            return nil
        }
        let leftArea = screen.auxiliaryTopLeftArea
        let left = leftArea?.maxX
        let right = screen.auxiliaryTopRightArea?.minX
        let hardwareWidth = left.flatMap { l in right.map { max(0, $0 - l) } } ?? 0
        if requireHardwareNotch && hardwareWidth <= 0 {
            return nil
        }
        let midX = left.flatMap { l in right.map { (l + $0) / 2 } } ?? screen.frame.midX
        return Self(
            midX: midX,
            top: screen.frame.maxY,
            hardwareWidth: hardwareWidth,
            menuHeight: leftArea?.height ?? max(screen.safeAreaInsets.top, NSStatusBar.system.thickness),
            screenWidth: screen.frame.width,
            screenHeight: screen.frame.height,
            screenMinX: screen.frame.minX
        )
    }

    func frame(for mode: IslandMode) -> CGRect {
        let size: CGSize
        switch mode {
        case .collapsed:
            size = CGSize(width: hasHardwareNotch ? hardwareWidth + 2 * Self.collapsedEarWidth : 200,
                          height: menuHeight)
        case .peek:
            size = CGSize(width: max(300, hardwareWidth + 220), height: menuHeight + 30)
        case .trackBanner:
            size = CGSize(width: max(380, hardwareWidth + 216), height: topSafePadding + 64)
        case .expanded:
            size = CGSize(width: max(420, hardwareWidth + 236), height: expandedContentHeight)
        }
        let width = min(size.width, screenWidth)
        let height = min(size.height, max(menuHeight, screenHeight))
        let maxX = screenMinX + screenWidth
        let x = min(max(midX - width / 2, screenMinX), maxX - width)
        return CGRect(x: x, y: top - height, width: width, height: height)
    }

    var compactLyricFrame: CGRect {
        let width = min(300, screenWidth)
        let x = min(max(midX - width / 2, screenMinX), screenMinX + screenWidth - width)
        return CGRect(x: x, y: top - menuHeight - Self.compactLyricGap - Self.compactLyricHeight,
                      width: width, height: Self.compactLyricHeight)
    }

    func shape(for mode: IslandMode) -> NotchIslandShape {
        let compact = mode == .collapsed && hasHardwareNotch
        return NotchIslandShape(bottomRadius: compact ? 8 : mode.radius,
                                earRadius: compact ? Self.collapsedFlare : 8,
                                continuousBottom: compact)
    }
}

public enum IslandMode: Equatable, Sendable {
    case collapsed, peek, trackBanner, expanded
    var radius: CGFloat {
        switch self {
        case .expanded, .trackBanner: return 24
        case .collapsed, .peek: return 10
        }
    }
}

enum NotchIslandPolicy {
    static func ignoresMouseEvents(inside: Bool, isScrubbing: Bool) -> Bool {
        !inside && !isScrubbing
    }

    static func formatTime(_ interval: TimeInterval) -> String {
        guard interval.isFinite, interval >= 0, interval < Double(Int.max) else { return "0:00" }
        let seconds = Int(interval)
        if seconds >= 3600 {
            return "\(seconds / 3600):\(String(format: "%02d:%02d", seconds / 60 % 60, seconds % 60))"
        }
        return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }

    static func canShow(enabled: Bool, status: PlaybackStatus) -> Bool {
        enabled && (status == .playing || status == .paused)
    }

    static func keepsExpanded(pinned: Bool, pointerKeepsExpanded: Bool) -> Bool {
        pinned || pointerKeepsExpanded
    }

    static func scrubButtonIsDown(_ pressedMouseButtons: Int) -> Bool {
        pressedMouseButtons & 1 != 0
    }

    static func compactLyric(in lines: [LyricLine], timeline: PlaybackTimeline, now: TimeInterval,
                             introTitle: String? = nil)
        -> (text: String?, line: LyricLine?, nextChange: TimeInterval?) {
        guard now.isFinite, timeline.hasFiniteTiming else { return (nil, nil, nil) }
        let position = timeline.effectivePosition(at: now)
        if let introTitle, let firstLyric = timeline.nextDisplayLineIndex(in: lines, after: -1),
           position < lines[firstLyric].startTime {
            return (introTitle, nil, lines[firstLyric].startTime)
        }
        let index = timeline.activeLineIndex(in: lines, at: now)
        let nextIndex = (index ?? -1) + 1
        let nextStart = lines.indices.contains(nextIndex) ? lines[nextIndex].startTime : nil
        guard let index else { return (nil, nil, nextStart) }
        let line = lines[index]
        guard PlaybackTimeline.hasLyricText(line.text), position < line.endTime else {
            return (nil, nil, nextStart)
        }
        let text = line.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (text, line, min(line.endTime, nextStart ?? line.endTime))
    }
}

struct CompactLyricCaption: Equatable {
    let text: String
    let line: LyricLine?
}

@MainActor
final class IslandPresentation: ObservableObject {
    @Published var geometry = NotchGeometry()
    @Published var mode = IslandMode.collapsed
    @Published var activeTab = NotchExpandedTab.lyrics
    @Published var visible = false
    @Published var compactLyric: CompactLyricCaption?
    @Published private(set) var isScrubbing = false
    private var scrubWatchdog: Task<Void, Never>?

    func updateScrubbing() {
        if !isScrubbing { isScrubbing = true }
        scrubWatchdog?.cancel()
        scrubWatchdog = Task { @MainActor [weak self] in
            repeat {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            } while NotchIslandPolicy.scrubButtonIsDown(NSEvent.pressedMouseButtons)
            self?.resetScrubbing()
        }
    }

    func resetScrubbing() {
        scrubWatchdog?.cancel()
        scrubWatchdog = nil
        if isScrubbing { isScrubbing = false }
    }
}

@MainActor
public final class NotchPillController: NSObject {
    private let viewModel: LyricsViewModel
    private let state = IslandPresentation()
    private let pointer = LyricPointerMonitor()
    private let panel: NotchNSPanel
    private var cancellables = Set<AnyCancellable>()
    private var hoverState = PointerPollingState(dwellDuration: 0.12, lingerDuration: 0.40)
    private var bannerState = NotchTrackBannerState()
    private var swipeDetector = HorizontalTabSwipeDetector()
    private var expandedAt: TimeInterval = 0
    private var peekExpiry: Task<Void, Never>?
    private var bannerExpiry: Task<Void, Never>?
    private var collapseResizeTask: Task<Void, Never>?
    private var compactLyricUpdate: Task<Void, Never>?
    private var trackChangeGrace: Task<Void, Never>?
    private var hadPlayingTrack = false
    private var previousLine: String?
    private var hasPeekBaseline = false

    public init(viewModel: LyricsViewModel) {
        self.viewModel = viewModel
        panel = NotchNSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        super.init()

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        // Keep the black silhouette above the menu-bar material in every presentation.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let hosting = NotchHostingView(rootView: NotchPillView(
            viewModel: viewModel,
            state: state,
            onExpand: { [weak self] in
                self?.transition(to: .expanded)
                self?.updatePointer()
            },
            onSelectTab: { [weak self] tab in
                self?.setExpandedTab(tab)
            }
        ))
        hosting.sizingOptions = []
        hosting.shouldHandleHorizontalSwipe = { [weak self] location, size in
            guard let self, self.state.mode == .expanded else { return false }
            // Lyrics + time / playlist interactive zone sits below the top header row
            let topOffset = size.height - location.y
            let headerBottom = self.state.geometry.topSafePadding + 42
            return topOffset >= headerBottom
        }
        hosting.onScrollWheelEvent = { [weak self] event in
            guard let self, self.state.mode == .expanded else { return false }
            let dx = Double(event.scrollingDeltaX)
            let dy = Double(event.scrollingDeltaY)
            let horizontalDominant = abs(dx) > abs(dy) * 1.25 && abs(dx) > 0.2
            if let nextTab = self.swipeDetector.process(
                deltaX: dx,
                deltaY: dy,
                isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice,
                phase: event.phase,
                momentumPhase: event.momentumPhase,
                now: event.timestamp,
                currentTab: self.state.activeTab
            ) {
                self.setExpandedTab(nextTab)
                return true
            }
            return horizontalDominant
        }
        panel.contentView = hosting

        viewModel.themeStore.$config.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncVisibilityAndPosition() }.store(in: &cancellables)
        viewModel.$playbackStatus.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncVisibilityAndPosition() }.store(in: &cancellables)
        viewModel.$currentTrack.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncVisibilityAndPosition() }.store(in: &cancellables)
        viewModel.$displayLyrics.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncVisibilityAndPosition() }.store(in: &cancellables)
        viewModel.$frontmostAppBundleID.removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncVisibilityAndPosition() }.store(in: &cancellables)
        viewModel.$isImmersiveModeActive.removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncVisibilityAndPosition() }.store(in: &cancellables)
        viewModel.$isLoadingLyrics.removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncCompactLyric() }.store(in: &cancellables)
        viewModel.$timeline.removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncCompactLyric() }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didHideNotification))
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncVisibilityAndPosition() }.store(in: &cancellables)
        syncVisibilityAndPosition()
    }

    public func shutdown() {
        hide()
    }

    private func hide() {
        pointer.stop()
        peekExpiry?.cancel()
        peekExpiry = nil
        bannerExpiry?.cancel()
        bannerExpiry = nil
        collapseResizeTask?.cancel()
        collapseResizeTask = nil
        compactLyricUpdate?.cancel()
        compactLyricUpdate = nil
        trackChangeGrace?.cancel()
        trackChangeGrace = nil
        hadPlayingTrack = false
        hoverState.reset()
        bannerState.cancel()
        previousLine = nil
        hasPeekBaseline = false
        viewModel.setPlaylistVisible(false)
        state.visible = false
        state.compactLyric = nil
        state.resetScrubbing()
        state.mode = .collapsed
        state.activeTab = .lyrics
        state.geometry.activeTab = .lyrics
        swipeDetector.reset()
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.orderOut(nil)
        viewModel.raisedNotchFrame = nil
        viewModel.compactNotchLyricFrame = nil
    }

    public func syncVisibilityAndPosition() {
        let status = viewModel.playbackStatus
        let playing = status == .playing
        let trackID = viewModel.currentTrack?.id
        let enabled = viewModel.themeStore.config.showNotchPill
        let now = CACurrentMediaTime()
        guard !NSApp.isHidden, enabled, !viewModel.overlaysSuppressed,
              var geometry = NotchGeometry.current(requireHardwareNotch: true) else {
            bannerState.handleUpdate(trackID: trackID, isPlaying: false,
                                     notchEnabled: true, isExpanded: false, now: now)
            if state.visible { hide() }
            return
        }
        guard NotchIslandPolicy.canShow(enabled: enabled, status: status), let trackID else {
            if state.visible && hadPlayingTrack && playing && trackID == nil {
                keepIslandWhileWaitingForTrack()
            } else if state.visible {
                hide()
            }
            return
        }
        hadPlayingTrack = playing
        trackChangeGrace?.cancel()
        trackChangeGrace = nil
        updateContentGeometry(&geometry, at: now)
        if state.geometry != geometry { state.geometry = geometry }
        if !playing && (state.mode == .peek || state.mode == .trackBanner) {
            peekExpiry?.cancel()
            peekExpiry = nil
            bannerExpiry?.cancel()
            bannerExpiry = nil
            transition(to: .collapsed)
        } else if playing && viewModel.themeStore.config.resolvedNotchIslandPinned {
            transition(to: .expanded)
        }
        if collapseResizeTask == nil {
            updatePanelFrame(for: state.mode)
        }
        if !state.visible {
            state.visible = true
            panel.orderFrontRegardless()
            pointer.start { [weak self] in self?.updatePointer() }
        }

        let shouldShowBanner = bannerState.handleUpdate(
            trackID: trackID,
            isPlaying: playing,
            notchEnabled: enabled,
            isExpanded: state.mode == .expanded,
            now: now
        )
        if shouldShowBanner {
            presentTrackBanner()
        }

        syncCompactLyric()
        updatePointer()
    }

    public func panelFrame() -> NSRect { panel.frame }

    private func keepIslandWhileWaitingForTrack() {
        guard trackChangeGrace == nil else { return }
        trackChangeGrace = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(NotchTiming.trackChangeGraceSeconds)) } catch { return }
            guard let self else { return }
            self.trackChangeGrace = nil
            if self.viewModel.currentTrack == nil { self.hide() }
        }
        transition(to: .collapsed)
        syncCompactLyric()
        updatePointer()
    }

    private func presentTrackBanner() {
        peekExpiry?.cancel()
        peekExpiry = nil
        bannerExpiry?.cancel()
        transition(to: .trackBanner)
        bannerExpiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(NotchTiming.trackBannerSeconds)) } catch { return }
            guard let self else { return }
            self.bannerExpiry = nil
            self.bannerState.cancel()
            if self.state.mode == .trackBanner {
                self.transition(to: .collapsed)
            }
        }
    }

    private func transition(to mode: IslandMode) {
        guard state.mode != mode else { return }
        state.resetScrubbing()
        collapseResizeTask?.cancel()
        collapseResizeTask = nil
        panel.ignoresMouseEvents = true
        if mode == .expanded {
            expandedAt = CACurrentMediaTime()
            hoverState.step(now: expandedAt, eligible: true, nearTrigger: false,
                            insideActiveRegion: false, forceImmediate: true)
            peekExpiry?.cancel()
            peekExpiry = nil
            bannerExpiry?.cancel()
            bannerExpiry = nil
            bannerState.cancel()
        }
        if mode == .collapsed {
            viewModel.setPlaylistVisible(false)
            hoverState.reset()
            swipeDetector.reset()
            state.activeTab = .lyrics
            state.geometry.activeTab = .lyrics
            panel.hasShadow = false
            withAnimation(LL.island) { state.mode = .collapsed }
            panel.ignoresMouseEvents = !hit(NSEvent.mouseLocation)
            collapseResizeTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(420)) } catch { return }
                guard let self, self.state.mode == .collapsed else { return }
                self.collapseResizeTask = nil
                self.updatePanelFrame(for: .collapsed)
            }
        } else {
            updatePanelFrame(for: mode)
            panel.hasShadow = (mode == .expanded || mode == .trackBanner)
            withAnimation(LL.island) { state.mode = mode }
        }
        syncCompactLyric()
    }

    private func setExpandedTab(_ tab: NotchExpandedTab) {
        guard state.mode == .expanded, state.activeTab != tab else { return }
        viewModel.setPlaylistVisible(tab == .playlist)
        if tab == .audio {
            viewModel.audioDeviceManager.refresh()
        }
        var nextGeometry = state.geometry
        nextGeometry.activeTab = tab
        state.geometry = nextGeometry
        updatePanelFrame(for: .expanded)
        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
            state.activeTab = tab
        }
        updatePointer()
    }

    private func updatePanelFrame(for mode: IslandMode) {
        let caption = mode == .collapsed && state.compactLyric != nil ? state.geometry.compactLyricFrame : nil
        let shell = state.geometry.frame(for: mode)
        let target = caption.map { shell.union($0) } ?? shell
        if panel.frame != target { panel.setFrame(target, display: true) }
        let raisedFrame = mode == .collapsed ? nil : panel.frame
        if viewModel.raisedNotchFrame != raisedFrame {
            viewModel.raisedNotchFrame = raisedFrame
        }
        if viewModel.compactNotchLyricFrame != caption {
            viewModel.compactNotchLyricFrame = caption
        }
    }

    private func syncCompactLyric() {
        compactLyricUpdate?.cancel()
        compactLyricUpdate = nil
        guard state.visible,
              state.mode == .collapsed,
              viewModel.themeStore.config.resolvedNotchCompactLyricEnabled else {
            setCompactLyric(nil)
            return
        }
        if trackChangeGrace != nil, viewModel.currentTrack == nil {
            setCompactLyric("正在切歌…")
            return
        }
        guard viewModel.playbackStatus == .playing else {
            setCompactLyric(nil)
            return
        }
        if viewModel.isLoadingLyrics && viewModel.displayLyrics == nil {
            setCompactLyric("正在加载歌词…")
            return
        }
        guard let doc = viewModel.displayLyrics, doc.isSynced, viewModel.timeline.isPlaying else {
            setCompactLyric(nil)
            return
        }
        let timeline = viewModel.timeline
        let now = CACurrentMediaTime()
        let caption = NotchIslandPolicy.compactLyric(in: doc.lines, timeline: timeline, now: now,
                                                    introTitle: viewModel.displayTitle)
        setCompactLyric(caption.text, line: caption.line)
        guard let next = caption.nextChange, next.isFinite,
              timeline.duration == 0 || next <= timeline.duration + timeline.userOffset else { return }
        let delay = max(0.02, next - timeline.rawPosition(at: now) - timeline.userOffset)
        compactLyricUpdate = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.syncCompactLyric()
        }
    }

    private func setCompactLyric(_ text: String?, line: LyricLine? = nil) {
        let caption = text.map { CompactLyricCaption(text: $0, line: line) }
        guard state.compactLyric != caption else { return }
        let changesFrame = (state.compactLyric == nil) != (caption == nil)
        state.compactLyric = caption
        if changesFrame && state.mode == .collapsed && collapseResizeTask == nil {
            updatePanelFrame(for: .collapsed)
        }
    }

    private func hit(_ point: CGPoint) -> Bool {
        let visual = state.geometry.frame(for: state.mode)
        let local = CGPoint(x: point.x - visual.minX, y: visual.maxY - point.y)
        return state.geometry.shape(for: state.mode)
            .path(in: CGRect(origin: .zero, size: visual.size)).contains(local)
    }

    private func updateContentGeometry(_ geometry: inout NotchGeometry, at now: TimeInterval) {
        geometry.activeTab = state.activeTab
        geometry.showsNextLine = false
        geometry.secondaryLineCount = 0
        guard let doc = viewModel.displayLyrics, doc.isSynced,
              let index = viewModel.timeline.displayLineIndex(in: doc.lines, at: now) else { return }
        let config = viewModel.themeStore.config
        let line = doc.lines[index]
        geometry.showsNextLine = config.resolvedNotchShowNextLine
            && viewModel.timeline.nextDisplayLineIndex(in: doc.lines, after: index) != nil
        if config.showTranslation, PlaybackTimeline.hasLyricText(line.translation ?? "") {
            geometry.secondaryLineCount += 1
        }
        if config.showRomanization == true, PlaybackTimeline.hasLyricText(line.romanization ?? "") {
            geometry.secondaryLineCount += 1
        }
    }

    private func updatePointer() {
        guard state.visible else {
            hoverState.reset()
            pointer.setPollingActive(false)
            return
        }
        if trackChangeGrace != nil, viewModel.currentTrack == nil {
            panel.ignoresMouseEvents = true
            pointer.setPollingActive(false)
            return
        }
        let now = CACurrentMediaTime()
        let mouse = NSEvent.mouseLocation
        let playing = viewModel.playbackStatus == .playing
        let pinned = playing && viewModel.themeStore.config.resolvedNotchIslandPinned
        if state.mode == .expanded {
            var geometry = state.geometry
            updateContentGeometry(&geometry, at: now)
            if geometry != state.geometry {
                state.geometry = geometry
                updatePanelFrame(for: .expanded)
            }
        }
        let inside = hit(mouse)
        panel.ignoresMouseEvents = NotchIslandPolicy.ignoresMouseEvents(inside: inside, isScrubbing: state.isScrubbing)
        if state.mode == .expanded {
            let grace = (now - expandedAt < 0.4) || state.isScrubbing
            let keepExpanded = hoverState.step(
                now: now,
                eligible: true,
                nearTrigger: inside,
                insideActiveRegion: inside,
                forceImmediate: inside,
                keepActiveGrace: grace
            )
            if !NotchIslandPolicy.keepsExpanded(pinned: pinned, pointerKeepsExpanded: keepExpanded) {
                transition(to: .collapsed)
            }
        } else {
            let near = inside && !NotchIslandPolicy.scrubButtonIsDown(NSEvent.pressedMouseButtons)
            let shouldExpand = hoverState.step(
                now: now,
                eligible: true,
                nearTrigger: near,
                insideActiveRegion: near
            )
            if shouldExpand {
                transition(to: .expanded)
                panel.ignoresMouseEvents = !hit(mouse)
            }
        }

        let liveUpdates = viewModel.themeStore.config.notchLiveUpdates == true && playing
        let pendingHover = hoverState.enteredAt != nil || hoverState.exitedAt != nil
        let needsExpansionUpdates = state.mode == .expanded && (playing || (!inside && !state.isScrubbing))
        pointer.setPollingActive(pendingHover || needsExpansionUpdates || liveUpdates)

        guard liveUpdates, let doc = viewModel.displayLyrics, doc.isSynced else {
            hasPeekBaseline = false
            return
        }
        let index = viewModel.timeline.displayLineIndex(in: doc.lines, at: now)
        let line = index.map { doc.lines[$0].id }
        if !hasPeekBaseline {
            previousLine = line
            hasPeekBaseline = true
            return
        }
        if line != previousLine {
            previousLine = line
            if line != nil && state.mode != .expanded && state.mode != .trackBanner {
                transition(to: .peek)
                peekExpiry?.cancel()
                peekExpiry = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(NotchTiming.lyricPeekSeconds)) } catch { return }
                    if self?.state.mode == .peek { self?.transition(to: .collapsed) }
                }
            }
        }
    }
}

/// Interactive mini scrub bar for the expanded notch island (2.5pt idle -> 4pt + 8pt glowing thumb on hover/drag).
private struct NotchMiniScrubBar: View {
    @ObservedObject var viewModel: LyricsViewModel
    @ObservedObject var state: IslandPresentation
    let width: CGFloat
    let now: TimeInterval
    let palette: ArtworkPalette

    @State private var isHovering = false
    @State private var scrubFraction: Double = 0

    var body: some View {
        let duration = max(1, max(viewModel.timeline.duration, viewModel.currentTrack?.duration ?? 1))
        let rawPos = min(max(viewModel.rawPosition(at: now), 0), duration)
        let fraction = state.isScrubbing ? scrubFraction : (rawPos / duration)
        let clamped = min(max(fraction, 0), 1)
        let timeWidth = max(36, CGFloat(NotchIslandPolicy.formatTime(duration).count) * 6.5)
        let trackWidth = max(1, width - 2 * timeWidth - 16)
        let active = isHovering || state.isScrubbing
        let barHeight: CGFloat = active ? 5 : 3
        let filledWidth = trackWidth * clamped

        HStack(spacing: 8) {
            timeLabel(clamped * duration, width: timeWidth, alignment: .leading)
            scrubTrack(width: trackWidth, barHeight: barHeight, filledWidth: filledWidth, active: active, duration: duration)
            timeLabel(duration, width: timeWidth, alignment: .trailing)
        }
        .frame(width: width)
        .onDisappear { state.resetScrubbing() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            state.resetScrubbing()
        }
    }

    private func timeLabel(_ value: Double, width: CGFloat, alignment: Alignment) -> some View {
        Text(NotchIslandPolicy.formatTime(value))
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(.white.opacity(0.55))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: width, alignment: alignment)
    }

    private func scrubTrack(width: CGFloat, barHeight: CGFloat, filledWidth: CGFloat,
                            active: Bool, duration: Double) -> some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(.white.opacity(0.22))
                .frame(height: barHeight)

            Capsule()
                .fill(
                    LinearGradient(
                        colors: [palette.primary.color.opacity(0.95), palette.accent.color],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: filledWidth, height: barHeight)

            if active {
                Circle()
                    .fill(.white)
                    .frame(width: 8, height: 8)
                    .shadow(color: palette.accent.color.opacity(0.75), radius: 4)
                    .offset(x: min(max(filledWidth - 4, 0), max(0, width - 8)))
            }
        }
        .frame(width: width, height: 14, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    state.updateScrubbing()
                    scrubFraction = min(max(value.location.x / max(1, width), 0), 1)
                }
                .onEnded { value in
                    guard state.isScrubbing else { return }
                    let finalFrac = min(max(value.location.x / max(1, width), 0), 1)
                    scrubFraction = finalFrac
                    state.resetScrubbing()
                    viewModel.seek(to: finalFrac * duration)
                }
        )
        .animation(LL.fade, value: active)
    }
}

struct CompactLyricPill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let caption: CompactLyricCaption
    let width: CGFloat
    let palette: ArtworkPalette
    let timeline: PlaybackTimeline
    let isPlaying: Bool
    let isVisible: Bool
    let intensity: AnimationIntensity

    var body: some View {
        let inset: CGFloat = 11
        let viewport = max(1, width - 2 * inset)
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let tracking: CGFloat = 0.1
        // Measure once outside the animation clock. LyricLine.duration has a display
        // minimum, so use the actual timing span to reject zero-duration captions.
        let natural = (caption.text as NSString).size(withAttributes: [.font: font, .tracking: tracking]).width
        let shouldTick = LyricScroll.shouldTick(
            textWidth: natural, viewportWidth: viewport,
            duration: caption.line.map { $0.endTime - $0.startTime } ?? 0,
            isPlaying: isPlaying && timeline.isPlaying && timeline.hasFiniteTiming, isVisible: isVisible
        )
        let identity = caption.line?.id ?? caption.text
        let interval = reduceMotion ? AnimationIntensity.minimal.frameInterval : intensity.frameInterval

        TimelineView(.animation(minimumInterval: interval, paused: !shouldTick)) { _ in
            let progress = caption.line.map { timeline.lineProgress(for: $0, at: CACurrentMediaTime()) } ?? 0
            FollowLyricLine(progress: progress, width: viewport, fadeWidth: 14) {
                Text(verbatim: caption.text)
                    .font(Font(font))
                    .tracking(tracking)
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
            }
        }
        .id(identity)
        .transition(.opacity)
        .padding(.horizontal, inset)
        .frame(height: NotchGeometry.compactLyricHeight)
        .background {
            ZStack {
                Capsule().fill(Color.black.opacity(0.88))
                Capsule().fill(
                    LinearGradient(
                        colors: [palette.primary.color.opacity(0.18), .clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            }
        }
        .overlay {
            Capsule().strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.24), palette.accent.color.opacity(0.16), .white.opacity(0.08)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.5
            )
        }
        .shadow(color: .black.opacity(0.32), radius: 5, y: 2)
        .frame(maxWidth: width)
        .animation(.easeInOut(duration: 0.20), value: identity)
    }
}

struct NotchPillView: View {
    @ObservedObject var viewModel: LyricsViewModel
    @ObservedObject var state: IslandPresentation
    var onExpand: () -> Void = {}
    var onSelectTab: (NotchExpandedTab) -> Void = { _ in }

    private var playing: Bool { viewModel.playbackStatus == .playing }
    private var palette: ArtworkPalette { viewModel.artworkManager.palette }
    private var config: ThemeConfig { viewModel.themeStore.config }
    private var equalizerGradient: [Color] { [palette.primary.color, palette.accent.color] }

    var body: some View {
        VStack(spacing: NotchGeometry.compactLyricGap) {
            island
            if state.mode == .collapsed, let caption = state.compactLyric {
                CompactLyricPill(caption: caption, width: state.geometry.compactLyricFrame.width,
                                 palette: palette, timeline: viewModel.timeline, isPlaying: playing,
                                 isVisible: state.visible, intensity: config.animationIntensity)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    .allowsHitTesting(false)
            }
        }
        .animation(LL.fade, value: state.compactLyric == nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var island: some View {
        let size = state.geometry.frame(for: state.mode).size
        let shape = state.geometry.shape(for: state.mode)
        return Group {
            if state.mode == .collapsed {
                Button(action: onExpand) {
                    ears
                        .frame(height: size.height)
                        .contentShape(shape)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("展开刘海歌词岛")
            } else {
                raisedContent(width: size.width)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .background(shape.fill(Color(nsColor: .black)))
        .overlay {
            if state.mode == .expanded || state.mode == .trackBanner {
                shape.stroke(
                    LinearGradient(
                        colors: [.clear, .clear, palette.primary.color.opacity(0.18), .white.opacity(0.14)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
            }
        }
        .clipShape(shape)
    }

    private func raisedContent(width: CGFloat) -> some View {
        TimelineView(.animation(minimumInterval: config.animationIntensity.frameInterval,
                                paused: !state.visible || !playing)) { _ in
            let now = CACurrentMediaTime()
            let doc = viewModel.displayLyrics
            let lines = doc?.isSynced == true ? doc?.lines ?? [] : []
            let index = viewModel.timeline.displayLineIndex(in: lines, at: now)
            let line = index.map { lines[$0] }
            let next = state.geometry.showsNextLine
                ? index.flatMap { viewModel.timeline.nextDisplayLineIndex(in: lines, after: $0) }.map { lines[$0] }
                : nil
            VStack(spacing: 0) {
                if state.mode == .expanded || state.mode == .trackBanner {
                    Color.clear.frame(height: state.geometry.topSafePadding)
                } else if state.mode == .peek {
                    Color.clear.frame(height: state.geometry.menuHeight)
                }
                if state.mode == .expanded {
                    expanded(line, next: next, now: now, width: width - 40)
                } else if state.mode == .trackBanner {
                    trackBanner(now: now, width: width - 36)
                } else if state.mode == .peek {
                    let progress = line.map { viewModel.timeline.lineProgress(for: $0, at: now) } ?? 0
                    lyric(line, progress: progress, now: now, size: 13, width: width - 32)
                        .frame(height: 26)
                }
            }
        }
    }

    private var ears: some View {
        let earWidth = NotchGeometry.collapsedEarWidth
        let inset = NotchGeometry.collapsedFlare
        let animated = state.visible && playing && config.animationIntensity != .minimal
        let tint = palette.accent.color.opacity(playing ? 0.82 : 0.38)
        return HStack(spacing: 0) {
            artworkImage(size: 20)
                .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                .frame(width: earWidth - inset)
                .padding(.leading, inset)
            Spacer(minLength: 0)
            TimelineView(.animation(minimumInterval: max(config.animationIntensity.frameInterval, 1.0 / 30.0),
                                    paused: !animated)) { context in
                AudioEqualizerBarsView(
                    isPlaying: playing,
                    color: tint,
                    phase: animated ? context.date.timeIntervalSinceReferenceDate : 0,
                    barCount: 4,
                    maxHeight: 12,
                    organic: true
                )
                .frame(width: earWidth - inset)
                .padding(.trailing, inset)
            }
        }
    }

    private func trackBanner(now: Double, width: CGFloat) -> some View {
        let spinAngle = (playing && config.animationIntensity != .minimal)
            ? (now * 16).truncatingRemainder(dividingBy: 360)
            : 0
        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [palette.primary.color.opacity(0.55), palette.accent.color.opacity(0.12), .clear],
                            center: .center,
                            startRadius: 10,
                            endRadius: 24
                        )
                    )
                    .frame(width: 44, height: 44)
                Button(action: viewModel.openActivePlayer) {
                    artwork(size: 34, angle: spinAngle, forceDisc: true)
                        .shadow(color: palette.primary.color.opacity(0.42), radius: 6)
                }
                .buttonStyle(.plain)
                .help("打开当前音乐播放器")
                .accessibilityLabel("打开当前音乐播放器")
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.displayTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(viewModel.displayArtist)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            AudioEqualizerBarsView(
                isPlaying: playing,
                color: palette.accent.color,
                phase: playing ? now : 0,
                barCount: 4,
                maxHeight: 16,
                gradient: equalizerGradient,
                organic: true
            )
            .frame(width: 26)
        }
        .frame(width: width, height: 52)
        .padding(.top, 4)
    }

    private func expanded(_ line: LyricLine?, next: LyricLine?, now: Double, width: CGFloat) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Button(action: viewModel.openActivePlayer) {
                    artwork(size: 42, angle: 0)
                        .shadow(color: palette.primary.color.opacity(0.22), radius: 7, y: 3)
                }
                .buttonStyle(ArtworkLaunchButtonStyle(cornerRadius: 10, isCircular: false, showLaunchGlyph: true, hoverScale: 1.05))
                .help("打开当前音乐播放器")
                .accessibilityLabel("打开当前音乐播放器")
                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.displayTitle).font(.system(size: 13, weight: .semibold))
                    Text(viewModel.displayArtist).font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.55))
                }
                .lineLimit(1)
                Spacer(minLength: 2)
                control("backward.fill", "上一首", size: 13, viewModel.previousTrack)
                control(playing ? "pause.fill" : "play.fill", "播放 / 暂停", size: 16, viewModel.playPause)
                control("forward.fill", "下一首", size: 13, viewModel.nextTrack)
                Rectangle().fill(.white.opacity(0.14)).frame(width: 0.5, height: 14)
                compactLyricButton
                pinButton
                control("gearshape", "打开设置", size: 12) { viewModel.onOpenSettings?() }
            }
            Group {
                if state.activeTab == .lyrics {
                    VStack(spacing: 6) {
                        VStack(spacing: 2) {
                            let progress = line.map { viewModel.timeline.lineProgress(for: $0, at: now) } ?? 0
                            lyric(line, progress: progress, now: now, size: 15, width: width)
                            if config.showRomanization == true, let romanization = line?.romanization,
                               PlaybackTimeline.hasLyricText(romanization) {
                                secondaryLyric(romanization, progress: progress, width: width, size: 11.5, opacity: 0.76)
                            }
                            if config.showTranslation, let translation = line?.translation, PlaybackTimeline.hasLyricText(translation) {
                                secondaryLyric(translation, progress: progress, width: width, size: 11.5, opacity: 0.65)
                            }
                            if state.geometry.showsNextLine, let next {
                                secondaryLyric(next.text, progress: 0, width: width, size: 11, opacity: 0.42)
                                    .transition(.opacity)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .animation(LL.fade, value: state.geometry.showsNextLine)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            viewModel.onOpenPopover?()
                        }
                        .highPriorityGesture(
                            DragGesture(minimumDistance: 18)
                                .onEnded { value in
                                    let dx = value.translation.width
                                    let dy = value.translation.height
                                    if dx < -32 && abs(dx) > abs(dy) * 1.35 {
                                        onSelectTab(.playlist)
                                    }
                                }
                        )
                        .help("点击打开 Melo 主控面板 · 左滑查看播放列表")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("打开 Melo 主控面板")

                        NotchMiniScrubBar(
                            viewModel: viewModel,
                            state: state,
                            width: width,
                            now: now,
                            palette: palette
                        )
                    }
                    .transition(.asymmetric(
                        insertion: .move(edge: .leading).combined(with: .opacity),
                        removal: .move(edge: .leading).combined(with: .opacity)
                    ))
                } else if state.activeTab == .playlist {
                    NotchPlaylistTabView(
                        viewModel: viewModel,
                        palette: palette,
                        playing: playing,
                        now: now,
                        width: width,
                        onBackToLyrics: { onSelectTab(.lyrics) },
                        onForwardToAudio: { onSelectTab(.audio) }
                    )
                    .transition(.opacity)
                } else {
                    NotchAudioTabView(
                        viewModel: viewModel,
                        audio: viewModel.audioDeviceManager,
                        sleepTimer: viewModel.sleepTimer,
                        palette: palette,
                        width: width,
                        onBackToPlaylist: { onSelectTab(.playlist) }
                    )
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .trailing).combined(with: .opacity)
                    ))
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.86), value: state.activeTab)
        }
        .frame(width: width, height: state.geometry.expandedContentHeight - state.geometry.topSafePadding, alignment: .top)
        .overlay(alignment: .bottom) {
            expandedTabIndicator.padding(.bottom, 6)
        }
        .foregroundStyle(.white)
    }

    private var expandedTabIndicator: some View {
        HStack(spacing: 6) {
            tabIndicatorDot(.lyrics, label: "歌词")
            tabIndicatorDot(.playlist, label: "播放列表")
            tabIndicatorDot(.audio, label: "音频与音量")
        }
        .padding(.top, 1)
    }

    private func tabIndicatorDot(_ tab: NotchExpandedTab, label: String) -> some View {
        let active = state.activeTab == tab
        let hint: String = switch tab {
        case .lyrics: "切换到歌词"
        case .playlist: "切换到播放列表（左滑）"
        case .audio: "切换到音量与音频设备（再左滑）"
        }
        return Button {
            onSelectTab(tab)
        } label: {
            Capsule()
                .fill(active ? .white.opacity(0.82) : .white.opacity(0.24))
                .frame(width: active ? 16 : 5, height: 4)
                .padding(.vertical, 3)
                .padding(.horizontal, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(hint)
        .accessibilityLabel(label)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: active)
    }

    private func secondaryLyric(_ text: String, progress: Double, width: CGFloat, size: CGFloat, opacity: Double) -> some View {
        FollowLyricLine(progress: progress, width: width) {
            Text(text)
                .font(.system(size: size))
                .foregroundStyle(.white.opacity(opacity))
                .lineLimit(1)
        }
    }

    private var compactLyricButton: some View {
        let enabled = config.resolvedNotchCompactLyricEnabled
        let label = enabled ? "关闭刘海下歌词" : "打开刘海下歌词"
        return Button {
            viewModel.themeStore.config.notchCompactLyricEnabled = !enabled
        } label: {
            Image(systemName: enabled ? "captions.bubble.fill" : "captions.bubble")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(enabled ? .white : .white.opacity(0.50))
                .frame(width: 26, height: 26)
                .background(.white.opacity(enabled ? 0.18 : 0), in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(HoverHaloButtonStyle())
        .help(label)
        .accessibilityLabel(label)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: enabled)
    }

    private var pinButton: some View {
        let pinned = config.resolvedNotchIslandPinned
        let label = pinned ? "取消固定，移开鼠标后自动收起" : "固定展开刘海歌词岛"
        return Button {
            viewModel.themeStore.config.notchIslandPinned = !pinned
        } label: {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(.system(size: 13, weight: .semibold))
                .rotationEffect(.degrees(pinned ? 0 : -22))
                .foregroundStyle(pinned ? .white : .white.opacity(0.55))
                .frame(width: 26, height: 26)
                .background(.white.opacity(pinned ? 0.18 : 0), in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(HoverHaloButtonStyle())
        .help(label)
        .accessibilityLabel(label)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: pinned)
    }

    private func control(_ icon: String, _ label: String, size: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .semibold))
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonRepeatBehavior(.disabled)
        .buttonStyle(HoverHaloButtonStyle())
        .help(label)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func lyric(_ line: LyricLine?, progress: Double, now: Double, size: CGFloat, width: CGFloat) -> some View {
        if let line {
            var theme: ThemeConfig {
                var theme = config
                theme.textAlignment = .center
                theme.inactiveColor = RGBA(hex: 0xFFFFFF, alpha: 0.55)
                theme.highlightColor = RGBA(hex: 0xFFFFFF)
                theme.highlightSecondaryColor = palette.accent
                theme.enableTextShadow = false
                theme.enableTextGlow = true
                return theme
            }
            FollowLyricLine(progress: progress, width: width) {
                KaraokeTextView(line: line, currentTime: viewModel.effectivePosition(at: now),
                                progress: progress, isActive: true, font: .system(size: size, weight: .semibold),
                                config: theme, palette: palette, singleLineOnly: true)
            }
        } else {
            Text(viewModel.displayTitle).font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white.opacity(0.80)).lineLimit(1).minimumScaleFactor(0.78)
        }
    }

    private func artworkImage(size: CGFloat) -> some View {
        Group {
            if let image = viewModel.artworkManager.currentImage {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                palette.primary.color.overlay {
                    Image(systemName: "music.note").font(.system(size: size / 2, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
    }

    private func artwork(size: CGFloat, angle: Double, forceDisc: Bool = false) -> some View {
        let isDisc = forceDisc || size <= 22
        return artworkImage(size: size)
        .clipShape(isDisc ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 10, style: .continuous)))
        .overlay {
            if isDisc {
                Circle().strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
            }
        }
        .rotationEffect(.degrees(isDisc ? angle : 0))
    }
}

/// Interactive playlist tab inside the expanded notch island (reached by swiping left on the lyrics/time region).
private struct NotchPlaylistTabView: View {
    @ObservedObject var viewModel: LyricsViewModel
    let palette: ArtworkPalette
    let playing: Bool
    let now: Double
    let width: CGFloat
    let onBackToLyrics: () -> Void
    let onForwardToAudio: () -> Void

    @State private var hoveredID: String?

    private var playlist: PlaylistState { viewModel.playlistState }
    private var title: String {
        guard playlist.isLiveQueue, !viewModel.isDemoMode, playlist.title != "当前队列" else { return playlist.title }
        return "播放列表 · \(viewModel.displayText(playlist.title))"
    }
    private var listHeight: CGFloat { playlist.subtitle == nil ? 142 : 122 }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Button(action: onBackToLyrics) {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("歌词")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.68))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.white.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("返回歌词（向右滑动）")

                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if !playlist.entries.isEmpty {
                    Text("\(playlist.totalCount) 首").fixedSize()
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                }

                Spacer(minLength: 4)

                Button {
                    viewModel.refreshPlaylist()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.60))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoverHaloButtonStyle())
                .help("刷新播放列表")
            }
            .frame(height: 20)

            if let subtitle = playlist.subtitle {
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 14, alignment: .leading)
            }

            if playlist.isLoading && playlist.entries.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    ProgressView()
                        .controlSize(.small)
                        .colorScheme(.dark)
                    Text("正在读取播放列表…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                }
                .frame(height: listHeight)
            } else if playlist.entries.isEmpty {
                VStack(spacing: 5) {
                    Spacer()
                    Image(systemName: "music.note.list")
                        .font(.system(size: 18, weight: .light))
                        .foregroundStyle(.white.opacity(0.35))
                    Text("暂无可切换曲目")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.68))
                    Text("播放歌曲后会自动记录，Apple Music 可直接读取当前列表")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.42))
                        .lineLimit(1)
                    Spacer()
                }
                .frame(height: listHeight)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 3) {
                            ForEach(Array(playlist.entries.enumerated()), id: \.element.id) { index, entry in
                                playlistRow(entry: entry, index: index)
                                    .id(entry.id)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .frame(height: listHeight)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black, location: 0.08),
                                .init(color: .black, location: 0.90),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .task(id: viewModel.currentPlaylistEntryID) {
                        guard let currentID = viewModel.currentPlaylistEntryID else { return }
                        proxy.scrollTo(currentID, anchor: .center)
                    }
                }
            }
        }
        .frame(width: width)
        .simultaneousGesture(
            DragGesture(minimumDistance: 28)
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    if abs(dx) > abs(dy) * 1.5 {
                        if dx > 38 {
                            onBackToLyrics()
                        } else if dx < -38 {
                            onForwardToAudio()
                        }
                    }
                }
        )
    }

    private func playlistRow(entry: PlaylistEntry, index: Int) -> some View {
        let isCurrent = entry.id == viewModel.currentPlaylistEntryID
        let isHovered = hoveredID == entry.id
        return Button {
            viewModel.selectPlaylistEntry(entry)
        } label: {
            HStack(spacing: 8) {
                Group {
                    if isCurrent {
                        AudioEqualizerBarsView(
                            isPlaying: playing,
                            color: palette.accent.color,
                            phase: playing ? now : 0,
                            barCount: 3,
                            maxHeight: 11,
                            organic: true
                        )
                    } else if isHovered {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.90))
                    } else {
                        Text(String(format: "%02d", entry.appleMusicPlaylistIndex ?? index + 1))
                            .lineLimit(1).minimumScaleFactor(0.72)
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.36))
                    }
                }
                .frame(width: playlist.totalCount > 99 ? 30 : 18, alignment: .center)

                VStack(alignment: .leading, spacing: 1) {
                    Text(viewModel.displayText(entry.title))
                        .font(.system(size: 12, weight: isCurrent ? .semibold : .medium))
                        .foregroundStyle(isCurrent ? .white : .white.opacity(isHovered ? 0.96 : 0.80))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if !entry.artist.isEmpty {
                        Text(viewModel.displayText(entry.artist))
                            .font(.system(size: 10))
                            .foregroundStyle(isCurrent ? palette.accent.color.opacity(0.88) : .white.opacity(0.46))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if entry.duration > 0 {
                    Text(NotchIslandPolicy.formatTime(entry.duration))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(isCurrent ? 0.72 : 0.40))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background {
                if isCurrent {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.white.opacity(0.11))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(palette.accent.color.opacity(0.35), lineWidth: 0.5)
                        )
                } else if isHovered {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.white.opacity(0.07))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredID = entry.id
            } else if hoveredID == entry.id {
                hoveredID = nil
            }
        }
        .help(isCurrent ? "正在播放" : (entry.canDirectSwitch ? "点击切换到这首歌" : "点击打开播放器"))
    }
}

/// Interactive audio volume + CoreAudio output device switcher tab inside the expanded notch island.
private struct NotchAudioTabView: View {
    @ObservedObject var viewModel: LyricsViewModel
    @ObservedObject var audio: AudioDeviceManager
    @ObservedObject var sleepTimer: SleepTimerController
    let palette: ArtworkPalette
    let width: CGFloat
    let onBackToPlaylist: () -> Void

    @State private var hoveredDeviceID: UInt32?

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 6) {
                Button(action: onBackToPlaylist) {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("列表")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.68))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.white.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("返回播放列表（向右滑动）")

                Text("音量与输出设备")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))

                Spacer(minLength: 4)

                Button {
                    viewModel.cycleQuickSleepTimer()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: sleepTimer.isActive ? "moon.zzz.fill" : "moon.zzz")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(sleepTimer.badgeText ?? "定时")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                    }
                    .foregroundStyle(sleepTimer.isActive ? palette.accent.color : .white.opacity(0.66))
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(
                        sleepTimer.isActive ? palette.accent.color.opacity(0.18) : .white.opacity(0.09),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .help(sleepTimer.isActive ? "睡眠定时中 · 点击切换或关闭" : "点击快速开启 15 分钟睡眠定时")

                Text(audio.volumeLabel)
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(audio.isMuted ? .orange : palette.accent.color)
            }
            .frame(height: 20)

            // Tactile system volume bar
            HStack(spacing: 8) {
                Button {
                    audio.toggleMute()
                } label: {
                    Image(systemName: audio.volumeSymbolName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(audio.isMuted ? .orange : .white.opacity(0.88))
                        .frame(width: 24, height: 22)
                        .background(.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(HoverHaloButtonStyle())
                .disabled(!audio.supportsMuteControl)
                .opacity(audio.supportsMuteControl ? 1 : 0.45)
                .help(audio.isMuted ? "取消静音" : "静音")

                let deviceID = audio.defaultOutputDeviceID
                NotchVolumeSlider(
                    value: Binding(
                        get: { audio.isMuted ? 0 : audio.volume },
                        set: { audio.setSliderVolume($0, deviceID: deviceID) }
                    ),
                    palette: palette,
                    disabled: !audio.supportsVolumeControl
                )
                .id(deviceID)
            }
            .frame(height: 22)

            // Scrollable audio output device list
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 3) {
                    ForEach(audio.outputDevices) { device in
                        let hovered = hoveredDeviceID == device.id
                        Button {
                            audio.selectOutputDevice(device.id)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: device.symbolName)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(device.isDefault ? palette.accent.color : .white.opacity(0.70))
                                    .frame(width: 18)

                                Text(device.name)
                                    .font(.system(size: 12, weight: device.isDefault ? .semibold : .regular))
                                    .foregroundStyle(device.isDefault ? .white : .white.opacity(hovered ? 0.95 : 0.78))
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Spacer(minLength: 4)

                                if device.isDefault {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(palette.accent.color)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background {
                                if device.isDefault {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(.white.opacity(0.11))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(palette.accent.color.opacity(0.35), lineWidth: 0.5)
                                        )
                                } else if hovered {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(.white.opacity(0.07))
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            if inside { hoveredDeviceID = device.id }
                            else if hoveredDeviceID == device.id { hoveredDeviceID = nil }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(height: 78)
            .overlay {
                if audio.outputDevices.isEmpty {
                    Label("未找到输出设备", systemImage: "speaker.slash")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                }
            }
        }
        .frame(width: width)
        .simultaneousGesture(
            DragGesture(minimumDistance: 28)
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    // Leave the volume row's horizontal drags to the slider.
                    guard !(27...49).contains(value.startLocation.y) else { return }
                    if dx > 38 && abs(dx) > abs(dy) * 1.5 {
                        onBackToPlaylist()
                    }
                }
        )
    }
}

private struct NotchVolumeSlider: View {
    @Binding var value: Double
    let palette: ArtworkPalette
    let disabled: Bool
    @State private var isHovering = false
    @GestureState private var dragValue: Double?
    @State private var lastWrite: TimeInterval = 0

    var body: some View {
        GeometryReader { geometry in
            let w = max(1, geometry.size.width)
            let clamped = min(max(dragValue ?? value, 0), 1)
            let fillW = w * clamped
            let barH: CGFloat = isHovering ? 6 : 4.5

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.18))
                    .frame(height: barH)

                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [palette.primary.color, palette.accent.color],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: fillW, height: barH)

                if !disabled {
                    Circle()
                        .fill(.white)
                        .frame(width: isHovering ? 11 : 8, height: isHovering ? 11 : 8)
                        .shadow(color: palette.accent.color.opacity(0.6), radius: 3)
                        .offset(x: min(max(fillW - (isHovering ? 5.5 : 4), 0), max(0, w - (isHovering ? 11 : 8))))
                }
            }
            .frame(height: 18, alignment: .leading)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragValue) { gesture, drag, _ in
                        if !disabled { drag = gesture.location.x / w }
                    }
                    .onChanged { gesture in
                        let now = CACurrentMediaTime()
                        guard !disabled, now - lastWrite >= 1.0 / 60 else { return }
                        lastWrite = now
                        value = min(max(gesture.location.x / w, 0), 1)
                    }
                    .onEnded { gesture in
                        guard !disabled else { return }
                        let final = min(max(gesture.location.x / w, 0), 1)
                        if final != value { value = final }
                    }
            )
            .animation(LL.fade, value: isHovering)
        }
        .frame(height: 18)
        .opacity(disabled ? 0.45 : 1)
    }
}
