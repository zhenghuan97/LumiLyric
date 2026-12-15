import AppKit
import Foundation
import SwiftUI

public struct RGBA: Codable, Sendable, Equatable, Hashable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
        self.alpha = min(max(alpha, 0), 1)
    }

    public init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: alpha)
    }

    public init(nsColor: NSColor) {
        let converted = nsColor.usingColorSpace(.sRGB) ?? nsColor
        self.init(
            red: Double(converted.redComponent),
            green: Double(converted.greenComponent),
            blue: Double(converted.blueComponent),
            alpha: Double(converted.alphaComponent)
        )
    }

    public var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    public var relativeLuminance: Double {
        func linearize(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(red) + 0.7152 * linearize(green) + 0.0722 * linearize(blue)
    }

    public func blended(with other: RGBA, fraction: Double) -> RGBA {
        let t = min(max(fraction, 0), 1)
        return RGBA(
            red: red + (other.red - red) * t,
            green: green + (other.green - green) * t,
            blue: blue + (other.blue - blue) * t,
            alpha: alpha + (other.alpha - alpha) * t
        )
    }

    public func withAlpha(_ newAlpha: Double) -> RGBA {
        RGBA(red: red, green: green, blue: blue, alpha: newAlpha)
    }
}

public enum FloatingStyle: String, Codable, CaseIterable, Sendable {
    case subtitle, glassStrip, immersiveCard, vinylMini

    public var displayName: String {
        switch self {
        case .subtitle: return "字幕"
        case .glassStrip: return "玻璃条"
        case .immersiveCard: return "浮卡"
        case .vinylMini: return "黑胶"
        }
    }

    var next: Self {
        switch self {
        case .subtitle: .glassStrip
        case .glassStrip: .immersiveCard
        case .immersiveCard: .vinylMini
        case .vinylMini: .subtitle
        }
    }
}

public enum FloatingAnchor: String, Codable, CaseIterable, Sendable {
    case bottomCenter, topCenter, bottomLeading, bottomTrailing, topLeading, topTrailing, custom

    public var displayName: String {
        switch self {
        case .bottomCenter: return "下方居中"
        case .topCenter: return "上方居中"
        case .bottomLeading: return "左下角"
        case .bottomTrailing: return "右下角"
        case .topLeading: return "左上角"
        case .topTrailing: return "右上角"
        case .custom: return "自定义"
        }
    }
}

public enum LyricTextEffect: String, Codable, CaseIterable, Sendable {
    case cinemaShadow, crispOutline, softGlow, none

    public var displayName: String {
        switch self {
        case .cinemaShadow: return "柔和投影"
        case .crispOutline: return "光学描边"
        case .softGlow: return "微光"
        case .none: return "无"
        }
    }
}

/// User-facing text ink preference: follow the theme / backdrop, or force light or dark lyrics.
public enum LyricInkMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto, light, dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动"
        case .light: return "浅字"
        case .dark: return "深字"
        }
    }

    public var symbolName: String {
        switch self {
        case .auto: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon.fill"
        }
    }

    public var next: LyricInkMode {
        switch self {
        case .auto: return .light
        case .light: return .dark
        case .dark: return .auto
        }
    }

    /// Tolerant parsing so stale, foreign, or hand-edited values never break theme decoding.
    public static func parse(_ raw: String?) -> LyricInkMode {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !value.isEmpty else {
            return .auto
        }
        switch value {
        case "light", "white", "浅字", "白字", "浅色": return .light
        case "dark", "black", "深字", "黑字", "深色": return .dark
        default: return .auto
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self = Self.parse(try? container.decode(String.self))
    }
}

/// The concrete ink a lyric surface renders with after preferences and backdrop sampling are resolved.
public enum ResolvedLyricInk: String, Sendable, Equatable {
    case light, dark
}

/// One-tap color chips shown under the color wells in Settings.
public enum LyricColorPreset: String, CaseIterable, Sendable, Identifiable {
    case cinemaWhite, charcoal, seaSaltBlue, amberGold, sakuraPink, neonCyan

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cinemaWhite: return "影院白"
        case .charcoal: return "深炭黑"
        case .seaSaltBlue: return "海盐蓝"
        case .amberGold: return "琥珀金"
        case .sakuraPink: return "樱花粉"
        case .neonCyan: return "霓虹青"
        }
    }

    public var highlight: RGBA {
        switch self {
        case .cinemaWhite: return RGBA(hex: 0xFFFFFF)
        case .charcoal: return RGBA(hex: 0x181B22)
        case .seaSaltBlue: return RGBA(hex: 0x9AD8FF)
        case .amberGold: return RGBA(hex: 0xFFD27A)
        case .sakuraPink: return RGBA(hex: 0xFFB3D1)
        case .neonCyan: return RGBA(hex: 0x5CFFF5)
        }
    }

    public var secondary: RGBA {
        switch self {
        case .cinemaWhite: return RGBA(hex: 0xE8F0FF)
        case .charcoal: return RGBA(hex: 0x3A4A6B)
        case .seaSaltBlue: return RGBA(hex: 0x5AA9FF)
        case .amberGold: return RGBA(hex: 0xF5A524)
        case .sakuraPink: return RGBA(hex: 0xFF7EB6)
        case .neonCyan: return RGBA(hex: 0x7AA8FF)
        }
    }

    public var isDarkInk: Bool { self == .charcoal }

    public func matches(_ config: ThemeConfig) -> Bool {
        !config.useArtworkAccent && config.highlightColor == highlight && config.highlightSecondaryColor == secondary
    }

    public func apply(to config: inout ThemeConfig) {
        config.highlightColor = highlight
        config.highlightSecondaryColor = secondary
        config.useArtworkAccent = false
        config.inkOverride = nil
        if isDarkInk {
            config.inactiveColor = highlight.withAlpha(0.58)
            config.translationColor = highlight.withAlpha(0.74)
            config.isLightSurface = true
            config.cardBorderColor = RGBA(hex: 0x0F172A, alpha: 0.12)
        } else {
            config.inactiveColor = highlight.blended(with: RGBA(hex: 0xFFFFFF), fraction: 0.65).withAlpha(0.55)
            config.translationColor = highlight.blended(with: RGBA(hex: 0xFFFFFF), fraction: 0.72).withAlpha(0.84)
            config.isLightSurface = false
            if config.cardBorderColor.relativeLuminance < 0.2 {
                config.cardBorderColor = RGBA(hex: 0xFFFFFF, alpha: 0.22)
            }
        }
    }
}

public enum PreviewBackdrop: String, Codable, CaseIterable, Sendable {
    case dark, light, wallpaper

    public var displayName: String {
        switch self {
        case .dark: return "深色"
        case .light: return "浅色"
        case .wallpaper: return "我的壁纸"
        }
    }
}

public enum FloatingLayoutMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case singleLine
    case dualLine
    case multiLineCard

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .singleLine: return "单行字幕"
        case .dualLine: return "双行预告"
        case .multiLineCard: return "多行浮卡"
        }
    }

    public var shortName: String {
        switch self {
        case .singleLine: return "单行"
        case .dualLine: return "双行"
        case .multiLineCard: return "多行浮卡"
        }
    }

    public var descriptionText: String {
        switch self {
        case .singleLine: return "无底色大字逐字推进，适合贴底或贴顶"
        case .dualLine: return "当前句高亮与下一句预告，兼顾轻量与节奏"
        case .multiLineCard: return "多行柔焦景深卡片，随进度同步滚动"
        }
    }

    public var next: FloatingLayoutMode {
        switch self {
        case .singleLine: return .dualLine
        case .dualLine: return .multiLineCard
        case .multiLineCard: return .singleLine
        }
    }
}

public enum AnimationIntensity: String, Codable, CaseIterable, Sendable, Identifiable {
    case vivid
    case gentle
    case minimal

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .vivid: return "灵动"
        case .gentle: return "柔和"
        case .minimal: return "省电"
        }
    }

    public var subtitle: String {
        switch self {
        case .vivid: return "最高 60 fps，支持逐字扫光与柔焦模糊"
        case .gentle: return "最高 40 fps 舒缓扫光，兼顾观感与能耗"
        case .minimal: return "最高 15 fps 低频刷新，菜单栏仅切句更新"
        }
    }

    public var frameInterval: TimeInterval {
        switch self {
        case .vivid: return 1.0 / 60.0
        case .gentle: return 1.0 / 40.0
        case .minimal: return 1.0 / 15.0
        }
    }

    public var springAnimation: Animation {
        switch self {
        case .vivid: return .spring(response: 0.42, dampingFraction: 0.80)
        case .gentle: return .spring(response: 0.50, dampingFraction: 0.88)
        case .minimal: return .easeOut(duration: 0.18)
        }
    }

    public var enablesDepthBlur: Bool {
        self != .minimal
    }

    public var enablesAmbientPulse: Bool {
        self == .vivid
    }
}

public enum LyricTextAlignment: String, Codable, CaseIterable, Sendable, Identifiable {
    case leading
    case center
    case trailing

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .leading: return "左对齐"
        case .center: return "居中"
        case .trailing: return "右对齐"
        }
    }

    public var swiftUIAlignment: HorizontalAlignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    public var frameAlignment: Alignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    public var multilineAlignment: TextAlignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

public enum FontFamilyOption: String, Codable, CaseIterable, Sendable, Identifiable {
    case systemSans
    case systemRounded
    case systemSerif
    case systemMono
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .systemSans: return "系统无衬线"
        case .systemRounded: return "系统圆体"
        case .systemSerif: return "系统衬线"
        case .systemMono: return "系统等宽"
        case .custom: return "本机字体"
        }
    }

    public var systemDesign: Font.Design {
        switch self {
        case .systemSans, .custom: return .default
        case .systemRounded: return .rounded
        case .systemSerif: return .serif
        case .systemMono: return .monospaced
        }
    }
}

public enum FontWeightOption: String, Codable, CaseIterable, Sendable, Identifiable {
    case regular
    case medium
    case semibold
    case bold
    case heavy

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .regular: return "常规"
        case .medium: return "中等"
        case .semibold: return "半粗"
        case .bold: return "粗体"
        case .heavy: return "特粗"
        }
    }

    public var swiftUIWeight: Font.Weight {
        switch self {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        }
    }
}

public enum ThemePresetID: String, Codable, CaseIterable, Sendable, Identifiable {
    case minimalSubtitle
    case appleMusicGlass
    case albumFlowGradient
    case cyberNeon
    case warmGlow
    case morningFrost
    case liquidGlass
    case auroraDuo

    public init(from decoder: Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: rawValue) ?? .minimalSubtitle
    }

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .minimalSubtitle: return "电影字幕"
        case .appleMusicGlass: return "琉璃浮卡"
        case .albumFlowGradient: return "专辑流光"
        case .cyberNeon: return "暗夜霓虹"
        case .warmGlow: return "暖光"
        case .morningFrost: return "晨雾"
        case .liquidGlass: return "液态镜面"
        case .auroraDuo: return "极光双色"
        }
    }

    public var subtitle: String {
        switch self {
        case .minimalSubtitle: return "无底色白字，柔和投影"
        case .appleMusicGlass: return "毛玻璃多行，专辑氛围色"
        case .albumFlowGradient: return "高亮跟随封面取色"
        case .cyberNeon: return "青紫微光，适合深色桌面"
        case .warmGlow: return "琥珀色调，柔和耐看"
        case .morningFrost: return "浅色玻璃，适合浅色壁纸"
        case .liquidGlass: return "高折光微玻璃，黑白底都清晰"
        case .auroraDuo: return "双色流光扫过，逐字有层次"
        }
    }

    /// Flagship presets impose their own text effect; legacy presets keep the user's choice.
    public var isFlagship: Bool {
        self == .liquidGlass || self == .auroraDuo
    }

    public var previewSwatchColors: [RGBA] {
        switch self {
        case .liquidGlass:
            return [RGBA(hex: 0xF4F6FA), RGBA(hex: 0x8FB8FF), RGBA(hex: 0xFFFFFF)]
        case .auroraDuo:
            return [RGBA(hex: 0x0E0B1F), RGBA(hex: 0x7DF9FF), RGBA(hex: 0xFF7AD9)]
        case .appleMusicGlass:
            return [RGBA(hex: 0x1E2235), RGBA(hex: 0x4E68D8), RGBA(hex: 0xFFFFFF)]
        case .minimalSubtitle:
            return [RGBA(hex: 0x111318), RGBA(hex: 0x333844), RGBA(hex: 0xFFFFFF)]
        case .albumFlowGradient:
            return [RGBA(hex: 0x241638), RGBA(hex: 0xFF5FA2), RGBA(hex: 0x5CE1E6)]
        case .cyberNeon:
            return [RGBA(hex: 0x0B0F26), RGBA(hex: 0x7A3BFF), RGBA(hex: 0x36F9F6)]
        case .warmGlow:
            return [RGBA(hex: 0x2B1B12), RGBA(hex: 0xF59E0B), RGBA(hex: 0xFFE8C2)]
        case .morningFrost:
            return [RGBA(hex: 0xEEF2F8), RGBA(hex: 0xCBD5E1), RGBA(hex: 0x111827)]
        }
    }
}

public struct ThemeConfig: Codable, Sendable, Equatable {
    public static let floatingWidthRange: ClosedRange<Double> = 340...960

    public var presetID: ThemePresetID
    // Optional persisted values allow synthesized decoding of the original v1 themes.
    public var floatingStyle: FloatingStyle?
    public var vinylWidth: Double?
    public var floatingAnchor: FloatingAnchor?
    public var floatingRelativeOrigin: CGPoint?
    public var floatingScreenID: UInt32?
    public var subtitleMaxWidth: Double?
    public var hoverRevealControls: Bool?
    public var notchLiveUpdates: Bool?
    public var notchIslandPinned: Bool?
    public var resolvedNotchIslandPinned: Bool { notchIslandPinned ?? false }
    public var notchShowNextLine: Bool?
    public var resolvedNotchShowNextLine: Bool { notchShowNextLine ?? false }
    /// Compact one-line lyric capsule below the collapsed notch; defaults to shown (`true`).
    public var notchCompactLyricEnabled: Bool?
    public var resolvedNotchCompactLyricEnabled: Bool { notchCompactLyricEnabled ?? true }
    public var menuBarFollowScroll: Bool?
    public var showNextLine: Bool?
    public var showFloatingInFullScreen: Bool?
    public var textEffect: LyricTextEffect?
    public var previewBackdrop: PreviewBackdrop?
    /// Opt-in: sample the window area behind the lyrics (needs screen recording permission).
    public var autoContrastBackdrop: Bool?
    /// Light / dark ink preference; `nil` decodes legacy themes as `.auto`.
    public var inkOverride: LyricInkMode?

    public var resolvedFloatingStyle: FloatingStyle {
        floatingStyle ?? (layoutMode == .multiLineCard ? .immersiveCard : .subtitle)
    }

    public var layoutMode: FloatingLayoutMode
    public var animationIntensity: AnimationIntensity

    public var fontFamily: FontFamilyOption
    public var customFontName: String
    public var primaryFontSize: Double
    public var translationFontSize: Double
    public var fontWeight: FontWeightOption
    public var lineSpacing: Double
    public var textAlignment: LyricTextAlignment

    public var useArtworkAccent: Bool
    public var useArtworkAmbientBackground: Bool
    public var highlightColor: RGBA
    public var highlightSecondaryColor: RGBA
    public var inactiveColor: RGBA
    public var translationColor: RGBA
    public var cardBackgroundColor: RGBA
    public var cardBorderColor: RGBA
    public var cardOpacity: Double
    public var cardCornerRadius: Double
    public var useGlassBlur: Bool
    public var isLightSurface: Bool

    public var enableTextShadow: Bool
    public var enableTextStroke: Bool
    public var enableTextGlow: Bool

    public var showArtworkInFloating: Bool
    public var enableSpotifySource: Bool? = true
    public var enableAppleMusicSource: Bool? = true
    public var enableNetEaseSource: Bool? = true
    public var showRomanization: Bool? = false
    public var convertTraditionalToSimplified: Bool? = false
    public var showTranslation: Bool
    public var showInterludeDots: Bool

    public var showFloatingWindow: Bool
    public var showMenuBarLyrics: Bool
    public var showNotchPill: Bool
    public var menuBarMaxWidth: Double

    public var floatingClickThrough: Bool
    public var floatingAlwaysOnTop: Bool
    public var floatingWidth: Double
    public var floatingOriginX: Double?
    public var floatingOriginY: Double?

    public var launchAtLogin: Bool
    public var globalHotkeysEnabled: Bool
    public var autoHideInstrumental: Bool? = true
    public var excludedAppBundleIDs: [String]? = []

    public var resolvedAutoHideInstrumental: Bool {
        autoHideInstrumental ?? true
    }

    public var resolvedExcludedAppBundleIDs: [String] {
        excludedAppBundleIDs ?? []
    }

    public init(
        presetID: ThemePresetID,
        layoutMode: FloatingLayoutMode,
        floatingStyle: FloatingStyle? = nil,
        animationIntensity: AnimationIntensity,
        fontFamily: FontFamilyOption,
        customFontName: String,
        primaryFontSize: Double,
        translationFontSize: Double,
        fontWeight: FontWeightOption,
        lineSpacing: Double,
        textAlignment: LyricTextAlignment,
        useArtworkAccent: Bool,
        useArtworkAmbientBackground: Bool,
        highlightColor: RGBA,
        highlightSecondaryColor: RGBA,
        inactiveColor: RGBA,
        translationColor: RGBA,
        cardBackgroundColor: RGBA,
        cardBorderColor: RGBA,
        cardOpacity: Double,
        cardCornerRadius: Double,
        useGlassBlur: Bool,
        isLightSurface: Bool,
        enableTextShadow: Bool,
        enableTextStroke: Bool,
        enableTextGlow: Bool,
        showArtworkInFloating: Bool,
        showTranslation: Bool,
        showInterludeDots: Bool,
        showFloatingWindow: Bool = true,
        showMenuBarLyrics: Bool = true,
        showNotchPill: Bool = false,
        menuBarMaxWidth: Double = 220,
        floatingClickThrough: Bool = false,
        floatingAlwaysOnTop: Bool = true,
        floatingWidth: Double = 520,
        floatingOriginX: Double? = nil,
        floatingOriginY: Double? = nil,
        launchAtLogin: Bool = false,
        globalHotkeysEnabled: Bool = true
    ) {
        self.presetID = presetID
        self.layoutMode = layoutMode
        self.floatingStyle = floatingStyle
        self.animationIntensity = animationIntensity
        self.fontFamily = fontFamily
        self.customFontName = customFontName
        self.primaryFontSize = primaryFontSize
        self.translationFontSize = translationFontSize
        self.fontWeight = fontWeight
        self.lineSpacing = lineSpacing
        self.textAlignment = textAlignment
        self.useArtworkAccent = useArtworkAccent
        self.useArtworkAmbientBackground = useArtworkAmbientBackground
        self.highlightColor = highlightColor
        self.highlightSecondaryColor = highlightSecondaryColor
        self.inactiveColor = inactiveColor
        self.translationColor = translationColor
        self.cardBackgroundColor = cardBackgroundColor
        self.cardBorderColor = cardBorderColor
        self.cardOpacity = cardOpacity
        self.cardCornerRadius = cardCornerRadius
        self.useGlassBlur = useGlassBlur
        self.isLightSurface = isLightSurface
        self.enableTextShadow = enableTextShadow
        self.enableTextStroke = enableTextStroke
        self.enableTextGlow = enableTextGlow
        self.showArtworkInFloating = showArtworkInFloating
        self.showTranslation = showTranslation
        self.showInterludeDots = showInterludeDots
        self.showFloatingWindow = showFloatingWindow
        self.showMenuBarLyrics = showMenuBarLyrics
        self.showNotchPill = showNotchPill
        self.menuBarMaxWidth = menuBarMaxWidth
        self.floatingClickThrough = floatingClickThrough
        self.floatingAlwaysOnTop = floatingAlwaysOnTop
        self.floatingWidth = floatingWidth
        self.floatingOriginX = floatingOriginX
        self.floatingOriginY = floatingOriginY
        self.launchAtLogin = launchAtLogin
        self.globalHotkeysEnabled = globalHotkeysEnabled
    }

    public static func preset(_ presetID: ThemePresetID) -> ThemeConfig {
        switch presetID {
        case .appleMusicGlass:
            return ThemeConfig(
                presetID: .appleMusicGlass,
                layoutMode: .multiLineCard,
                floatingStyle: .immersiveCard,
                animationIntensity: .vivid,
                fontFamily: .systemRounded,
                customFontName: "PingFang SC",
                primaryFontSize: 24,
                translationFontSize: 15,
                fontWeight: .bold,
                lineSpacing: 12,
                textAlignment: .leading,
                useArtworkAccent: false,
                useArtworkAmbientBackground: true,
                highlightColor: RGBA(hex: 0xFFFFFF, alpha: 1.0),
                highlightSecondaryColor: RGBA(hex: 0xE5EEFF, alpha: 1.0),
                inactiveColor: RGBA(hex: 0xFFFFFF, alpha: 0.44),
                translationColor: RGBA(hex: 0xE8EEFA, alpha: 0.78),
                cardBackgroundColor: RGBA(hex: 0x121520, alpha: 1.0),
                cardBorderColor: RGBA(hex: 0xFFFFFF, alpha: 0.22),
                cardOpacity: 0.18,
                cardCornerRadius: 24,
                useGlassBlur: true,
                isLightSurface: false,
                enableTextShadow: true,
                enableTextStroke: false,
                enableTextGlow: true,
                showArtworkInFloating: true,
                showTranslation: true,
                showInterludeDots: true
            )
        case .minimalSubtitle:
            return ThemeConfig(
                presetID: .minimalSubtitle,
                layoutMode: .singleLine,
                floatingStyle: .subtitle,
                animationIntensity: .gentle,
                fontFamily: .systemSans,
                customFontName: "PingFang SC",
                primaryFontSize: 26,
                translationFontSize: 15,
                fontWeight: .semibold,
                lineSpacing: 8,
                textAlignment: .center,
                useArtworkAccent: false,
                useArtworkAmbientBackground: false,
                highlightColor: RGBA(hex: 0xFFFFFF, alpha: 1.0),
                highlightSecondaryColor: RGBA(hex: 0xD6E8FF, alpha: 1.0),
                inactiveColor: RGBA(hex: 0xFFFFFF, alpha: 0.52),
                translationColor: RGBA(hex: 0xF3F6FA, alpha: 0.85),
                cardBackgroundColor: RGBA(hex: 0x000000, alpha: 1.0),
                cardBorderColor: RGBA(hex: 0xFFFFFF, alpha: 0.0),
                cardOpacity: 0.0,
                cardCornerRadius: 16,
                useGlassBlur: false,
                isLightSurface: false,
                enableTextShadow: true,
                enableTextStroke: false,
                enableTextGlow: true,
                showArtworkInFloating: false,
                showTranslation: true,
                showInterludeDots: true
            )
        case .albumFlowGradient:
            return ThemeConfig(
                presetID: .albumFlowGradient,
                layoutMode: .dualLine,
                floatingStyle: .glassStrip,
                animationIntensity: .vivid,
                fontFamily: .systemRounded,
                customFontName: "PingFang SC",
                primaryFontSize: 26,
                translationFontSize: 15,
                fontWeight: .heavy,
                lineSpacing: 10,
                textAlignment: .center,
                useArtworkAccent: true,
                useArtworkAmbientBackground: true,
                highlightColor: RGBA(hex: 0xFF72B6, alpha: 1.0),
                highlightSecondaryColor: RGBA(hex: 0x67E8F9, alpha: 1.0),
                inactiveColor: RGBA(hex: 0xFFFFFF, alpha: 0.42),
                translationColor: RGBA(hex: 0xF1E9FF, alpha: 0.82),
                cardBackgroundColor: RGBA(hex: 0x161124, alpha: 1.0),
                cardBorderColor: RGBA(hex: 0xFFFFFF, alpha: 0.24),
                cardOpacity: 0.18,
                cardCornerRadius: 24,
                useGlassBlur: true,
                isLightSurface: false,
                enableTextShadow: true,
                enableTextStroke: false,
                enableTextGlow: true,
                showArtworkInFloating: true,
                showTranslation: true,
                showInterludeDots: true
            )
        case .cyberNeon:
            return ThemeConfig(
                presetID: .cyberNeon,
                layoutMode: .multiLineCard,
                floatingStyle: .glassStrip,
                animationIntensity: .vivid,
                fontFamily: .systemSans,
                customFontName: "PingFang SC",
                primaryFontSize: 24,
                translationFontSize: 14,
                fontWeight: .bold,
                lineSpacing: 12,
                textAlignment: .leading,
                useArtworkAccent: false,
                useArtworkAmbientBackground: false,
                highlightColor: RGBA(hex: 0x3CF9F4, alpha: 1.0),
                highlightSecondaryColor: RGBA(hex: 0xC084FC, alpha: 1.0),
                inactiveColor: RGBA(hex: 0xC4B5FD, alpha: 0.42),
                translationColor: RGBA(hex: 0xA5F3FC, alpha: 0.78),
                cardBackgroundColor: RGBA(hex: 0x0B0E22, alpha: 1.0),
                cardBorderColor: RGBA(hex: 0x3CF9F4, alpha: 0.42),
                cardOpacity: 0.22,
                cardCornerRadius: 22,
                useGlassBlur: true,
                isLightSurface: false,
                enableTextShadow: true,
                enableTextStroke: false,
                enableTextGlow: true,
                showArtworkInFloating: true,
                showTranslation: true,
                showInterludeDots: true
            )
        case .warmGlow:
            return ThemeConfig(
                presetID: .warmGlow,
                layoutMode: .dualLine,
                floatingStyle: .glassStrip,
                animationIntensity: .gentle,
                fontFamily: .systemSerif,
                customFontName: "PingFang SC",
                primaryFontSize: 25,
                translationFontSize: 15,
                fontWeight: .semibold,
                lineSpacing: 11,
                textAlignment: .center,
                useArtworkAccent: false,
                useArtworkAmbientBackground: false,
                highlightColor: RGBA(hex: 0xFFE5B4, alpha: 1.0),
                highlightSecondaryColor: RGBA(hex: 0xFBBF24, alpha: 1.0),
                inactiveColor: RGBA(hex: 0xFDE68A, alpha: 0.42),
                translationColor: RGBA(hex: 0xFEF3C7, alpha: 0.78),
                cardBackgroundColor: RGBA(hex: 0x261810, alpha: 1.0),
                cardBorderColor: RGBA(hex: 0xF59E0B, alpha: 0.30),
                cardOpacity: 0.18,
                cardCornerRadius: 24,
                useGlassBlur: true,
                isLightSurface: false,
                enableTextShadow: true,
                enableTextStroke: false,
                enableTextGlow: true,
                showArtworkInFloating: true,
                showTranslation: true,
                showInterludeDots: true
            )
        case .morningFrost:
            return ThemeConfig(
                presetID: .morningFrost,
                layoutMode: .multiLineCard,
                floatingStyle: .glassStrip,
                animationIntensity: .gentle,
                fontFamily: .systemRounded,
                customFontName: "PingFang SC",
                primaryFontSize: 23,
                translationFontSize: 14,
                fontWeight: .bold,
                lineSpacing: 11,
                textAlignment: .leading,
                useArtworkAccent: false,
                useArtworkAmbientBackground: false,
                highlightColor: RGBA(hex: 0x0F172A, alpha: 1.0),
                highlightSecondaryColor: RGBA(hex: 0x2563EB, alpha: 1.0),
                inactiveColor: RGBA(hex: 0x334155, alpha: 0.46),
                translationColor: RGBA(hex: 0x334155, alpha: 0.80),
                cardBackgroundColor: RGBA(hex: 0xF8FAFC, alpha: 1.0),
                cardBorderColor: RGBA(hex: 0x0F172A, alpha: 0.12),
                cardOpacity: 0.18,
                cardCornerRadius: 22,
                useGlassBlur: true,
                isLightSurface: true,
                enableTextShadow: false,
                enableTextStroke: false,
                enableTextGlow: false,
                showArtworkInFloating: true,
                showTranslation: true,
                showInterludeDots: true
            )
        case .liquidGlass:
            var config = ThemeConfig(
                presetID: .liquidGlass,
                layoutMode: .dualLine,
                floatingStyle: .glassStrip,
                animationIntensity: .gentle,
                fontFamily: .systemRounded,
                customFontName: "PingFang SC",
                primaryFontSize: 26,
                translationFontSize: 15,
                fontWeight: .bold,
                lineSpacing: 10,
                textAlignment: .center,
                useArtworkAccent: false,
                useArtworkAmbientBackground: true,
                highlightColor: RGBA(hex: 0xFFFFFF, alpha: 1.0),
                highlightSecondaryColor: RGBA(hex: 0xDCE9FF, alpha: 1.0),
                inactiveColor: RGBA(hex: 0xFFFFFF, alpha: 0.58),
                translationColor: RGBA(hex: 0xF1F5FF, alpha: 0.84),
                cardBackgroundColor: RGBA(hex: 0x0E1118, alpha: 1.0),
                cardBorderColor: RGBA(hex: 0xFFFFFF, alpha: 0.30),
                cardOpacity: 0.26,
                cardCornerRadius: 18,
                useGlassBlur: true,
                isLightSurface: false,
                enableTextShadow: true,
                enableTextStroke: true,
                enableTextGlow: false,
                showArtworkInFloating: false,
                showTranslation: true,
                showInterludeDots: true
            )
            config.textEffect = .crispOutline
            return config
        case .auroraDuo:
            var config = ThemeConfig(
                presetID: .auroraDuo,
                layoutMode: .singleLine,
                floatingStyle: .subtitle,
                animationIntensity: .vivid,
                fontFamily: .systemRounded,
                customFontName: "PingFang SC",
                primaryFontSize: 28,
                translationFontSize: 15,
                fontWeight: .heavy,
                lineSpacing: 8,
                textAlignment: .center,
                useArtworkAccent: true,
                useArtworkAmbientBackground: false,
                highlightColor: RGBA(hex: 0x7DF9FF, alpha: 1.0),
                highlightSecondaryColor: RGBA(hex: 0xFF7AD9, alpha: 1.0),
                inactiveColor: RGBA(hex: 0xFFFFFF, alpha: 0.56),
                translationColor: RGBA(hex: 0xF3F6FA, alpha: 0.85),
                cardBackgroundColor: RGBA(hex: 0x000000, alpha: 1.0),
                cardBorderColor: RGBA(hex: 0xFFFFFF, alpha: 0.0),
                cardOpacity: 0.0,
                cardCornerRadius: 16,
                useGlassBlur: false,
                isLightSurface: false,
                enableTextShadow: true,
                enableTextStroke: true,
                enableTextGlow: false,
                showArtworkInFloating: false,
                showTranslation: true,
                showInterludeDots: true
            )
            config.textEffect = .crispOutline
            return config
        }
    }

    // MARK: - Ink (light / dark lyric text) resolution

    public var resolvedInkMode: LyricInkMode { inkOverride ?? .auto }

    /// The ink the theme was designed for.
    public var naturalInk: ResolvedLyricInk { isLightSurface ? .dark : .light }

    /// Sampling only runs when the user opted in and has not pinned light or dark text.
    public var wantsAutoContrastSampling: Bool {
        autoContrastBackdrop == true && resolvedInkMode == .auto
    }

    public var usesLiquidGlassFinish: Bool { presetID == .liquidGlass }

    public func resolvedInk(sampledBackdropIsLight: Bool?) -> ResolvedLyricInk {
        switch resolvedInkMode {
        case .light: return .light
        case .dark: return .dark
        case .auto:
            if wantsAutoContrastSampling, let sampledBackdropIsLight {
                return sampledBackdropIsLight ? .dark : .light
            }
            return naturalInk
        }
    }

    /// Returns a copy recolored for `ink`. Unchanged when the theme already renders that ink.
    public func applyingInk(_ ink: ResolvedLyricInk, accent: RGBA) -> ThemeConfig {
        guard ink != naturalInk else { return self }
        var adjusted = self
        switch ink {
        case .dark:
            let charcoal = RGBA(hex: 0x181B22)
            adjusted.highlightColor = charcoal
            adjusted.highlightSecondaryColor = ArtworkColorExtractor.clampDarkInkContrast(accent)
            adjusted.inactiveColor = charcoal.withAlpha(0.58)
            adjusted.translationColor = charcoal.withAlpha(0.74)
            adjusted.cardBorderColor = RGBA(hex: 0x0F172A, alpha: 0.12)
            adjusted.useArtworkAccent = false
            adjusted.isLightSurface = true
        case .light:
            adjusted.highlightColor = RGBA(hex: 0xFFFFFF)
            adjusted.highlightSecondaryColor = RGBA(hex: 0xE5EEFF)
            adjusted.inactiveColor = RGBA(hex: 0xFFFFFF, alpha: 0.56)
            adjusted.translationColor = RGBA(hex: 0xF3F6FA, alpha: 0.85)
            adjusted.cardBorderColor = RGBA(hex: 0xFFFFFF, alpha: 0.22)
            adjusted.isLightSurface = false
        }
        return adjusted
    }

    public func makePrimaryFont(sizeOverride: Double? = nil) -> Font {
        let size = sizeOverride ?? primaryFontSize
        if fontFamily == .custom, !customFontName.isEmpty {
            return .custom(customFontName, size: size)
        }
        return .system(size: size, weight: fontWeight.swiftUIWeight, design: fontFamily.systemDesign)
    }

    public func makeTranslationFont(sizeOverride: Double? = nil) -> Font {
        let size = sizeOverride ?? translationFontSize
        if fontFamily == .custom, !customFontName.isEmpty {
            return .custom(customFontName, size: size)
        }
        return .system(size: size, weight: .medium, design: fontFamily.systemDesign)
    }

    public func makeNSFont(sizeOverride: Double? = nil) -> NSFont {
        let size = CGFloat(sizeOverride ?? primaryFontSize)
        if fontFamily == .custom, !customFontName.isEmpty,
           let custom = NSFont(name: customFontName, size: size) {
            return custom
        }
        let weight: NSFont.Weight
        switch fontWeight {
        case .regular: weight = .regular
        case .medium: weight = .medium
        case .semibold: weight = .semibold
        case .bold: weight = .bold
        case .heavy: weight = .heavy
        }
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        let design: NSFontDescriptor.SystemDesign
        switch fontFamily {
        case .systemSans, .custom: design = .default
        case .systemRounded: design = .rounded
        case .systemSerif: design = .serif
        case .systemMono: design = .monospaced
        }
        if let descriptor = base.fontDescriptor.withDesign(design),
           let designed = NSFont(descriptor: descriptor, size: size) {
            return designed
        }
        return base
    }

    public func makeTranslationNSFont(sizeOverride: Double? = nil) -> NSFont {
        let size = CGFloat(sizeOverride ?? translationFontSize)
        if fontFamily == .custom, !customFontName.isEmpty,
           let custom = NSFont(name: customFontName, size: size) {
            return custom
        }
        let base = NSFont.systemFont(ofSize: size, weight: .medium)
        let design: NSFontDescriptor.SystemDesign
        switch fontFamily {
        case .systemSans, .custom: design = .default
        case .systemRounded: design = .rounded
        case .systemSerif: design = .serif
        case .systemMono: design = .monospaced
        }
        if let descriptor = base.fontDescriptor.withDesign(design),
           let designed = NSFont(descriptor: descriptor, size: size) {
            return designed
        }
        return base
    }
}
