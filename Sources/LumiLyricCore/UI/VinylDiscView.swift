import AppKit
import QuartzCore
import SwiftUI

public enum VinylPlaybackPolicy {
    public static func tonearmAngle(playing: Bool, visible: Bool) -> Double {
        playing && visible ? 18 : -8
    }

    public static func rotates(playing: Bool, visible: Bool, intensity: AnimationIntensity) -> Bool {
        playing && visible && intensity != .minimal
    }

    public static func rotation(elapsed: Double) -> Double {
        guard elapsed.isFinite else { return 0 }
        return ((floor(max(0, elapsed) * 15) / 15) * 24).truncatingRemainder(dividingBy: 360)
    }

    public static func width(_ preferred: Double) -> CGFloat {
        min(max(preferred, 420), 580)
    }

    public static func height(primaryFontSize: Double) -> CGFloat {
        86 + (min(max(primaryFontSize, 18), 40) - 18) * 12 / 22
    }
}

struct VinylGrooves: View {
    let tint: Color
    let grooveCount: Int

    var body: some View {
        GeometryReader { geometry in
            ForEach(0..<grooveCount, id: \.self) { index in
                let size = geometry.size.width * (0.51 + 0.43 * CGFloat(index) / CGFloat(max(1, grooveCount - 1)))
                Circle()
                    .strokeBorder(tint, lineWidth: 0.55)
                    .frame(width: size, height: size)
                    .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            }
        }
    }
}

struct VinylDiscView: View {
    let artwork: NSImage?
    let tint: Color
    let playing: Bool
    let visible: Bool
    let intensity: AnimationIntensity
    let now: Double
    @State private var accumulated = 0.0
    @State private var startedAt: Double?

    private var rotates: Bool {
        VinylPlaybackPolicy.rotates(playing: playing, visible: visible, intensity: intensity)
    }

    var body: some View {
        ZStack {
            ZStack {
                Circle().fill(Color(red: 16 / 255, green: 18 / 255, blue: 22 / 255))
                VinylGrooves(tint: .white.opacity(0.20), grooveCount: 5)
                Circle().fill(AngularGradient(stops: [
                    .init(color: .clear, location: 0.04),
                    .init(color: .white.opacity(0.25), location: 0.15),
                    .init(color: .clear, location: 0.26),
                    .init(color: .clear, location: 0.55),
                    .init(color: .white.opacity(0.13), location: 0.66),
                    .init(color: .clear, location: 0.77)
                ], center: .center, angle: .degrees(45)))
                Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.5)

                ZStack {
                    Circle().fill(tint.gradient)
                    if let artwork {
                        Image(nsImage: artwork).resizable().scaledToFill()
                    } else {
                        Image(systemName: "music.note").font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .frame(width: 28, height: 28)
                .clipShape(Circle())
                .overlay { Circle().strokeBorder(.white.opacity(0.50), lineWidth: 0.5) }
                Circle().fill(metal).frame(width: 4, height: 4)
                Circle().fill(.black.opacity(0.8)).frame(width: 1.7, height: 1.7)
            }
            .rotationEffect(.degrees(VinylPlaybackPolicy.rotation(
                elapsed: accumulated + (startedAt.map { max(0, now - $0) } ?? 0)
            )))
            .shadow(color: .black.opacity(0.40), radius: 6, y: 3)

            tonearm
        }
        .frame(width: 64, height: 64)
        .onAppear { if rotates { startedAt = now } }
        .onChange(of: rotates) {
            if rotates {
                startedAt = now
            } else if let start = startedAt {
                accumulated += max(0, now - start)
                startedAt = nil
            }
        }
        .accessibilityHidden(true)
    }

    private var metal: LinearGradient {
        LinearGradient(colors: [.white, Color(white: 0.44), Color(white: 0.83)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var tonearm: some View {
        let angle = VinylPlaybackPolicy.tonearmAngle(playing: playing, visible: visible)
        return ZStack(alignment: .topTrailing) {
            Path { path in
                path.move(to: CGPoint(x: 54, y: 10))
                path.addLine(to: CGPoint(x: 55, y: 34))
                path.addQuadCurve(to: CGPoint(x: 49, y: 42), control: CGPoint(x: 55, y: 39))
            }
            .stroke(metal, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            Capsule().fill(metal)
                .frame(width: 4.3, height: 8)
                .rotationEffect(.degrees(42))
                .position(x: 48, y: 43)
        }
        .rotationEffect(.degrees(angle), anchor: UnitPoint(x: 54 / 64, y: 10 / 64))
        .animation(intensity == .minimal ? nil : .easeInOut(duration: 0.34), value: angle)
        .shadow(color: .black.opacity(0.58), radius: 1.2, y: 1)
        .overlay {
            Circle().fill(metal).frame(width: 9, height: 9).position(x: 54, y: 10)
            Circle().strokeBorder(.black.opacity(0.48), lineWidth: 0.65)
                .frame(width: 5, height: 5).position(x: 54, y: 10)
        }
    }
}

