import SwiftUI

/// Pure motion curves for Apple Music Sing-style word-level elastic lift, micro-scale, and specular sweep.
/// Automatically gates motion off in `.minimal` power-saving mode.
public enum KaraokeWordMotion: Sendable {
    public static func verticalLift(progress: Double, intensity: AnimationIntensity) -> CGFloat {
        guard intensity != .minimal, progress > 0, progress < 1 else { return 0 }
        let amplitude: Double = (intensity == .vivid) ? 1.8 : 1.1
        return CGFloat(-amplitude * sin(.pi * progress))
    }

    public static func scaleFactor(progress: Double, intensity: AnimationIntensity) -> CGFloat {
        guard intensity != .minimal, progress > 0, progress < 1 else { return 1.0 }
        let gain: Double = (intensity == .vivid) ? 0.035 : 0.020
        return CGFloat(1.0 + gain * sin(.pi * progress))
    }

    public static func enablesSpecularSweep(intensity: AnimationIntensity) -> Bool {
        intensity != .minimal
    }
}

/// Wraps individual lyric word segments cleanly across lines with configurable horizontal alignment.
public struct KaraokeWordFlowLayout: Layout {
    public let alignment: LyricTextAlignment
    public let rowSpacing: CGFloat

    public init(alignment: LyricTextAlignment, rowSpacing: CGFloat = 4) {
        self.alignment = alignment
        self.rowSpacing = rowSpacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 600
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let totalHeight = rows.reduce(0) { $0 + $1.height } + max(0, CGFloat(rows.count - 1)) * rowSpacing
        let widest = rows.map(\.width).max() ?? 0
        return CGSize(width: min(maxWidth, widest), height: totalHeight)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            let startX: CGFloat
            switch alignment {
            case .leading:
                startX = bounds.minX
            case .center:
                startX = bounds.minX + (bounds.width - row.width) / 2.0
            case .trailing:
                startX = bounds.maxX - row.width
            }

            var x = startX
            for item in row.items {
                let size = item.size
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2.0),
                    proposal: ProposedViewSize(width: size.width, height: size.height)
                )
                x += size.width
            }
            y += row.height + rowSpacing
        }
    }

    private struct RowItem {
        let index: Int
        let size: CGSize
    }

    private struct Row {
        var items: [RowItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()

        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !current.items.isEmpty && current.width + size.width > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.items.append(RowItem(index: index, size: size))
            current.width += size.width
            current.height = max(current.height, size.height)
        }
        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }
}

public struct KaraokeTextView: View {
    public let line: LyricLine
    public let currentTime: Double
    public let progress: Double
    public let isActive: Bool
    public let font: Font
    public let config: ThemeConfig
    public let palette: ArtworkPalette
    public let singleLineOnly: Bool

    public init(
        line: LyricLine,
        currentTime: Double,
        progress: Double,
        isActive: Bool,
        font: Font,
        config: ThemeConfig,
        palette: ArtworkPalette,
        singleLineOnly: Bool = false
    ) {
        self.line = line
        self.currentTime = currentTime
        self.progress = min(max(progress, 0), 1)
        self.isActive = isActive
        self.font = font
        self.config = config
        self.palette = palette
        self.singleLineOnly = singleLineOnly
    }

    private var highlightColors: [Color] {
        if config.useArtworkAccent {
            return [palette.accent.color, palette.primary.color.opacity(0.95), palette.secondary.color]
        }
        return [config.highlightColor.color, config.highlightSecondaryColor.color]
    }

    private var inactiveColor: Color {
        config.inactiveColor.color
    }

    private var specularTint: Color {
        config.isLightSurface
            ? highlightColors.last?.opacity(0.45) ?? Color.white.opacity(0.32)
            : Color.white.opacity(0.68)
    }

    public var body: some View {
        Group {
            if isActive && line.hasWordTiming && line.words.count <= 42 {
                if singleLineOnly {
                    singleLineWordKaraokeBody
                } else {
                    wordLevelKaraokeBody
                }
            } else if isActive {
                lineLevelSweepBody
            } else {
                plainInactiveBody
            }
        }
    }

    @ViewBuilder
    private var singleLineWordKaraokeBody: some View {
        HStack(spacing: 0) {
            ForEach(Array(line.words.enumerated()), id: \.offset) { _, word in
                wordSegment(for: word)
            }
        }
    }

    @ViewBuilder
    private var wordLevelKaraokeBody: some View {
        KaraokeWordFlowLayout(alignment: config.textAlignment, rowSpacing: 3) {
            ForEach(Array(line.words.enumerated()), id: \.offset) { _, word in
                wordSegment(for: word)
            }
        }
    }

    @ViewBuilder
    private func wordSegment(for word: LyricWord) -> some View {
        let wordProgress: Double = {
            if currentTime <= word.startTime { return 0 }
            if currentTime >= word.endTime { return 1 }
            return (currentTime - word.startTime) / max(0.02, word.duration)
        }()
        let isSingingNow = wordProgress > 0.01 && wordProgress < 0.99
        let lift = KaraokeWordMotion.verticalLift(progress: wordProgress, intensity: config.animationIntensity)
        let scale = KaraokeWordMotion.scaleFactor(progress: wordProgress, intensity: config.animationIntensity)

        singleSegmentView(text: word.text, progress: wordProgress, isCurrentlyActive: isSingingNow)
            .scaleEffect(scale, anchor: .bottom)
            .offset(y: lift)
    }

    @ViewBuilder
    private func singleSegmentView(text: String, progress: Double, isCurrentlyActive: Bool) -> some View {
        let clamped = min(max(progress, 0), 1)
        let softEdge = 0.16
        let startFade = max(0, clamped - softEdge * 0.5)
        let endFade = min(1, clamped + softEdge * 0.5)
        let showSpecular = KaraokeWordMotion.enablesSpecularSweep(intensity: config.animationIntensity)
            && clamped > 0.01 && clamped < 0.99

        ZStack(alignment: .leading) {
            baseStyledText(text)
                .foregroundStyle(inactiveColor)

            if clamped > 0.001 {
                ZStack(alignment: .leading) {
                    plainText(text)
                        .foregroundStyle(
                            LinearGradient(
                                colors: highlightColors,
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .white, location: 0),
                                    .init(color: .white, location: startFade),
                                    .init(color: .clear, location: max(startFade + 0.001, endFade)),
                                    .init(color: .clear, location: 1)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )

                    if showSpecular {
                        // Glyph-masked ~14pt specular sheen strictly following the sung leading edge (zero GeometryReader layout cost).
                        let halfBand = 0.20
                        let lead = max(0, clamped - halfBand)
                        let trail = min(1, clamped + halfBand)
                        plainText(text)
                            .foregroundStyle(specularTint)
                            .mask(
                                LinearGradient(
                                    stops: [
                                        .init(color: .clear, location: lead),
                                        .init(color: .white, location: clamped),
                                        .init(color: .clear, location: max(clamped + 0.001, trail))
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                    }
                }
                .compositingGroup()
                .shadow(
                    color: config.enableTextGlow ? highlightColors[0].opacity(isCurrentlyActive ? 0.35 : 0.20) : .clear,
                    radius: isCurrentlyActive ? 6 : 4
                )
            }
        }
    }

    @ViewBuilder
    private var lineLevelSweepBody: some View {
        let clamped = min(max(progress, 0), 1)
        let feather = 0.10
        let solidEnd = max(0, clamped - feather * 0.5)
        let clearStart = min(1, clamped + feather * 0.5)
        let showSpecular = KaraokeWordMotion.enablesSpecularSweep(intensity: config.animationIntensity)
            && clamped > 0.01 && clamped < 0.99

        ZStack {
            baseStyledText(line.text)
                .foregroundStyle(inactiveColor)
                .multilineTextAlignment(config.textAlignment.multilineAlignment)

            ZStack {
                plainText(line.text)
                    .foregroundStyle(
                        LinearGradient(
                            colors: highlightColors,
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .multilineTextAlignment(config.textAlignment.multilineAlignment)
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .white, location: 0),
                                .init(color: .white, location: solidEnd),
                                .init(color: .clear, location: max(solidEnd + 0.001, clearStart)),
                                .init(color: .clear, location: 1)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )

                if showSpecular {
                    let halfBand = 0.045
                    let lead = max(0, clamped - halfBand)
                    let trail = min(1, clamped + halfBand)
                    plainText(line.text)
                        .foregroundStyle(specularTint)
                        .multilineTextAlignment(config.textAlignment.multilineAlignment)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: lead),
                                    .init(color: .white, location: clamped),
                                    .init(color: .clear, location: max(clamped + 0.001, trail))
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                }
            }
            .compositingGroup()
            .shadow(color: config.enableTextGlow ? highlightColors[0].opacity(0.35) : .clear, radius: 6)
            .opacity(clamped > 0.001 ? 1 : 0)
        }
    }

    @ViewBuilder
    private var plainInactiveBody: some View {
        baseStyledText(line.text)
            .foregroundStyle(inactiveColor)
            .multilineTextAlignment(config.textAlignment.multilineAlignment)
    }

    private func plainText(_ text: String) -> some View {
        let compactLatin = text.utf8.allSatisfy { $0 < 128 }
        return Text(text)
            .font(font)
            .tracking(compactLatin ? -0.15 : 0)
            .lineLimit(singleLineOnly ? 1 : nil)
    }

    private func baseStyledText(_ text: String) -> some View {
        plainText(text)
            .shadow(color: config.enableTextShadow ? .black.opacity(0.60) : .clear, radius: 1, y: 0.5)
            .shadow(color: config.enableTextShadow ? .black.opacity(0.35) : .clear, radius: 4, y: 1)
            .shadow(color: config.enableTextShadow ? .black.opacity(0.22) : .clear, radius: 14, y: 3)
    }
}
