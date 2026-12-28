import SwiftUI

/// Compact poster signature. Slightly wider bars keep the glass edges distinct at 24–36 pt.
struct MeloBrand: View {
    let size: CGFloat

    private let bars: [(height: CGFloat, top: UInt32, bottom: UInt32)] = [
        (0.25, 0xBC98FF, 0x7357E0),
        (0.45, 0xD1F0FF, 0x70C2FF),
        (0.60, 0xFFFFFF, 0xC2F2FF),
        (0.41, 0xE0CCFF, 0xAD7AFA),
        (0.27, 0xFFC2DB, 0xF075AD)
    ]

    var body: some View {
        HStack(spacing: size * 0.24) {
            HStack(spacing: size * 0.055) {
                ForEach(bars.indices, id: \.self) { index in
                    let bar = bars[index]
                    let tint = RGBA(hex: bar.bottom).color
                    Capsule()
                        .fill(.linearGradient(colors: [RGBA(hex: bar.top).color, tint],
                                              startPoint: .top, endPoint: .bottom))
                        .overlay {
                            Capsule().strokeBorder(
                                .linearGradient(colors: [.white.opacity(0.92), .clear, .white.opacity(0.35)],
                                                startPoint: .topLeading, endPoint: .bottomTrailing),
                                lineWidth: size * 0.018
                            )
                        }
                        .frame(width: size * 0.095, height: size * bar.height)
                        .shadow(color: tint.opacity(0.65), radius: size * 0.055)
                }
            }
            .frame(width: size, height: size)
            .background(.linearGradient(colors: [RGBA(hex: 0x101E31).color, RGBA(hex: 0x0B0C18).color,
                                                 RGBA(hex: 0x392D6B).color],
                                        startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: .rect(cornerRadius: size * 0.225, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                    .strokeBorder(.white.opacity(0.24), lineWidth: 0.5)
            }
            Text("Melo").font(.system(size: size * 0.58, weight: .bold, design: .rounded))
        }
    }
}
