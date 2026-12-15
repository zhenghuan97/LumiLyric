import AppKit
import SwiftUI

public struct VisualEffectBackground: NSViewRepresentable {
    public let material: NSVisualEffectView.Material
    public let blendingMode: NSVisualEffectView.BlendingMode
    public let isLight: Bool

    public init(
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        isLight: Bool = false
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.isLight = isLight
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = true
        view.appearance = NSAppearance(named: isLight ? .aqua : .darkAqua)
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
        nsView.appearance = NSAppearance(named: isLight ? .aqua : .darkAqua)
    }
}

public struct AmbientGlowBackground: View {
    public let palette: ArtworkPalette
    public let config: ThemeConfig
    public let phase: Double

    public init(palette: ArtworkPalette, config: ThemeConfig, phase: Double = 0) {
        self.palette = palette
        self.config = config
        self.phase = phase
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: config.cardCornerRadius, style: .continuous)
        ZStack {
            if config.useGlassBlur && config.cardOpacity > 0.02 {
                VisualEffectBackground(
                    material: config.isLightSurface ? .popover : .hudWindow,
                    blendingMode: .behindWindow,
                    isLight: config.isLightSurface
                )
            }

            if config.cardOpacity > 0.01 {
                if config.useArtworkAmbientBackground && !config.isLightSurface {
                    ZStack {
                        Color.black.opacity(min(max(config.cardOpacity, 0.12), 0.30))
                        RadialGradient(
                            colors: [
                                palette.primary.color.opacity(0.22),
                                palette.primary.color.opacity(0.0)
                            ],
                            center: UnitPoint(x: 0.22, y: 0.25),
                            startRadius: 8,
                            endRadius: 260
                        )
                        RadialGradient(
                            colors: [
                                palette.secondary.color.opacity(0.16),
                                palette.secondary.color.opacity(0.0)
                            ],
                            center: UnitPoint(x: 0.80, y: 0.78),
                            startRadius: 8,
                            endRadius: 260
                        )
                    }
                    .animation(.easeInOut(duration: 1.2), value: palette)
                } else {
                    config.cardBackgroundColor.color.opacity(min(config.cardOpacity, 0.35))
                }
            }
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        config.cardBorderColor.color.opacity(config.cardOpacity > 0.02 ? 1.0 : 0.0),
                        config.cardBorderColor.color.opacity(config.cardOpacity > 0.02 ? 0.35 : 0.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: config.cardOpacity > 0.02 ? 1.0 : 0.0
            )
        )
    }
}

public struct InterludeDotsView: View {
    public let progress: Double
    public let accentColor: Color
    public let inactiveColor: Color
    public let phase: Double

    public init(progress: Double, accentColor: Color, inactiveColor: Color, phase: Double) {
        self.progress = progress
        self.accentColor = accentColor
        self.inactiveColor = inactiveColor
        self.phase = phase
    }

    public var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<3, id: \.self) { index in
                let threshold = Double(index + 1) / 3.0
                let isLit = progress >= (threshold - 0.22)
                let wave = sin(phase * 3.8 - Double(index) * 0.85)
                let scale = 0.88 + 0.26 * (wave * 0.5 + 0.5)
                let yOffset = -2.2 * wave

                Circle()
                    .fill(isLit ? accentColor : inactiveColor)
                    .frame(width: 7.5, height: 7.5)
                    .scaleEffect(scale)
                    .offset(y: yOffset)
                    .shadow(color: isLit ? accentColor.opacity(0.55) : .clear, radius: 4)
            }
        }
        .padding(.vertical, 4)
    }
}

public struct AudioEqualizerBarsView: View {
    public let isPlaying: Bool
    public let color: Color
    public let phase: Double
    public let barCount: Int
    public let maxHeight: CGFloat
    public let gradient: [Color]?
    public let organic: Bool

    public init(
        isPlaying: Bool,
        color: Color,
        phase: Double,
        barCount: Int = 4,
        maxHeight: CGFloat = 14,
        gradient: [Color]? = nil,
        organic: Bool = false
    ) {
        self.isPlaying = isPlaying
        self.color = color
        self.phase = phase
        self.barCount = barCount
        self.maxHeight = maxHeight
        self.gradient = gradient
        self.organic = organic
    }

    /// Height factor in 0.18...1 for bar `index`; settles to a calm resting height while paused.
    public static func level(index: Int, phase: Double, isPlaying: Bool, organic: Bool) -> Double {
        guard isPlaying else { return organic ? 0.18 : 0.22 }
        if organic {
            let i = Double(index)
            let a = sin(phase * (3.1 + i * 0.75) + i * 1.85)
            let b = sin(phase * (5.3 + i * 0.55) + i * 2.6)
            let c = sin(phase * 1.9 + i * 1.1)
            let raw = 0.56 + 0.34 * a + 0.18 * b + 0.08 * c
            return min(max(raw, 0.20), 1.0)
        }
        let freq = 4.2 + Double(index) * 1.15
        let raw = (sin(phase * freq + Double(index) * 1.3) + 1.0) * 0.5
        return 0.28 + 0.72 * raw
    }

    public var body: some View {
        HStack(alignment: .center, spacing: organic ? 2.0 : 2.2) {
            ForEach(0..<barCount, id: \.self) { index in
                let factor = Self.level(index: index, phase: phase, isPlaying: isPlaying, organic: organic)
                Group {
                    if let gradient, gradient.count > 1 {
                        Capsule().fill(LinearGradient(colors: gradient, startPoint: .bottom, endPoint: .top))
                    } else {
                        Capsule().fill(color)
                    }
                }
                .frame(width: organic ? 2.6 : 2.4, height: max(3.0, maxHeight * factor))
            }
        }
        .frame(height: maxHeight)
        .animation(.easeOut(duration: 0.38), value: isPlaying)
    }
}

/// Slow, silky multi-color aurora built from the album palette.
/// Ticks at ~15 fps only while `animating`; otherwise the frame is frozen and costs nothing.
public struct FluidAuroraBackground: View, Equatable {
    public let palette: ArtworkPalette
    public let animating: Bool
    public let intensity: Double
    public let frameInterval: TimeInterval
    @State private var phase: TimeInterval = 12.5
    @State private var runStart: Date?

    public init(palette: ArtworkPalette, animating: Bool, intensity: Double = 1.0, frameInterval: TimeInterval = 1.0 / 15.0) {
        self.palette = palette
        self.animating = animating
        self.intensity = min(max(intensity, 0), 1)
        self.frameInterval = frameInterval
    }

    nonisolated public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.palette == rhs.palette && lhs.animating == rhs.animating
            && lhs.intensity == rhs.intensity && lhs.frameInterval == rhs.frameInterval
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: frameInterval, paused: !animating)) { context in
            let elapsed = runStart.map { max(0, context.date.timeIntervalSince($0)) } ?? 0
            auroraLayer(t: phase + elapsed)
        }
        .onChange(of: animating, initial: true) { _, active in
            let now = Date()
            if active {
                runStart = now
            } else if let start = runStart {
                phase += max(0, now.timeIntervalSince(start))
                runStart = nil
            }
        }
        .opacity(intensity)
        .animation(.easeInOut(duration: 0.8), value: palette)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func auroraLayer(t: Double) -> some View {
        let p = palette.primary.color
        let s = palette.secondary.color
        let a = palette.accent.color
        let d = palette.deep.color
        if #available(macOS 15.0, *) {
            MeshGradient(
                width: 3,
                height: 3,
                points: Self.meshPoints(t: t),
                colors: [
                    d, p, d,
                    s, a.opacity(0.92), p,
                    d, s, d
                ],
                smoothsColors: true
            )
        } else {
            GeometryReader { geo in
                let size = geo.size
                let radius = max(size.width, size.height) * 0.72
                ZStack {
                    d
                    ForEach(0..<4, id: \.self) { index in
                        let colors = [p, s, a, p]
                        let center = Self.blobCenter(index: index, t: t)
                        RadialGradient(
                            colors: [colors[index].opacity(0.85), colors[index].opacity(0)],
                            center: center,
                            startRadius: 0,
                            endRadius: radius
                        )
                    }
                }
            }
        }
    }

    /// 3x3 mesh control points; corners are pinned and interior points drift along slow Lissajous paths.
    public static func meshPoints(t: Double) -> [SIMD2<Float>] {
        let s1 = Float(sin(t * 0.21))
        let c1 = Float(cos(t * 0.17))
        let s2 = Float(sin(t * 0.29 + 1.3))
        let c2 = Float(cos(t * 0.25 + 0.7))
        return [
            SIMD2(0, 0), SIMD2(0.5 + 0.16 * s1, 0), SIMD2(1, 0),
            SIMD2(0, 0.5 + 0.14 * c1), SIMD2(0.5 + 0.18 * s2, 0.5 + 0.16 * c2), SIMD2(1, 0.5 + 0.14 * s1),
            SIMD2(0, 1), SIMD2(0.5 + 0.16 * c2, 1), SIMD2(1, 1)
        ]
    }

    static func blobCenter(index: Int, t: Double) -> UnitPoint {
        let i = Double(index)
        return UnitPoint(
            x: 0.5 + 0.38 * sin(t * (0.13 + i * 0.04) + i * 1.7),
            y: 0.5 + 0.34 * cos(t * (0.11 + i * 0.05) + i * 2.3)
        )
    }
}
