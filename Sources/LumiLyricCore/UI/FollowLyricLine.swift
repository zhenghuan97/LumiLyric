import SwiftUI

/// A single pass through the overflowing part of a line, independent of the frame rate.
struct LyricScroll {
    private let fraction: CGFloat

    init(progress: Double) {
        let start = 0.22
        let end = 0.82
        let t = progress.isFinite ? min(max((progress - start) / (end - start), 0), 1) : 0
        fraction = t * t * (3 - 2 * t)
    }

    static func overflow(textWidth: CGFloat, viewportWidth: CGFloat) -> CGFloat {
        guard textWidth.isFinite, viewportWidth.isFinite, viewportWidth > 0 else { return 0 }
        return max(0, textWidth - viewportWidth)
    }

    func offset(textWidth: CGFloat, viewportWidth: CGFloat) -> CGFloat {
        -Self.overflow(textWidth: textWidth, viewportWidth: viewportWidth) * fraction
    }

    // Ease each mask in over the first few percent of travel to avoid a flash at either stop.
    var leftFade: Double { min(1, fraction * 20) }
    var rightFade: Double { min(1, (1 - fraction) * 20) }

    static func shouldTick(textWidth: CGFloat, viewportWidth: CGFloat, duration: TimeInterval,
                           isPlaying: Bool, isVisible: Bool) -> Bool {
        isPlaying && isVisible && duration.isFinite && duration > 0
            && overflow(textWidth: textWidth, viewportWidth: viewportWidth) > 1
    }
}

/// Short lines retain their intrinsic size and have no mask. For long lines the alignment
/// guide receives the rendered width, including tracking and rounding of individual words.
struct FollowLyricLine<Content: View>: View {
    let progress: Double
    let width: CGFloat
    var fadeWidth: CGFloat = 24
    @ViewBuilder var content: () -> Content

    var body: some View {
        let line = content().fixedSize(horizontal: true, vertical: false)
        let scroll = LyricScroll(progress: progress)
        let viewport = width.isFinite ? max(1, width) : 1
        let fade = min(0.25, fadeWidth / viewport)
        // Leave room for the karaoke word lift and glow without changing line spacing.
        let verticalBleed: CGFloat = 6

        ViewThatFits(in: .horizontal) {
            line
            line
                .alignmentGuide(.leading) { size in
                    -scroll.offset(textWidth: size.width, viewportWidth: viewport)
                }
                .frame(width: viewport, alignment: .leading)
                .padding(.vertical, verticalBleed)
                .clipped()
                .mask {
                    LinearGradient(stops: [
                        .init(color: .black.opacity(1 - scroll.leftFade), location: 0),
                        .init(color: .black, location: fade),
                        .init(color: .black, location: 1 - fade),
                        .init(color: .black.opacity(1 - scroll.rightFade), location: 1)
                    ], startPoint: .leading, endPoint: .trailing)
                }
                .padding(.vertical, -verticalBleed)
                .transaction { $0.animation = nil }
        }
        .frame(maxWidth: viewport)
        .fixedSize(horizontal: true, vertical: false)
    }
}
