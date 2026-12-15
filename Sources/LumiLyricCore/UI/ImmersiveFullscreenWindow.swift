import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor
public final class ImmersiveVisibilityState: ObservableObject {
    @Published public var isVisible: Bool = false

    public init(isVisible: Bool = false) {
        self.isVisible = isVisible
    }
}

private final class ImmersiveBorderlessWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
public final class ImmersiveFullscreenController: NSObject, NSWindowDelegate {
    private let viewModel: LyricsViewModel
    private let visibilityState = ImmersiveVisibilityState()
    private var window: NSWindow?
    private var keyMonitor: Any?
    private var screenObserver: AnyCancellable?
    private var exclusionObserver: AnyCancellable?
    private var visibilityGeneration: UInt64 = 0

    public init(viewModel: LyricsViewModel) {
        self.viewModel = viewModel
        super.init()
        exclusionObserver = viewModel.$isSuppressedByExcludedApp.removeDuplicates()
            .sink { [weak self] excluded in
                guard let self, excluded, self.window?.isVisible == true else { return }
                self.hide(immediately: true)
            }
    }

    public var isVisible: Bool {
        visibilityState.isVisible
    }

    public func toggle() {
        if visibilityState.isVisible {
            hide()
        } else {
            show()
        }
    }

    public func show() {
        guard !viewModel.isSuppressedByExcludedApp else { return }
        visibilityGeneration &+= 1
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let targetScreen else { return }

        let win = ensureWindow(for: targetScreen)
        win.setFrame(targetScreen.frame, display: true)

        NSApp.activate(ignoringOtherApps: true)
        visibilityState.isVisible = true
        viewModel.isImmersiveModeActive = true
        installKeyMonitor()
        observeScreenChanges()

        win.alphaValue = 0
        win.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.26
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            win.animator().alphaValue = 1
        }
    }

    public func hide(immediately: Bool = false) {
        visibilityGeneration &+= 1
        let generation = visibilityGeneration
        removeKeyMonitor()
        screenObserver?.cancel()
        screenObserver = nil
        visibilityState.isVisible = false
        viewModel.isImmersiveModeActive = false

        guard let win = window, win.isVisible else { return }
        if immediately {
            win.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            win.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak win] in
            Task { @MainActor in
                guard let self, self.visibilityGeneration == generation, !self.isVisible,
                      let win, self.window === win else { return }
                win.orderOut(nil)
                win.alphaValue = 1
            }
        })
    }

    public func shutdown() {
        hide(immediately: true)
        window?.close()
        window = nil
    }

    public func windowWillClose(_ notification: Notification) {
        visibilityGeneration &+= 1
        removeKeyMonitor()
        screenObserver?.cancel()
        screenObserver = nil
        visibilityState.isVisible = false
        viewModel.isImmersiveModeActive = false
    }

    private func ensureWindow(for screen: NSScreen) -> NSWindow {
        if let existing = window {
            return existing
        }
        let win = ImmersiveBorderlessWindow(
            contentRect: screen.frame,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "LumiLyric 全屏沉浸歌词"
        win.isOpaque = true
        win.backgroundColor = .black
        win.hasShadow = false
        win.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        win.isReleasedWhenClosed = false
        win.delegate = self

        let rootView = ImmersiveFullscreenView(
            viewModel: viewModel,
            visibilityState: visibilityState,
            onClose: { [weak self] in self?.hide() }
        )
        win.contentViewController = NSHostingController(rootView: rootView)
        window = win
        return win
    }

    private func observeScreenChanges() {
        screenObserver?.cancel()
        screenObserver = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.visibilityState.isVisible,
                      let win = self.window,
                      let screen = win.screen ?? NSScreen.main else { return }
                win.setFrame(screen.frame, display: true)
            }
    }

    static func acceptsShortcut(keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags, isRepeat: Bool) -> Bool {
        let flags = modifiers.intersection([.command, .control, .option, .shift])
        if !flags.isEmpty {
            return flags == .command && characters?.lowercased() == "w" && !isRepeat
        }
        return !isRepeat || keyCode == 125 || keyCode == 126
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.visibilityState.isVisible,
                  let win = self.window, event.window === win else {
                return event
            }
            guard Self.acceptsShortcut(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                       modifiers: event.modifierFlags, isRepeat: event.isARepeat) else { return event }
            if event.modifierFlags.contains(.command) {
                self.hide()
                return nil
            }
            switch event.keyCode {
            case 53: // Esc
                self.hide()
                return nil
            case 49: // Space
                self.viewModel.playPause()
                return nil
            case 123: // Left arrow
                self.viewModel.previousTrack()
                return nil
            case 124: // Right arrow
                self.viewModel.nextTrack()
                return nil
            case 126: // Up arrow
                self.viewModel.audioDeviceManager.adjustVolume(by: 0.06)
                return nil
            case 125: // Down arrow
                self.viewModel.audioDeviceManager.adjustVolume(by: -0.06)
                return nil
            default:
                if let ch = event.charactersIgnoringModifiers?.lowercased() {
                    if ch == "t" {
                        self.viewModel.themeStore.config.showTranslation.toggle()
                        return nil
                    } else if ch == "c" {
                        _ = self.viewModel.copyCurrentLyricLine(includeAttribution: true)
                        return nil
                    } else if ch == "f" {
                        self.hide()
                        return nil
                    }
                }
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}

// MARK: - Theatre Full-Screen Lyrics View

public struct ImmersiveFullscreenView: View {
    @ObservedObject var viewModel: LyricsViewModel
    @ObservedObject var visibilityState: ImmersiveVisibilityState
    let onClose: () -> Void

    @State private var hoveredLineID: String?
    @State private var isHoveringExit = false

    private var config: ThemeConfig { viewModel.themeStore.config }
    private var palette: ArtworkPalette { viewModel.artworkManager.palette }
    private var playing: Bool { viewModel.playbackStatus == .playing }
    private var shouldTick: Bool {
        visibilityState.isVisible && playing
    }

    private var stageKaraokeConfig: ThemeConfig {
        var c = ThemeConfig.preset(.appleMusicGlass)
        c.animationIntensity = config.animationIntensity
        c.textAlignment = .leading
        c.useArtworkAccent = false
        c.highlightColor = RGBA(hex: 0xFFFFFF, alpha: 1.0)
        c.highlightSecondaryColor = RGBA(hex: 0xE6ECFF, alpha: 0.98)
        c.inactiveColor = RGBA(hex: 0xFFFFFF, alpha: 0.36)
        c.enableTextGlow = true
        c.enableTextShadow = true
        c.enableTextStroke = false
        c.isLightSurface = false
        return c
    }

    public var body: some View {
        GeometryReader { geo in
            let leftWidth = min(max(geo.size.width * 0.36, 320), 440)
            let horizontalPad = max(48, geo.size.width * 0.06)

            ZStack {
                backdropLayer(size: geo.size)

                HStack(alignment: .center, spacing: max(40, geo.size.width * 0.055)) {
                    leftMediaColumn(width: leftWidth)
                    rightLyricsColumn
                }
                .padding(.horizontal, horizontalPad)
                .padding(.vertical, 54)
                .frame(width: geo.size.width, height: geo.size.height)

                // Top-right exit button & top-center transient status
                VStack {
                    ZStack {
                        if let toast = viewModel.statusMessage {
                            Text(toast)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.white.opacity(0.94))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(0.20), lineWidth: 0.5))
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }

                        HStack {
                            Spacer()
                            Button(action: onClose) {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                                        .font(.system(size: 11.5, weight: .semibold))
                                    Text("退出沉浸")
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text("Esc")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.68))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                }
                                .foregroundStyle(.white.opacity(isHoveringExit ? 0.98 : 0.78))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7.5)
                                .background(.white.opacity(isHoveringExit ? 0.18 : 0.10), in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(isHoveringExit ? 0.30 : 0.16), lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                            .onHover { isHoveringExit = $0 }
                            .animation(LL.fade, value: isHoveringExit)
                            .help("退出全屏沉浸歌词（Esc 或 ⌃⌥F）")
                        }
                    }
                    .padding(.horizontal, 34)
                    .padding(.top, 42)
                    Spacer()
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
        .animation(LL.fade, value: viewModel.statusMessage)
    }

    private func backdropLayer(size: CGSize) -> some View {
        ZStack {
            Color(red: 0.04, green: 0.05, blue: 0.08)

            if let artwork = viewModel.artworkManager.currentImage {
                Image(nsImage: artwork)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(1.25)
                    .blur(radius: 90)
                    .saturation(1.45)
                    .opacity(0.55)
            }

            FluidAuroraBackground(
                palette: palette,
                animating: shouldTick && config.animationIntensity != .minimal,
                intensity: 0.65
            )
            .equatable()
            .frame(width: size.width, height: size.height)
            .blendMode(.plusLighter)

            RadialGradient(
                colors: [.black.opacity(0.20), .black.opacity(0.68)],
                center: .center,
                startRadius: 120,
                endRadius: max(size.width, size.height) * 0.75
            )
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .animation(.easeInOut(duration: 0.9), value: viewModel.currentTrack?.id)
    }

    private func leftMediaColumn(width: CGFloat) -> some View {
        let artSize = min(width - 28, 310)
        return VStack(alignment: .leading, spacing: 20) {
            Spacer(minLength: 0)

            // Hero Album Artwork (click opens active music player)
            Button {
                viewModel.openActivePlayer()
                onClose()
            } label: {
                Group {
                    if let img = viewModel.artworkManager.currentImage {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            LinearGradient(
                                colors: [palette.primary.color.opacity(0.55), palette.secondary.color.opacity(0.4)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            Image(systemName: "music.note")
                                .font(.system(size: 64, weight: .light))
                                .foregroundStyle(.white.opacity(0.70))
                        }
                    }
                }
                .frame(width: artSize, height: artSize)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(.white.opacity(0.20), lineWidth: 0.75)
                )
                .shadow(color: palette.primary.color.opacity(playing ? 0.50 : 0.22), radius: playing ? 36 : 18, y: 18)
                .scaleEffect(playing ? 1.0 : 0.94)
                .animation(LL.island, value: playing)
            }
            .buttonStyle(ArtworkLaunchButtonStyle(cornerRadius: 22, isCircular: false, showLaunchGlyph: true, hoverScale: 1.02))
            .help("点击打开当前音乐播放器")

            // Song Metadata
            VStack(alignment: .leading, spacing: 5) {
                Text(viewModel.displayTitle.isEmpty ? "暂无正在播放的音乐" : viewModel.displayTitle)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Text(viewModel.displaySubtitle.isEmpty ? "打开 Spotify、Apple Music 或网易云音乐开始播放" : viewModel.displaySubtitle)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white.opacity(0.64))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: artSize, alignment: .leading)

            // Interactive Scrub Bar
            ImmersiveScrubBar(viewModel: viewModel, shouldTick: shouldTick, palette: palette)
                .frame(width: artSize)

            // Full Transport Row
            HStack(spacing: 24) {
                Button(action: viewModel.toggleShuffle) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(viewModel.isShuffling ? palette.accent.color : .white.opacity(viewModel.supportsPlaybackModes ? 0.56 : 0.24))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(HoverHaloButtonStyle())
                .disabled(!viewModel.supportsPlaybackModes)

                Button(action: viewModel.previousTrack) {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(HoverHaloButtonStyle())

                Button(action: viewModel.playPause) {
                    ZStack {
                        Circle()
                            .fill(.white)
                            .frame(width: 56, height: 56)
                            .shadow(color: .black.opacity(0.32), radius: 14, y: 6)
                        Image(systemName: playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.black)
                            .offset(x: playing ? 0 : 1.5)
                    }
                }
                .buttonStyle(.plain)

                Button(action: viewModel.nextTrack) {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(HoverHaloButtonStyle())

                Button(action: viewModel.cycleRepeat) {
                    Image(systemName: viewModel.repeatMode == .one ? "repeat.1" : "repeat")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(viewModel.repeatMode != .off ? palette.accent.color : .white.opacity(viewModel.supportsPlaybackModes ? 0.56 : 0.24))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(HoverHaloButtonStyle())
                .disabled(!viewModel.supportsPlaybackModes)
            }
            .frame(width: artSize, alignment: .center)

            // Subtle Quick Utility Pills
            HStack(spacing: 8) {
                immersiveChip(
                    icon: "captions.bubble",
                    title: config.showTranslation ? "双语开" : "双语关",
                    active: config.showTranslation
                ) {
                    viewModel.themeStore.config.showTranslation.toggle()
                }

                immersiveChip(
                    icon: viewModel.sleepTimer.isActive ? "moon.zzz.fill" : "moon.zzz",
                    title: viewModel.sleepTimer.badgeText ?? "定时",
                    active: viewModel.sleepTimer.isActive
                ) {
                    viewModel.cycleQuickSleepTimer()
                }

                immersiveChip(icon: "doc.on.doc", title: "复制", active: false) {
                    _ = viewModel.copyCurrentLyricLine(includeAttribution: true)
                }

                immersiveChip(icon: "square.and.arrow.up", title: "海报", active: false) {
                    onClose()
                    LyricShareCardExporter.present(viewModel: viewModel, index: nil)
                }
            }
            .frame(width: artSize, alignment: .leading)

            Spacer(minLength: 0)
        }
        .frame(width: width, alignment: .leading)
    }

    private func immersiveChip(icon: String, title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            }
            .foregroundStyle(active ? palette.accent.color : .white.opacity(0.72))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(active ? palette.accent.color.opacity(0.18) : .white.opacity(0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(active ? palette.accent.color.opacity(0.42) : .white.opacity(0.12), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    private var rightLyricsColumn: some View {
        TimelineView(.animation(minimumInterval: config.animationIntensity.frameInterval, paused: !shouldTick)) { _ in
            let now = CACurrentMediaTime()
            let doc = viewModel.displayLyrics
            let lines = doc?.lines ?? []
            let isSynced = doc?.isSynced ?? true
            let activeIdx = isSynced ? viewModel.timeline.displayLineIndex(in: lines, at: now) : nil
            let effectivePos = viewModel.effectivePosition(at: now)

            if lines.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: viewModel.isLoadingLyrics ? "waveform" : "text.quote")
                        .font(.system(size: 38, weight: .light))
                        .foregroundStyle(.white.opacity(0.32))
                    Text(viewModel.isLoadingLyrics ? "正在匹配同步歌词…" : "暂无可显示的同步歌词")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                    if !viewModel.isDemoMode && viewModel.currentTrack == nil {
                        Button("开启演示模式预览沉浸歌词") {
                            viewModel.isDemoMode = true
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .padding(.top, 6)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 26) {
                            ForEach(Array(lines.enumerated()), id: \.element.id) { idx, line in
                                let isCurrent = isSynced && (idx == activeIdx)
                                let hovered = hoveredLineID == line.id
                                let distance = activeIdx.map { abs(idx - $0) } ?? 0
                                let blurRadius: CGFloat = {
                                    guard isSynced && !isCurrent && !hovered else { return 0 }
                                    return LyricDepthTreatment.radius(min(CGFloat(distance) * 1.15, 3.2), intensity: config.animationIntensity, focused: false)
                                }()
                                let lineOpacity: Double = {
                                    if isCurrent { return 1.0 }
                                    if hovered { return 0.90 }
                                    if !isSynced { return 0.85 }
                                    return max(0.18, 0.44 - Double(distance) * 0.06)
                                }()
                                let progress = isCurrent ? viewModel.timeline.lineProgress(for: line, at: now) : (activeIdx.map { idx < $0 ? 1.0 : 0.0 } ?? 0.0)

                                Button {
                                    guard isSynced else { return }
                                    viewModel.seek(to: max(0, line.startTime - viewModel.currentOffset))
                                } label: {
                                    VStack(alignment: .leading, spacing: 7) {
                                        if isCurrent {
                                            KaraokeTextView(
                                                line: line,
                                                currentTime: effectivePos,
                                                progress: progress,
                                                isActive: true,
                                                font: .system(size: 34, weight: .bold),
                                                config: stageKaraokeConfig,
                                                palette: palette
                                            )
                                        } else {
                                            Text(line.text)
                                                .font(.system(size: 28, weight: .bold))
                                                .foregroundStyle(.white.opacity(lineOpacity))
                                                .multilineTextAlignment(.leading)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }

                                        if config.showRomanization == true, let rom = line.romanization, !rom.isEmpty {
                                            Text(rom)
                                                .font(.system(size: isCurrent ? 17 : 15, weight: .medium))
                                                .foregroundStyle(.white.opacity(isCurrent ? 0.80 : lineOpacity * 0.85))
                                                .fixedSize(horizontal: false, vertical: true)
                                        }

                                        if config.showTranslation, let trans = line.translation, !trans.isEmpty {
                                            Text(trans)
                                                .font(.system(size: isCurrent ? 20 : 17, weight: .medium))
                                                .foregroundStyle(.white.opacity(isCurrent ? 0.78 : lineOpacity * 0.80))
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 10)
                                    .background(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .fill(hovered ? .white.opacity(0.08) : .clear)
                                    )
                                    .blur(radius: blurRadius)
                                    .scaleEffect(isCurrent ? 1.02 : 1.0, anchor: .leading)
                                    .animation(.spring(response: 0.45, dampingFraction: 0.84), value: isCurrent)
                                    .animation(LL.fade, value: hovered)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .onHover { inside in
                                    if inside { hoveredLineID = line.id }
                                    else if hoveredLineID == line.id { hoveredLineID = nil }
                                }
                                .id(line.id)
                            }
                        }
                        .padding(.vertical, 180)
                    }
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black, location: 0.14),
                                .init(color: .black, location: 0.84),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .onChange(of: activeIdx, initial: true) { _, newIdx in
                        guard let newIdx, lines.indices.contains(newIdx) else { return }
                        withAnimation(.spring(response: 0.55, dampingFraction: 0.86)) {
                            proxy.scrollTo(lines[newIdx].id, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ImmersiveScrubBar: View {
    @ObservedObject var viewModel: LyricsViewModel
    let shouldTick: Bool
    let palette: ArtworkPalette

    @State private var isHovering = false
    @State private var isScrubbing = false
    @State private var scrubFraction: Double = 0

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.25, paused: !shouldTick)) { _ in
            let now = CACurrentMediaTime()
            let duration = max(1, max(viewModel.timeline.duration, viewModel.currentTrack?.duration ?? 1))
            let rawPos = min(max(viewModel.rawPosition(at: now), 0), duration)
            let fraction = isScrubbing ? scrubFraction : (rawPos / duration)
            let clamped = min(max(fraction, 0), 1)
            let expanded = isHovering || isScrubbing

            VStack(spacing: 6) {
                GeometryReader { geo in
                    let w = max(1, geo.size.width)
                    let filledW = w * clamped
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(.white.opacity(0.20))
                            .frame(height: expanded ? 7 : 5)
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [.white, palette.accent.color],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: filledW, height: expanded ? 7 : 5)
                        if expanded {
                            Circle()
                                .fill(.white)
                                .frame(width: 12, height: 12)
                                .shadow(color: palette.accent.color.opacity(0.65), radius: 5)
                                .offset(x: min(max(filledW - 6, 0), max(0, w - 12)))
                        }
                    }
                    .frame(height: 16)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                isScrubbing = true
                                scrubFraction = min(max(value.location.x / w, 0), 1)
                            }
                            .onEnded { value in
                                let finalFrac = min(max(value.location.x / w, 0), 1)
                                scrubFraction = finalFrac
                                isScrubbing = false
                                viewModel.seek(to: finalFrac * duration)
                            }
                    )
                }
                .frame(height: 16)
                .onHover { isHovering = $0 }
                .animation(LL.fade, value: expanded)

                HStack {
                    Text(NotchIslandPolicy.formatTime(clamped * duration))
                    Spacer()
                    Text("-\(NotchIslandPolicy.formatTime(max(0, duration - clamped * duration)))")
                }
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
            }
        }
    }
}
