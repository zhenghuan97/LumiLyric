import AppKit
import ApplicationServices
import Combine
import QuartzCore
import SwiftUI

public typealias SettingsTab = SettingsSection

public enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    case appearance
    case style
    case position
    case lyrics
    case quotes
    case listeningStats
    case meloSync
    case general

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .appearance: return "外观"
        case .style: return "歌词样式"
        case .position: return "显示位置"
        case .lyrics: return "歌词与同步"
        case .quotes: return "金句本"
        case .listeningStats: return "听歌统计"
        case .meloSync: return "多端同步"
        case .general: return "通用"
        }
    }

    var icon: String {
        switch self {
        case .appearance: return "paintpalette.fill"
        case .style: return "textformat"
        case .position: return "macwindow"
        case .lyrics: return "music.note.list"
        case .quotes: return "bookmark.fill"
        case .listeningStats: return "chart.bar.xaxis"
        case .meloSync: return "arrow.triangle.2.circlepath.icloud.fill"
        case .general: return "gearshape.fill"
        }
    }

    var badgeColor: Color {
        switch self {
        case .appearance: return Color(red: 1.0, green: 0.176, blue: 0.333) // #FF2D55
        case .style: return Color(red: 0.345, green: 0.337, blue: 0.839)      // #5856D6
        case .position: return Color(red: 0.0, green: 0.478, blue: 1.0)       // #007AFF
        case .lyrics: return Color(red: 1.0, green: 0.584, blue: 0.0)         // #FF9500
        case .quotes: return Color(red: 0.95, green: 0.36, blue: 0.52)        // warm rose
        case .listeningStats: return .indigo
        case .meloSync: return .blue
        case .general: return Color(red: 0.557, green: 0.557, blue: 0.576)    // #8E8E93
        }
    }

    var forcesEnglishSymbolLocale: Bool {
        self == .style
    }
}

@MainActor
public final class SettingsVisibilityState: ObservableObject {
    @Published public var isVisible: Bool = false
    public init(isVisible: Bool = false) {
        self.isVisible = isVisible
    }
}

@MainActor
public final class SettingsNavigationState: ObservableObject {
    @Published var searchFocusRequest = 0
    @Published public var selection: SettingsSection
    public init(selection: SettingsSection = .appearance) {
        self.selection = selection
    }
}

@MainActor
public final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let viewModel: LyricsViewModel
    private let visibilityState = SettingsVisibilityState()
    private let navigationState = SettingsNavigationState()
    private let onResetFloatingPosition: () -> Void
    private var window: NSWindow?
    private var cancellables = Set<AnyCancellable>()

    public init(viewModel: LyricsViewModel, onResetFloatingPosition: @escaping () -> Void) {
        self.viewModel = viewModel
        self.onResetFloatingPosition = onResetFloatingPosition
        super.init()
        observeAppVisibility()
    }

    public func showWindow(sectionRawValue: String? = nil) {
        NSApp.activate(ignoringOtherApps: true)
        let win = prepareWindow(sectionRawValue: sectionRawValue)
        if win.isMiniaturized { win.deminiaturize(nil) }
        win.makeKeyAndOrderFront(nil)
        refreshVisibility()
    }

    /// Route both initial and subsequent navigation before the window comes onscreen.
    func prepareWindow(sectionRawValue: String?) -> NSWindow {
        if sectionRawValue == "lyrics-search" {
            navigationState.selection = .lyrics
            navigationState.searchFocusRequest += 1
        }
        if let raw = sectionRawValue, let target = SettingsSection(rawValue: raw) {
            navigationState.selection = target
        }

        if let window { return window }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Melo 设置"
        win.titlebarAppearsTransparent = true
        win.toolbarStyle = .unified
        win.minSize = NSSize(width: 720, height: 500)
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self

        let rootView = SettingsRootView(
            viewModel: viewModel,
            visibilityState: visibilityState,
            navigationState: navigationState,
            onResetFloatingPosition: onResetFloatingPosition
        )
        win.contentViewController = NSHostingController(rootView: rootView)
        win.setContentSize(NSSize(width: 760, height: 540))
        win.center()
        self.window = win

        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: win)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshVisibility() }
            .store(in: &cancellables)

        return win
    }

    public func closeWindow() {
        visibilityState.isVisible = false
        window?.close()
    }

    public func windowWillClose(_ notification: Notification) {
        visibilityState.isVisible = false
    }

    public func windowDidMiniaturize(_ notification: Notification) {
        visibilityState.isVisible = false
    }

    public func windowDidDeminiaturize(_ notification: Notification) {
        refreshVisibility()
    }

    private func observeAppVisibility() {
        NotificationCenter.default.publisher(for: NSApplication.didHideNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.visibilityState.isVisible = false }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshVisibility() }
            .store(in: &cancellables)
    }

    private func refreshVisibility() {
        guard let win = window else {
            visibilityState.isVisible = false
            return
        }
        let active = win.isVisible && !win.isMiniaturized && win.occlusionState.contains(.visible) && !NSApp.isHidden
        if visibilityState.isVisible != active {
            visibilityState.isVisible = active
        }
    }
}

// MARK: - Root Settings View (Sequoia / Alcove Native Style)

public struct SettingsRootView: View {
    @ObservedObject var viewModel: LyricsViewModel
    @ObservedObject var visibilityState: SettingsVisibilityState
    @ObservedObject var navigationState: SettingsNavigationState
    let onResetFloatingPosition: () -> Void

    @State private var searchTitle = ""
    @State private var searchArtist = ""
    @State private var quoteSearchQuery = ""
    @State private var confirmingClearQuotes = false
    @FocusState private var searchTitleFocused: Bool
    @State private var installedFonts: [String] = ThemeStore.installedFontFamilies
    @State private var accessibilityTrusted = AXIsProcessTrusted()

    public init(
        viewModel: LyricsViewModel,
        visibilityState: SettingsVisibilityState,
        navigationState: SettingsNavigationState,
        onResetFloatingPosition: @escaping () -> Void = {}
    ) {
        self.viewModel = viewModel
        self.visibilityState = visibilityState
        self.navigationState = navigationState
        self.onResetFloatingPosition = onResetFloatingPosition
    }

    private var configBinding: Binding<ThemeConfig> {
        Binding(
            get: { viewModel.themeStore.config },
            set: { viewModel.themeStore.config = $0 }
        )
    }

    private var config: ThemeConfig { viewModel.themeStore.config }

    private func option(_ keyPath: WritableKeyPath<ThemeConfig, Bool?>, default defaultValue: Bool) -> Binding<Bool> {
        Binding(get: { config[keyPath: keyPath] ?? defaultValue },
                set: { configBinding.wrappedValue[keyPath: keyPath] = $0 })
    }

    private func fillSearchFields() {
        searchTitle = viewModel.currentTrack?.title ?? ""
        searchArtist = viewModel.currentTrack?.artist ?? ""
    }

    private func consumeSearchFocus() {
        guard navigationState.searchFocusRequest > 0 else { return }
        searchTitleFocused = true
        navigationState.searchFocusRequest = 0
    }

    private func runManualSearch() {
        viewModel.searchLyricsManually(title: searchTitle, artist: searchArtist)
    }

    public var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $navigationState.selection) { section in
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(section.badgeColor)
                            .frame(width: 20, height: 20)
                        Group {
                            if section.forcesEnglishSymbolLocale {
                                Image(systemName: section.icon)
                                    .environment(\.locale, Locale(identifier: "en"))
                            } else {
                                Image(systemName: section.icon)
                            }
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                    }
                    Text(section.title)
                        .font(.system(size: 13))
                        .lineLimit(1)
                }
                .frame(height: 28)
                .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 220)
        } detail: {
            Group {
                switch navigationState.selection {
                case .appearance:
                    appearanceDetail
                case .style:
                    styleDetail
                case .position:
                    positionDetail
                case .lyrics:
                    lyricsSyncDetail
                case .quotes:
                    quotesDetail
                case .listeningStats:
                    ListeningStatsView(store: viewModel.statsStore, sync: viewModel.meloSync,
                                       isVisible: visibilityState.isVisible)
                case .meloSync:
                    MeloSyncSettings(model: viewModel.meloSync)
                case .general:
                    generalDetail
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 720, idealWidth: 760, minHeight: 500, idealHeight: 540)
    }

    @ViewBuilder
    private var errorBannerIfNeeded: some View {
        if let errorMsg = viewModel.activeErrorBanner {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(errorMsg)
                    .font(.system(size: 12))
                Spacer()
                Button("知道了") {
                    viewModel.dismissErrorBanner()
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: LL.Radius.row, style: .continuous)
                    .fill(Color.orange.opacity(0.12))
            )
        }
    }

    // MARK: - 1. 外观 (Appearance)

    private var appearanceDetail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                errorBannerIfNeeded

                SettingsPreviewStage(
                    viewModel: viewModel,
                    visibilityState: visibilityState
                )

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("主题")
                            .font(.system(size: 16, weight: .semibold))
                        Spacer()
                        Button("恢复主题默认") {
                            viewModel.themeStore.resetToDefault()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.accentColor)
                    }

                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10)
                        ],
                        spacing: 10
                    ) {
                        ForEach(ThemePresetID.allCases) { preset in
                            PresetThemeCard(
                                preset: preset,
                                palette: viewModel.artworkManager.palette,
                                isSelected: config.presetID == preset
                            ) {
                                viewModel.themeStore.applyPreset(preset)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 16)
        }
    }

    // MARK: - 2. 歌词样式 (Style)

    private var styleDetail: some View {
        VStack(spacing: 0) {
            SettingsPreviewStage(
                viewModel: viewModel,
                visibilityState: visibilityState
            )
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 8)

            Form {
                Section("配色与可读性") {
                    LabeledContent("颜色") {
                        HStack(spacing: 12) {
                            compactColorWell("已唱", rgba: configBinding.highlightColor)
                            compactColorWell("未唱", rgba: configBinding.inactiveColor)
                            compactColorWell("译文", rgba: configBinding.translationColor)
                        }
                    }

                    LabeledContent("预设色板") {
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: 6),
                                GridItem(.flexible(), spacing: 6),
                                GridItem(.flexible(), spacing: 6)
                            ],
                            spacing: 6
                        ) {
                            ForEach(LyricColorPreset.allCases) { preset in
                                quickColorChip(preset)
                            }
                        }
                        .frame(maxWidth: 300)
                    }

                    Toggle("跟随封面取色", isOn: configBinding.useArtworkAccent)

                    LabeledContent("文字明暗") {
                        Picker("", selection: Binding(
                            get: { config.resolvedInkMode },
                            set: { viewModel.themeStore.config.inkOverride = ($0 == .auto ? nil : $0) }
                        )) {
                            ForEach(LyricInkMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 210)
                    }

                    LabeledContent("文字效果") {
                        Picker("", selection: Binding(
                            get: { config.textEffect ?? .cinemaShadow },
                            set: { viewModel.themeStore.config.textEffect = $0 }
                        )) {
                            ForEach(LyricTextEffect.allCases, id: \.self) { effect in
                                Text(effect.displayName).tag(effect)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 300)
                    }

                    Toggle("背景明暗自适应", isOn: Binding(
                        get: { config.autoContrastBackdrop == true },
                        set: { enabled in
                            viewModel.themeStore.config.autoContrastBackdrop = enabled
                            if enabled {
                                viewModel.backdropSampler.refreshPermissionStatus()
                            }
                        }
                    ))

                    if config.autoContrastBackdrop == true {
                        if viewModel.backdropSampler.hasPermission {
                            Text("已开启屏幕采样，将在浅色窗口上自动切换深炭黑文字，暂停时停止采样。")
                                .font(LL.Typography.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: 8) {
                                Text("Melo 需要屏幕录制权限以识别歌词后方画面明暗。")
                                    .font(LL.Typography.caption)
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 6)
                                Button("请求屏幕采样权限") {
                                    viewModel.backdropSampler.requestPermission()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }

                Section("字体") {
                    LabeledContent("字体") {
                        Picker("", selection: configBinding.fontFamily) {
                            ForEach(FontFamilyOption.allCases) { opt in
                                Text(opt.displayName).tag(opt)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)
                    }

                    if config.fontFamily == .custom {
                        LabeledContent("本机字体") {
                            Picker("", selection: configBinding.customFontName) {
                                ForEach(installedFonts, id: \.self) { fontName in
                                    Text(fontName).tag(fontName)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 190)
                        }
                    }

                    LabeledContent("主字号") {
                        HStack(spacing: 10) {
                            Slider(value: configBinding.primaryFontSize, in: 18...40, step: 1)
                                .frame(maxWidth: 220)
                            Text("\(Int(config.primaryFontSize)) pt")
                                .font(LL.Typography.body.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .trailing)
                        }
                    }

                    LabeledContent("译文字号") {
                        HStack(spacing: 10) {
                            Slider(value: configBinding.translationFontSize, in: 11...24, step: 1)
                                .frame(maxWidth: 220)
                            Text("\(Int(config.translationFontSize)) pt")
                                .font(LL.Typography.body.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .trailing)
                        }
                    }

                    LabeledContent("字重") {
                        Picker("", selection: configBinding.fontWeight) {
                            ForEach(FontWeightOption.allCases, id: \.self) { weight in
                                Text(weight.displayName).tag(weight)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 290)
                    }
                }

                Section("内容") {
                    Toggle("显示译文", isOn: configBinding.showTranslation)
                    if config.resolvedFloatingStyle == .immersiveCard {
                        Text("浮卡会按可用空间显示相邻歌词。")
                            .foregroundStyle(.secondary)
                    } else {
                        Toggle("无译文时显示下一句", isOn: Binding(
                            get: { config.showNextLine == true },
                            set: { viewModel.themeStore.config.showNextLine = $0 }
                        ))
                    }
                    Toggle("间奏呼吸点", isOn: configBinding.showInterludeDots)
                }
            }
            .formStyle(.grouped)
            .onAppear {
                viewModel.backdropSampler.refreshPermissionStatus()
            }
        }
    }

    private func quickColorChip(_ preset: LyricColorPreset) -> some View {
        let isSelected = preset.matches(config)
        return Button {
            var updated = viewModel.themeStore.config
            preset.apply(to: &updated)
            viewModel.themeStore.config = updated
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [preset.highlight.color, preset.secondary.color],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 10, height: 10)
                    .overlay(
                        Circle().strokeBorder(Color.primary.opacity(0.20), lineWidth: 0.5)
                    )
                Text(preset.displayName)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .background(
                Capsule().fill(isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05))
            )
            .overlay(
                Capsule().strokeBorder(
                    isSelected ? Color.accentColor : Color.primary.opacity(0.12),
                    lineWidth: isSelected ? 1.2 : LL.hairline
                )
            )
        }
        .buttonStyle(.plain)
    }

    private func compactColorWell(_ title: String, rgba: Binding<RGBA>) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize()
            ColorPicker(
                "",
                selection: Binding(
                    get: { rgba.wrappedValue.color },
                    set: { rgba.wrappedValue = RGBA(nsColor: NSColor($0)) }
                ),
                supportsOpacity: true
            )
            .labelsHidden()
            .fixedSize()
        }
    }

    // MARK: - 3. 显示位置 (Position)

    private var positionDetail: some View {
        VStack(spacing: 0) {
            SettingsPreviewStage(
                viewModel: viewModel,
                visibilityState: visibilityState
            )
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 8)

            Form {
                Section {
                    Toggle("桌面歌词", isOn: configBinding.showFloatingWindow)
                    if config.showFloatingWindow, let message = viewModel.floatingLyricsStatusMessage {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    LabeledContent("样式") {
                        Picker("", selection: Binding(
                            get: { config.resolvedFloatingStyle },
                            set: { viewModel.themeStore.config.floatingStyle = $0 }
                        )) {
                            ForEach(FloatingStyle.allCases, id: \.self) { style in
                                Text(style.displayName).tag(style)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 254)
                    }

                    LabeledContent("位置") {
                        MiniScreenAnchorPicker(
                            selected: config.floatingAnchor ?? .bottomCenter
                        ) { anchor in
                            var updated = viewModel.themeStore.config
                            updated.floatingAnchor = anchor
                            updated.floatingRelativeOrigin = nil
                            updated.floatingOriginX = nil
                            updated.floatingOriginY = nil
                            viewModel.themeStore.config = updated
                        }
                    }

                    LabeledContent("最大宽度") {
                        let vinyl = config.resolvedFloatingStyle == .vinylMini
                        let widthBinding: Binding<Double> = vinyl
                            ? Binding(
                                get: { Double(VinylPlaybackPolicy.width(config.vinylWidth ?? 500)) },
                                set: { viewModel.themeStore.config.vinylWidth = $0 }
                            )
                            : config.resolvedFloatingStyle == .immersiveCard ? Binding(
                                get: { min(max(config.floatingWidth, 440), 760) },
                                set: { viewModel.themeStore.config.floatingWidth = $0 }
                            )
                            : Binding(
                                get: { min(max(config.subtitleMaxWidth ?? 760, 440), 760) },
                                set: { viewModel.themeStore.config.subtitleMaxWidth = $0 }
                            )
                        HStack(spacing: 10) {
                            Slider(value: widthBinding, in: vinyl ? 420...580 : 440...760, step: 10)
                                .frame(maxWidth: 210)
                            Text("\(Int(widthBinding.wrappedValue)) pt")
                                .font(LL.Typography.body.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 48, alignment: .trailing)
                        }
                    }

                    LabeledContent("鼠标靠近时") {
                        Picker("", selection: Binding(
                            get: { config.hoverRevealControls != false },
                            set: { viewModel.themeStore.config.hoverRevealControls = $0 }
                        )) {
                            Text("显示控制按钮").tag(true)
                            Text("靠近时淡化").tag(false)
                        }
                        .labelsHidden()
                        .frame(width: 150)
                    }

                    Toggle("点击穿透", isOn: configBinding.floatingClickThrough)

                    Toggle("全屏时显示", isOn: Binding(
                        get: { config.showFloatingInFullScreen == true },
                        set: { viewModel.themeStore.config.showFloatingInFullScreen = $0 }
                    ))

                    HStack {
                        Spacer()
                        Button("放回默认位置") {
                            onResetFloatingPosition()
                        }
                    }
                } header: {
                    Text("桌面歌词")
                } footer: {
                    Text("开启点击穿透后，按住 ⌥ 可临时操作")
                        .font(LL.Typography.caption)
                        .foregroundStyle(.secondary)
                }

                Section("菜单栏歌词") {
                    Toggle("菜单栏歌词", isOn: configBinding.showMenuBarLyrics)

                    LabeledContent("最大宽度") {
                        HStack(spacing: 10) {
                            Slider(value: configBinding.menuBarMaxWidth, in: 120...360, step: 10)
                                .frame(maxWidth: 210)
                            Text("\(Int(config.menuBarMaxWidth)) pt")
                                .font(LL.Typography.body.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 48, alignment: .trailing)
                        }
                    }

                    Toggle("跟唱滚动", isOn: Binding(
                        get: { config.menuBarFollowScroll != false },
                        set: { viewModel.themeStore.config.menuBarFollowScroll = $0 }
                    ))
                }

                Section {
                    Toggle("刘海歌词岛", isOn: configBinding.showNotchPill)
                    Toggle("刘海下显示歌词", isOn: Binding(
                        get: { config.resolvedNotchCompactLyricEnabled },
                        set: { viewModel.themeStore.config.notchCompactLyricEnabled = $0 }
                    ))
                    .disabled(!config.showNotchPill)
                    Toggle("固定展开", isOn: Binding(
                        get: { config.resolvedNotchIslandPinned },
                        set: { viewModel.themeStore.config.notchIslandPinned = $0 }
                    ))
                    .disabled(!config.showNotchPill)
                    Toggle("预展示下一句", isOn: Binding(
                        get: { config.resolvedNotchShowNextLine },
                        set: { viewModel.themeStore.config.notchShowNextLine = $0 }
                    ))
                    .disabled(!config.showNotchPill)
                    Toggle("新句轻提示", isOn: Binding(
                        get: { config.notchLiveUpdates == true },
                        set: { viewModel.themeStore.config.notchLiveUpdates = $0 }
                    ))
                    .disabled(!config.showNotchPill)
                } header: {
                    Text("刘海歌词岛")
                } footer: {
                    Text("仅在带刘海的内建屏幕显示。默认在收起态刘海下方展示单行歌词，也可随时关闭或再次开启。固定后，刘海歌词岛在播放时保持展开；未固定时，切歌会展开 \(NotchTiming.trackBannerSeconds, specifier: "%.1f") 秒，开启新句轻提示后，新句会短暂浮出 \(NotchTiming.lyricPeekSeconds, specifier: "%.1f") 秒。")
                        .font(LL.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
    }

    // MARK: - 4. 歌词与同步 (Lyrics & Sync)

    private var lyricsSyncDetail: some View {
        Form {
            if let errorMsg = viewModel.activeErrorBanner {
                Section {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(errorMsg).font(.system(size: 12))
                        Spacer()
                        Button("知道了") { viewModel.dismissErrorBanner() }
                    }
                }
            }

            Section("歌词显示") {
                Toggle("显示罗马音", isOn: option(\.showRomanization, default: false))
                Toggle("繁体转简体", isOn: option(\.convertTraditionalToSimplified, default: false))
            }

            Section("候选版本") {
                HStack(spacing: 8) {
                    TextField("歌名", text: $searchTitle, prompt: Text("歌名"))
                        .labelsHidden()
                        .focused($searchTitleFocused)
                        .accessibilityLabel("歌名")
                    TextField("歌手", text: $searchArtist, prompt: Text("歌手"))
                        .labelsHidden()
                        .accessibilityLabel("歌手")
                    Button("搜索", action: runManualSearch)
                        .disabled(viewModel.isDemoMode || viewModel.currentTrack == nil || searchTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.leading)
                .onSubmit(runManualSearch)
                .onAppear {
                    fillSearchFields()
                    consumeSearchFocus()
                }
                .onChange(of: viewModel.currentTrack?.id) { fillSearchFields() }
                .onChange(of: navigationState.searchFocusRequest) { consumeSearchFocus() }
                if viewModel.isLoadingLyrics {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在查找歌词…").foregroundStyle(.secondary)
                    }
                }
                if viewModel.candidates.isEmpty && !viewModel.isLoadingLyrics {
                    Text("暂无候选版本")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(viewModel.candidates.enumerated()), id: \.element.id) { idx, candidate in
                        let active = idx == viewModel.selectedCandidateIndex
                        Button {
                            viewModel.selectCandidate(at: idx)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(viewModel.displayText("\(candidate.title) — \(candidate.artist)"))
                                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(candidateDetails(candidate))
                                        .font(LL.Typography.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if active {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 10) {
                    Button("重新搜索") {
                        viewModel.refreshLyricsOnline()
                    }
                    .disabled(viewModel.currentTrack == nil)

                    Button("导入 LRC 文件…") {
                        viewModel.importLocalLRC()
                    }
                    .disabled(viewModel.currentTrack == nil)

                    Spacer()
                }
            }

            Section {
                HStack {
                    Button {
                        viewModel.clearLyricsCache()
                    } label: {
                        Text("清除歌词缓存")
                            .font(.system(size: 13))
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }
            Section {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(viewModel.currentTrack == nil ? "暂无正在播放的音乐" : viewModel.displayTitle)
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                        Text(viewModel.currentTrack == nil ? "打开 Spotify、Apple Music 或网易云音乐开始播放" : viewModel.displaySubtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(viewModel.displayLyrics?.source.shortLabel.isEmpty == false
                         ? (viewModel.displayLyrics?.source.shortLabel ?? "暂无")
                         : "暂无歌词")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                }

                LabeledContent("时间轴微调") {
                    HStack(spacing: 8) {
                        HStack(spacing: 2) {
                            Button {
                                viewModel.adjustOffset(by: -0.1)
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 10, weight: .semibold))
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("歌词延后 0.1 秒")

                            Text(String(format: "%+.1f 秒", viewModel.currentOffset))
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .frame(minWidth: 46)

                            Button {
                                viewModel.adjustOffset(by: 0.1)
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("歌词提前 0.1 秒")
                        }
                        .padding(.horizontal, 4)
                        .background(
                            RoundedRectangle(cornerRadius: LL.Radius.control, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )

                        Button("归零") {
                            viewModel.resetOffset()
                        }
                        .disabled(abs(viewModel.currentOffset) < 0.001)
                    }
                }
            } header: {
                Text("当前歌曲")
            } footer: {
                Text("正值提前，负值延后")
                    .font(LL.Typography.caption)
                    .foregroundStyle(.secondary)
            }

        }
        .formStyle(.grouped)
    }

    // MARK: - 5. 通用 (General)

    private func candidateDetails(_ candidate: LyricCandidate) -> String {
        var details = [candidate.badgeSummary]
        if !candidate.album.isEmpty { details.append(viewModel.displayText(candidate.album)) }
        if candidate.duration.isFinite, candidate.duration > 0 {
            details.append(NotchIslandPolicy.formatTime(candidate.duration))
        }
        return details.joined(separator: " · ")
    }

    @ViewBuilder
    private var netEaseStatusRows: some View {
        let state = viewModel.netEaseConnection
        let color: Color = switch state.settingsTone {
        case .connected: .green
        case .waiting: .orange
        case .problem: .red
        case .inactive: .secondary.opacity(0.45)
        }
        LabeledContent("网易云连接") {
            HStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                Text(state.settingsLabel)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
        }
        LabeledContent("辅助功能（可选）") {
            HStack(spacing: 10) {
                Text(accessibilityTrusted ? "已授权" : "未授权")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                if !accessibilityTrusted {
                    Button("打开系统设置") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accessibilityTrusted = AXIsProcessTrusted()
        }
        Text("网易云的歌曲、进度与播放/暂停/切歌通过系统「正在播放」服务完成，无需辅助功能权限。授权辅助功能后，可在系统媒体命令不可用时作为读取与切歌兜底。")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var generalDetail: some View {
        let source = viewModel.activePlayerSource
        let statusLabel: String
        let statusColor: Color
        if let source {
            switch viewModel.playerConnectionStatus {
            case .playing:
                statusLabel = "正在跟随 \(source.displayName)"
                statusColor = .green
            case .paused:
                statusLabel = "已连接 \(source.displayName)（已暂停）"
                statusColor = .orange
            default:
                statusLabel = "已检测到 \(source.displayName)"
                statusColor = .secondary.opacity(0.45)
            }
        } else {
            statusLabel = "未检测到运行中的播放器"
            statusColor = .secondary.opacity(0.45)
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "130"

        return Form {
            Section("播放器") {
                Toggle("Spotify", isOn: option(\.enableSpotifySource, default: true))
                Toggle("Apple Music", isOn: option(\.enableAppleMusicSource, default: true))
                Toggle("网易云音乐", isOn: option(\.enableNetEaseSource, default: true))
                if config.enableNetEaseSource != false {
                    netEaseStatusRows
                }
                LabeledContent("连接状态") {
                    HStack(spacing: 10) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(statusColor)
                                .frame(width: 8, height: 8)
                            Text(statusLabel)
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                        }
                        Button("重新检测") {
                            viewModel.redetectPlayers()
                            accessibilityTrusted = AXIsProcessTrusted()
                        }
                    }
                }
            }

            Section("启动") {
                Toggle(
                    "登录时打开",
                    isOn: Binding(
                        get: { config.launchAtLogin },
                        set: { viewModel.setLaunchAtLogin($0) }
                    )
                )

                Toggle("演示模式", isOn: $viewModel.isDemoMode)

                LabeledContent("动画档位") {
                    Picker("", selection: configBinding.animationIntensity) {
                        ForEach(AnimationIntensity.allCases) { intensity in
                            Text(intensity.displayName).tag(intensity)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 210)
                }
            }

            Section("智能避让") {
                Toggle("纯音乐自动隐藏桌面歌词", isOn: option(\.autoHideInstrumental, default: true))
                VStack(alignment: .leading, spacing: 8) {
                    Text("以下应用处于前台时自动隐藏歌词与刘海岛")
                        .font(.system(size: 12.5))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(ExcludedAppPreset.builtIn) { preset in
                            let selected = config.resolvedExcludedAppBundleIDs.contains {
                                $0.caseInsensitiveCompare(preset.bundleID) == .orderedSame
                            }
                            Button {
                                viewModel.toggleExcludedApp(bundleID: preset.bundleID)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: selected ? "checkmark.circle.fill" : preset.iconName)
                                        .font(.system(size: 11))
                                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                                    Text(preset.name)
                                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(selected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: LL.hairline)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Text("切回其他窗口后会自动恢复显示，适合视频会议、录屏和观影。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }

            Section("全局快捷键") {
                Toggle("启用快捷键", isOn: configBinding.globalHotkeysEnabled)
                hotkeyRow("显示 / 隐藏桌面歌词", keys: ["⌃", "⌥", "L"])
                hotkeyRow("切换点击穿透", keys: ["⌃", "⌥", "K"])
                hotkeyRow("播放 / 暂停", keys: ["⌃", "⌥", "P"])
                hotkeyRow("上一首 / 下一首", keys: ["⌃", "⌥", "←", "/", "→"])
                hotkeyRow("歌词延后 / 提前 0.1 秒", keys: ["⌃", "⌥", "[", "/", "]"])
                hotkeyRow("开关双语翻译", keys: ["⌃", "⌥", "T"])
                hotkeyRow("复制当前歌词（附出处）", keys: ["⌃", "⌥", "C"])
                hotkeyRow("全屏沉浸歌词", keys: ["⌃", "⌥", "F"])
            }

            Section("关于 Melo") {
                LabeledContent("Melo") {
                    Text("版本 \(version)（构建 \(build)）")
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 5. 金句本 (Favorite Lyric Quotes Book)

    private var quotesDetail: some View {
        let filteredQuotes = viewModel.quotesStore.filtered(query: quoteSearchQuery)
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    TextField("搜索歌词、歌名或歌手…", text: $quoteSearchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                    if !quoteSearchQuery.isEmpty {
                        Button {
                            quoteSearchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                Text("共 \(viewModel.quotesStore.quotes.count) 条")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)

                if !viewModel.quotesStore.quotes.isEmpty {
                    Button("清空") { confirmingClearQuotes = true }
                        .controlSize(.small)
                        .confirmationDialog("确定清空金句本？", isPresented: $confirmingClearQuotes, titleVisibility: .visible) {
                            Button("清空全部金句", role: .destructive) { viewModel.quotesStore.removeAll() }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("已收藏的全部歌词将被删除，清空后无法恢复。")
                        }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 10)

            Divider()

            if let error = viewModel.quotesStore.saveError {
                Text(error).font(.callout).foregroundStyle(.red).padding(.top, 8)
            }

            if filteredQuotes.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: quoteSearchQuery.isEmpty ? "bookmark" : "magnifyingglass")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(.secondary.opacity(0.6))
                    Text(quoteSearchQuery.isEmpty ? "还没有收藏的歌词金句" : "没有找到匹配的收藏歌词")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.85))
                    Text(quoteSearchQuery.isEmpty
                         ? "在顶部主控面板的歌词列表悬停或右键任意一句，点「收藏到金句本」即可保存。"
                         : "换个关键词试试吧。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(filteredQuotes) { quote in
                            quoteCard(quote)
                        }
                    }
                    .padding(20)
                }
            }
        }
    }

    private func quoteCard(_ quote: SavedLyricQuote) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("“\(quote.text)”")
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if let trans = quote.translation, !trans.isEmpty {
                Text(trans)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                let meta = [quote.artist, quote.trackTitle.isEmpty ? "" : "《\(quote.trackTitle)》"]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                Text(meta.isEmpty ? "未知曲目" : meta)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                Button {
                    let board = NSPasteboard.general
                    board.clearContents()
                    board.setString(quote.formattedCopy(includeAttribution: true), forType: .string)
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    LyricShareCardExporter.present(quote: quote)
                } label: {
                    Label("海报", systemImage: "square.and.arrow.up")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(role: .destructive) {
                    viewModel.quotesStore.remove(id: quote.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("删除这条收藏")
            }
            .padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: LL.hairline)
                )
        )
    }

    private func hotkeyRow(_ title: String, keys: [String]) -> some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                ForEach(keys, id: \.self) { key in
                    if key == "/" {
                        Text(verbatim: key).foregroundStyle(.secondary)
                    } else {
                        Text(key)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.primary.opacity(0.85))
                            .frame(minWidth: 22, minHeight: 22)
                            .padding(.horizontal, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Color.primary.opacity(0.07))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: LL.hairline)
                            )
                    }
                }
            }
        }
    }
}

// MARK: - Live Preview Stage (220pt Desktop Simulation, Shared by Appearance / Style / Position)

@MainActor
private final class WallpaperLoader: ObservableObject {
    @Published private(set) var image: NSImage?
    private var loadedURL: URL?

    func loadIfNeeded() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first,
              let url = NSWorkspace.shared.desktopImageURL(for: screen) else {
            return
        }
        guard url != loadedURL || image == nil else { return }
        loadedURL = url
        Task.detached(priority: .utility) {
            let scaled = Self.loadDownscaledWallpaper(at: url, maxWidth: 1024)
            await MainActor.run { [weak self] in
                if let scaled {
                    self?.image = scaled
                }
            }
        }
    }

    nonisolated private static func loadDownscaledWallpaper(at url: URL, maxWidth: CGFloat) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxWidth)
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}

enum SettingsNotchPreviewState: Equatable {
    case hardwareOnly, compact, expanded(showNextLine: Bool)

    init(config: ThemeConfig) {
        if !config.showNotchPill { self = .hardwareOnly }
        else if config.resolvedNotchIslandPinned { self = .expanded(showNextLine: config.resolvedNotchShowNextLine) }
        else { self = .compact }
    }
}

private struct SettingsPreviewStage: View {
    @ObservedObject var viewModel: LyricsViewModel
    @ObservedObject var visibilityState: SettingsVisibilityState
    @StateObject private var wallpaperLoader = WallpaperLoader()
    @State private var vinylPreviewArtwork: NSImage?

    private var config: ThemeConfig { viewModel.themeStore.config }

    private var palette: ArtworkPalette { viewModel.artworkManager.palette }
    private var backdrop: PreviewBackdrop { config.previewBackdrop ?? .dark }

    private var anchorAlignment: Alignment {
        switch config.floatingAnchor ?? .bottomCenter {
        case .topLeading: return .topLeading
        case .topCenter: return .top
        case .topTrailing: return .topTrailing
        case .bottomLeading: return .bottomLeading
        case .bottomCenter, .custom: return .bottom
        case .bottomTrailing: return .bottomTrailing
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: config.resolvedFloatingStyle == .vinylMini ? 1.0 / 15 : 1.0 / 24, paused: !visibilityState.isVisible)) { _ in
            let now = visibilityState.isVisible ? CACurrentMediaTime() : 1.4
            let cycle = (now / 3.2).truncatingRemainder(dividingBy: 1.0)
            let sampleLine = DemoTrackProvider.document.lines[2]
            let prevLine = DemoTrackProvider.document.lines[1]
            let nextLine = DemoTrackProvider.document.lines[3]
            let sampleTime = sampleLine.startTime + (sampleLine.endTime - sampleLine.startTime) * cycle
            let notchState = SettingsNotchPreviewState(config: config)

            ZStack {
                stageBackdrop

                VStack(spacing: 0) {
                    miniMenuBar(notchState)
                    ZStack(alignment: anchorAlignment) {
                        Color.clear
                        previewLyricsElement(
                            prev: prevLine,
                            current: sampleLine,
                            next: nextLine,
                            sampleTime: sampleTime,
                            progress: cycle
                        )
                        .opacity(config.showFloatingWindow ? 1 : 0.72)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .animation(LL.ui, value: config.floatingAnchor)
                        .animation(LL.ui, value: config.resolvedFloatingStyle)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    miniDock
                }
                .overlay(alignment: .top) {
                    if case let .expanded(showNextLine) = notchState {
                        miniExpandedIsland(current: sampleLine.text, next: showNextLine ? nextLine.text : nil)
                            .transition(.opacity)
                    } else if notchState == .compact && config.resolvedNotchCompactLyricEnabled {
                        Text(sampleLine.text)
                            .font(.system(size: 7.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .frame(height: 13)
                            .background(Color.black.opacity(0.86), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.4))
                            .padding(.top, 16)
                            .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
                            .allowsHitTesting(false)
                    }
                }
                .animation(LL.island, value: notchState)
                .animation(LL.fade, value: config.resolvedNotchCompactLyricEnabled)

                // Floating top-left hidden-state helper + top-right backdrop selector
                VStack {
                    HStack {
                        if !config.showFloatingWindow {
                            Button {
                                viewModel.themeStore.config.showFloatingWindow = true
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "eye.slash")
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text("桌面歌词已隐藏 · 点此开启")
                                        .font(.system(size: 10, weight: .medium))
                                }
                                .foregroundStyle(.white.opacity(0.90))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(Capsule().fill(Color.black.opacity(0.50)))
                                .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.75))
                            }
                            .buttonStyle(.plain)
                            .transition(.opacity)
                        }
                        Spacer()
                        backdropSegmentedControl
                    }
                    .padding(.top, 20)
                    .padding(.horizontal, 10)
                    Spacer()
                }
            }
            .frame(height: 204)
            .clipShape(RoundedRectangle(cornerRadius: LL.Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: LL.Radius.card, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: LL.hairline)
            )
        }
        .onAppear {
            if backdrop == .wallpaper {
                wallpaperLoader.loadIfNeeded()
            }
        }
        .onChange(of: backdrop) { _, newValue in
            if newValue == .wallpaper {
                wallpaperLoader.loadIfNeeded()
            }
        }
    }

    @ViewBuilder
    private var stageBackdrop: some View {
        switch backdrop {
        case .dark:
            LinearGradient(
                colors: [
                    Color(red: 0.11, green: 0.122, blue: 0.18),  // #1C1F2E
                    Color(red: 0.227, green: 0.165, blue: 0.29)  // #3A2A4A
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .light:
            LinearGradient(
                colors: [
                    Color(red: 0.914, green: 0.933, blue: 0.965), // #E9EEF6
                    Color(red: 0.965, green: 0.941, blue: 0.969)  // #F6F0F7
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .wallpaper:
            if let img = wallpaperLoader.image {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.11, green: 0.122, blue: 0.18),
                        Color(red: 0.227, green: 0.165, blue: 0.29)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
    }

    private func miniMenuBar(_ notchState: SettingsNotchPreviewState) -> some View {
        let isLightBg = (backdrop == .light)
        let showsEars = notchState == .compact
        return ZStack {
            Rectangle()
                .fill(isLightBg ? Color.white.opacity(0.65) : Color.black.opacity(0.28))

            // Centered mini hardware notch / island
            HStack(spacing: 3) {
                if showsEars {
                    Circle()
                        .fill(palette.accent.color)
                        .frame(width: 6, height: 6)
                }
                Spacer(minLength: 0)
                if showsEars {
                    HStack(spacing: 1) {
                        Capsule().fill(.white.opacity(0.8)).frame(width: 1.2, height: 4)
                        Capsule().fill(.white.opacity(0.8)).frame(width: 1.2, height: 7)
                        Capsule().fill(.white.opacity(0.8)).frame(width: 1.2, height: 5)
                    }
                }
            }
            .padding(.horizontal, 5)
            .frame(width: showsEars ? 78 : 52, height: 14)
            .background(
                UnevenRoundedRectangle(bottomLeadingRadius: 5, bottomTrailingRadius: 5)
                    .fill(.black)
            )

            // Right mini menu bar lyric
            HStack {
                Spacer()
                if config.showMenuBarLyrics {
                    HStack(spacing: 3) {
                        Image(systemName: "music.note")
                            .symbolRenderingMode(.monochrome)
                            .font(.system(size: 7.5, weight: .semibold))
                        Text("Starlight drifts…")
                            .font(.system(size: 8.5, weight: .regular))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isLightBg ? Color.black.opacity(0.82) : Color.white.opacity(0.82))
                    .padding(.trailing, 10)
                }
            }
        }
        .frame(height: 14)
    }

    private func miniExpandedIsland(current: String, next: String?) -> some View {
        let shape = NotchIslandShape(bottomRadius: 9, earRadius: 4)
        return VStack(spacing: 3) {
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 3).fill(palette.accent.color.gradient)
                    .frame(width: 10, height: 10)
                Spacer(minLength: 2)
                Image(systemName: "pause.fill")
                Image(systemName: "pin.fill")
            }
            .font(.system(size: 6, weight: .semibold))
            Text(current)
                .font(.system(size: 7.5, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.75)
            if let next {
                Text(next)
                    .font(.system(size: 7))
                    .foregroundStyle(.white.opacity(0.48))
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            Capsule().fill(palette.accent.color.opacity(0.52)).frame(height: 1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.top, 18)
        .padding(.bottom, 6)
        .frame(width: 150)
        .background(shape.fill(.black))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var miniDock: some View {
        let isLightBg = (backdrop == .light)
        return HStack(spacing: 5) {
            ForEach(0..<8, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(isLightBg ? Color.black.opacity(0.18) : Color.white.opacity(0.32))
                    .frame(width: 10, height: 10)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 16)
        .background(
            Capsule().fill(isLightBg ? Color.white.opacity(0.65) : Color.white.opacity(0.22))
        )
        .overlay(
            Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: LL.hairline)
        )
        .padding(.bottom, 4)
    }

    private var backdropSegmentedControl: some View {
        HStack(spacing: 2) {
            ForEach(PreviewBackdrop.allCases, id: \.self) { option in
                let selected = backdrop == option
                Button {
                    viewModel.themeStore.config.previewBackdrop = option
                } label: {
                    Text(option.displayName)
                        .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? .white : .white.opacity(0.72))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(selected ? Color.white.opacity(0.24) : .clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.black.opacity(0.45)))
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.75))
    }

    @ViewBuilder
    private func previewLyricsElement(
        prev: LyricLine,
        current: LyricLine,
        next: LyricLine,
        sampleTime: Double,
        progress: Double
    ) -> some View {
        let sampledLight: Bool? = backdrop == .light ? true : (backdrop == .dark ? false : nil)
        let resolvedInk = config.resolvedInk(
            sampledBackdropIsLight: config.wantsAutoContrastSampling ? sampledLight : nil
        )
        let effective = config.applyingInk(resolvedInk, accent: palette.primary)
        let style = effective.resolvedFloatingStyle
        let scaledPrimary = min(max(effective.primaryFontSize, 18), 40) * 0.72
        let scaledTrans = min(max(effective.translationFontSize, 11), 24) * 0.75
        let effect = effective.textEffect ?? .cinemaShadow
        var previewTheme = effective
        let _ = {
            if !effective.isLightSurface && style == .subtitle {
                previewTheme.inactiveColor = RGBA(hex: 0xFFFFFF, alpha: backdrop == .dark ? 0.56 : 0.88)
            }
            previewTheme.enableTextShadow = false
            previewTheme.enableTextGlow = (effect == .softGlow)
        }()
        let glowColor = effective.useArtworkAccent ? palette.accent.color : effective.highlightColor.color
        let subColor: Color = effective.isLightSurface
            ? effective.translationColor.color
            : (style == .subtitle ? .white.opacity(0.84) : effective.translationColor.color)
        let subLine: String? = (effective.showTranslation ? current.translation : nil)
            ?? (style != .immersiveCard && effective.showNextLine == true ? next.text : nil)
        let horizAlign: HorizontalAlignment = {
            if style == .immersiveCard { return .leading }
            switch effective.floatingAnchor ?? .bottomCenter {
            case .topLeading, .bottomLeading: return .leading
            case .topTrailing, .bottomTrailing: return .trailing
            default: return .center
            }
        }()

        if style == .vinylMini {
            HStack(spacing: 11) {
                VinylDiscView(artwork: viewModel.artworkManager.currentImage ?? vinylPreviewArtwork,
                              tint: palette.primary.color, playing: true, visible: visibilityState.isVisible,
                              intensity: effective.animationIntensity, now: CACurrentMediaTime())
                    .scaleEffect(0.74)
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    KaraokeTextView(line: current, currentTime: sampleTime, progress: progress,
                                    isActive: true, font: effective.makePrimaryFont(sizeOverride: min(scaledPrimary, 18)),
                                    config: previewTheme, palette: palette, singleLineOnly: true)
                    if let subLine {
                        Text(subLine).font(.system(size: min(12, scaledTrans))).foregroundStyle(subColor).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: 390)
            .frame(height: 66)
            .background {
                previewGlassSurface(cornerRadius: 15, isLight: effective.isLightSurface,
                                    tint: palette.primary.color, shade: 0.24, liquid: true, aurora: palette)
            }
            .onAppear {
                if vinylPreviewArtwork == nil {
                    vinylPreviewArtwork = DemoTrackProvider.generateDemoArtwork(size: 96)
                }
            }
        } else if style == .immersiveCard {
            VStack(alignment: .leading, spacing: 5) {
                Text(prev.text)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(effective.isLightSurface ? Color.black.opacity(0.36) : Color.white.opacity(0.38))
                    .lineLimit(1)
                    .minimumScaleFactor(0.80)

                VStack(alignment: .leading, spacing: 2) {
                    KaraokeTextView(
                        line: current,
                        currentTime: sampleTime,
                        progress: progress,
                        isActive: true,
                        font: effective.makePrimaryFont(sizeOverride: min(scaledPrimary, 20)),
                        config: previewTheme,
                        palette: palette,
                        singleLineOnly: true
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.76)

                    if effective.showTranslation, let trans = current.translation {
                        Text(trans)
                            .font(effective.makeTranslationFont(sizeOverride: min(scaledTrans, 12)))
                            .foregroundStyle(subColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                }
                .modifier(LyricTextEffectModifier(
                    effect: effect,
                    subtle: true,
                    isLight: effective.isLightSurface,
                    glowColor: glowColor
                ))

                Text(next.text)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(effective.isLightSurface ? Color.black.opacity(0.45) : Color.white.opacity(0.48))
                    .lineLimit(1)
                    .minimumScaleFactor(0.80)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 340, alignment: .leading)
            .background(
                previewGlassSurface(
                    cornerRadius: 16,
                    isLight: effective.isLightSurface,
                    tint: effective.useArtworkAmbientBackground ? palette.primary.color : nil,
                    shade: min(max(effective.cardOpacity, 0.14), 0.30),
                    liquid: effective.usesLiquidGlassFinish,
                    aurora: effective.useArtworkAmbientBackground && !effective.isLightSurface ? palette : nil
                )
            )
            .shadow(color: .black.opacity(0.24), radius: 14, y: 6)
        } else {
            VStack(alignment: horizAlign, spacing: 2) {
                KaraokeTextView(
                    line: current,
                    currentTime: sampleTime,
                    progress: progress,
                    isActive: true,
                    font: effective.makePrimaryFont(sizeOverride: scaledPrimary),
                    config: previewTheme,
                    palette: palette,
                    singleLineOnly: true
                )
                .lineLimit(1)
                .minimumScaleFactor(0.75)

                if let subLine, !subLine.isEmpty {
                    Text(subLine)
                        .font(effective.makeTranslationFont(sizeOverride: scaledTrans))
                        .foregroundStyle(subColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
            }
            .modifier(LyricTextEffectModifier(
                effect: effect,
                subtle: style != .subtitle,
                isLight: effective.isLightSurface,
                glowColor: glowColor
            ))
            .padding(.horizontal, style == .glassStrip ? 16 : 4)
            .padding(.vertical, style == .glassStrip ? 7 : 2)
            .background {
                if style == .glassStrip {
                    previewGlassSurface(
                        cornerRadius: 12,
                        isLight: effective.isLightSurface,
                        tint: effective.useArtworkAmbientBackground ? palette.primary.color : nil,
                        shade: min(max(effective.cardOpacity, 0.16), 0.28),
                        liquid: effective.usesLiquidGlassFinish,
                        aurora: nil
                    )
                    .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
                }
            }
        }
    }

    private func previewGlassSurface(
        cornerRadius: CGFloat,
        isLight: Bool,
        tint: Color?,
        shade: Double,
        liquid: Bool,
        aurora: ArtworkPalette?
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return ZStack {
            shape.fill(isLight ? Color.white.opacity(0.78) : Color(red: 0.09, green: 0.10, blue: 0.15).opacity(0.72 + shade * 0.4))
            if let aurora, !isLight {
                FluidAuroraBackground(
                    palette: aurora,
                    animating: visibilityState.isVisible && config.animationIntensity != .minimal,
                    intensity: 0.48
                )
                .equatable()
                .clipShape(shape)
            } else if let tint, !isLight {
                RadialGradient(
                    colors: [tint.opacity(0.32), .clear],
                    center: .topLeading,
                    startRadius: 0,
                    endRadius: 220
                )
                .clipShape(shape)
            }
            if liquid {
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(isLight ? 0.34 : 0.18), location: 0),
                        .init(color: .white.opacity(0), location: 0.5)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .clipShape(shape)
            }
        }
        .overlay(shape.strokeBorder(LL.refractionRim, lineWidth: 0.75))
        .overlay {
            if liquid {
                shape.inset(by: 1.25).strokeBorder(LL.refractionInnerRim, lineWidth: 0.5)
            } else if isLight {
                shape.strokeBorder(LL.specularLight, lineWidth: LL.hairline)
            }
        }
    }
}

// MARK: - Miniature Real-Rendered Theme Preset Card (Zero "Aa" Blocks)

private struct PresetThemeCard: View {
    let preset: ThemePresetID
    let palette: ArtworkPalette
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    private var presetConfig: ThemeConfig { ThemeConfig.preset(preset) }

    var body: some View {
        let cfg = presetConfig
        let style = cfg.resolvedFloatingStyle
        let cardShape = RoundedRectangle(cornerRadius: LL.Radius.card, style: .continuous)

        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                // Upper 64pt: Real miniature rendering of this preset's lyric style
                ZStack {
                    presetBackdrop(for: cfg)
                    miniatureLyric(for: cfg, style: style)
                        .padding(.horizontal, 7)

                    // Bottom-left 8.5pt style tag
                    VStack {
                        Spacer()
                        HStack {
                            Text(style.displayName)
                                .font(.system(size: 8.5, weight: .medium))
                                .foregroundStyle(cfg.isLightSurface ? Color.black.opacity(0.58) : Color.white.opacity(0.68))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule().fill(cfg.isLightSurface ? Color.black.opacity(0.08) : Color.black.opacity(0.36))
                                )
                            Spacer()
                        }
                        .padding(.leading, 6)
                        .padding(.bottom, 5)
                    }

                    // Top-right selected badge
                    if isSelected {
                        VStack {
                            HStack {
                                Spacer()
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(.white, Color.accentColor)
                                    .padding(5)
                            }
                            Spacer()
                        }
                    }
                }
                .frame(height: 62)
                .clipped()

                // Lower 58pt: Title + crisp 2-line description with uniform height across all cards
                VStack(alignment: .leading, spacing: 3) {
                    Text(preset.displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(preset.subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineSpacing(1.5)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(height: 58, alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor))
            }
            .frame(height: 120)
            .clipShape(cardShape)
            .overlay(
                cardShape.strokeBorder(
                    isSelected ? Color.accentColor : Color.primary.opacity(isHovered ? 0.22 : 0.10),
                    lineWidth: isSelected ? 2 : LL.hairline
                )
            )
            .scaleEffect(isHovered ? 1.02 : 1.0)
            .shadow(
                color: isSelected
                    ? Color.accentColor.opacity(0.18)
                    : (isHovered ? .black.opacity(0.12) : .clear),
                radius: isSelected ? 10 : 8,
                y: 3
            )
            .animation(.easeOut(duration: 0.16), value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }

    @ViewBuilder
    private func presetBackdrop(for cfg: ThemeConfig) -> some View {
        if preset == .liquidGlass {
            // Split light/dark diagonal shows crisp legibility on both white and dark backdrops.
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0.94, green: 0.96, blue: 0.99), location: 0.0),
                    .init(color: Color(red: 0.88, green: 0.92, blue: 0.98), location: 0.48),
                    .init(color: Color(red: 0.12, green: 0.15, blue: 0.24), location: 0.52),
                    .init(color: Color(red: 0.08, green: 0.10, blue: 0.18), location: 1.0)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else if preset == .auroraDuo {
            ZStack {
                Color(red: 0.055, green: 0.043, blue: 0.12)
                RadialGradient(
                    colors: [RGBA(hex: 0x7DF9FF).color.opacity(0.32), .clear],
                    center: .topLeading,
                    startRadius: 2,
                    endRadius: 90
                )
                RadialGradient(
                    colors: [RGBA(hex: 0xFF7AD9).color.opacity(0.28), .clear],
                    center: .bottomTrailing,
                    startRadius: 2,
                    endRadius: 90
                )
            }
        } else if cfg.isLightSurface {
            LinearGradient(
                colors: [
                    Color(red: 0.89, green: 0.92, blue: 0.97),
                    Color(red: 0.95, green: 0.92, blue: 0.97)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            LinearGradient(
                colors: [
                    preset.previewSwatchColors[0].color,
                    preset.previewSwatchColors[1].color.opacity(0.45)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    @ViewBuilder
    private func miniatureLyric(for cfg: ThemeConfig, style: FloatingStyle) -> some View {
        let highlight: Color = cfg.useArtworkAccent && preset != .auroraDuo ? palette.accent.color : cfg.highlightColor.color
        let secondaryHighlight: Color = cfg.useArtworkAccent && preset != .auroraDuo ? palette.secondary.color : cfg.highlightSecondaryColor.color
        let sampleText = "星河穿过边缘"
        let effect = cfg.textEffect ?? (cfg.enableTextGlow ? .softGlow : .cinemaShadow)

        let coloredLine = HStack(spacing: 0) {
            Text(String(sampleText.prefix(4)))
                .foregroundStyle(
                    LinearGradient(
                        colors: [highlight, secondaryHighlight],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
            Text(String(sampleText.dropFirst(4)))
                .foregroundStyle(cfg.inactiveColor.color)
        }
        .font(cfg.makePrimaryFont(sizeOverride: 11))
        .lineLimit(1)
        .minimumScaleFactor(0.75)

        switch style {
        case .subtitle:
            coloredLine
                .modifier(LyricTextEffectModifier(
                    effect: effect,
                    subtle: false,
                    isLight: cfg.isLightSurface,
                    glowColor: highlight
                ))
        case .glassStrip:
            coloredLine
                .modifier(LyricTextEffectModifier(
                    effect: effect,
                    subtle: true,
                    isLight: cfg.isLightSurface,
                    glowColor: highlight
                ))
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background {
                    if cfg.usesLiquidGlassFinish {
                        Capsule()
                            .fill(Color(red: 0.08, green: 0.10, blue: 0.16).opacity(0.62))
                            .overlay(
                                LinearGradient(
                                    colors: [.white.opacity(0.24), .clear],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                .clipShape(Capsule())
                            )
                    } else {
                        Capsule()
                            .fill(cfg.isLightSurface ? Color.white.opacity(0.84) : Color.black.opacity(0.46))
                    }
                }
                .clipShape(Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        cfg.usesLiquidGlassFinish
                            ? AnyShapeStyle(LL.refractionRim)
                            : AnyShapeStyle(cfg.isLightSurface ? Color.black.opacity(0.12) : Color.white.opacity(0.20)),
                        lineWidth: 0.75
                    )
                )
        case .vinylMini:
            HStack(spacing: 4) {
                ZStack {
                    Circle().fill(Color.black.opacity(0.92))
                    VinylGrooves(tint: .white.opacity(0.25), grooveCount: 3)
                    Circle().fill(palette.primary.color).frame(width: 7, height: 7)
                }
                .frame(width: 17, height: 17)
                coloredLine
            }
            .padding(4)
            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 5))
        case .immersiveCard:
            VStack(alignment: .leading, spacing: 1.5) {
                Text("When midnight…")
                    .font(.system(size: 7.5, weight: .regular))
                    .foregroundStyle(.white.opacity(0.38))
                    .lineLimit(1)
                coloredLine
                Text("逐字跃动的节拍")
                    .font(.system(size: 7.5, weight: .regular))
                    .foregroundStyle(.white.opacity(0.48))
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.black.opacity(0.42))
                    .overlay(
                        FluidAuroraBackground(palette: palette, animating: false, intensity: 0.45)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(LL.refractionRim, lineWidth: 0.75)
                    )
            )
            .offset(y: -4)
        }
    }
}

// MARK: - 3x2 Mini Screen 6-Anchor Picker (120 x 72)

private struct MiniScreenAnchorPicker: View {
    let selected: FloatingAnchor
    let onSelect: (FloatingAnchor) -> Void

    private let topRow: [FloatingAnchor] = [.topLeading, .topCenter, .topTrailing]
    private let bottomRow: [FloatingAnchor] = [.bottomLeading, .bottomCenter, .bottomTrailing]

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.16), lineWidth: LL.hairline)
                    )

                VStack(spacing: 0) {
                    // Mini menu bar
                    Rectangle()
                        .fill(Color.primary.opacity(0.10))
                        .frame(height: 6)

                    // 3x2 Anchor dots
                    VStack {
                        anchorRow(topRow)
                        Spacer()
                        anchorRow(bottomRow)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                    // Mini Dock
                    Capsule()
                        .fill(Color.primary.opacity(0.16))
                        .frame(width: 44, height: 4)
                        .padding(.bottom, 4)
                }
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .frame(width: 120, height: 72)

            Text(selected.displayName)
                .font(LL.Typography.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func anchorRow(_ anchors: [FloatingAnchor]) -> some View {
        HStack {
            ForEach(Array(anchors.enumerated()), id: \.element) { idx, anchor in
                if idx > 0 { Spacer() }
                let isSelected = (selected == anchor)
                Button {
                    onSelect(anchor)
                } label: {
                    ZStack {
                        Circle()
                            .fill(isSelected ? Color.accentColor.opacity(0.22) : .clear)
                            .frame(width: 16, height: 16)
                        Circle()
                            .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.32))
                            .frame(width: isSelected ? 8 : 6, height: isSelected ? 8 : 6)
                    }
                    .frame(width: 18, height: 18)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(anchor.displayName)
                .accessibilityLabel(anchor.displayName)
            }
        }
    }
}
