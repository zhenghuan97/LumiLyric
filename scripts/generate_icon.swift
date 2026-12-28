#!/usr/bin/env swift
// Render Melo's glass waveform on a transparent macOS icon canvas.
import AppKit
import SwiftUI

struct ObsidianBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.035, green: 0.04, blue: 0.07),
                    Color(red: 0.06, green: 0.065, blue: 0.13),
                    Color(red: 0.12, green: 0.10, blue: 0.24)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            RadialGradient(
                colors: [
                    Color(red: 0.30, green: 0.22, blue: 0.62).opacity(0.42),
                    Color.clear
                ],
                center: UnitPoint(x: 0.5, y: 0.88),
                startRadius: 20,
                endRadius: 560
            )
            RadialGradient(
                colors: [
                    Color(red: 0.22, green: 0.65, blue: 0.92).opacity(0.18),
                    Color.clear
                ],
                center: UnitPoint(x: 0.25, y: 0.25),
                startRadius: 10,
                endRadius: 420
            )
        }
    }
}

struct MeloWaveIconView: View {
    let small: Bool
    // At 16 px the standard gap is only half a pixel. Snap the five bars to
    // whole pixels, with a two-pixel central peak and one-pixel gaps.
    private var pixel: CGFloat { 1024 / 16 * 1024 / 824 }

    // 5 harmonious Liquid Glass melody bars arranged in a balanced iconic wave
    let bars: [(height: CGFloat, colors: [Color], glow: Color)] = [
        (210, [Color(red: 0.68, green: 0.52, blue: 1.0), Color(red: 0.45, green: 0.34, blue: 0.88)], Color(red: 0.62, green: 0.44, blue: 1.0)),
        (390, [Color(red: 0.82, green: 0.94, blue: 1.0), Color(red: 0.44, green: 0.76, blue: 1.0)], Color(red: 0.44, green: 0.80, blue: 1.0)),
        (510, [Color.white, Color(red: 0.76, green: 0.95, blue: 1.0)], Color(red: 0.58, green: 0.92, blue: 1.0)),
        (350, [Color(red: 0.88, green: 0.80, blue: 1.0), Color(red: 0.68, green: 0.48, blue: 0.98)], Color(red: 0.72, green: 0.50, blue: 1.0)),
        (230, [Color(red: 1.0, green: 0.76, blue: 0.86), Color(red: 0.94, green: 0.46, blue: 0.68)], Color(red: 0.96, green: 0.50, blue: 0.72))
    ]

    var body: some View {
        ZStack {
            ObsidianBackdrop()

            // Ambient center aurora glow
            Ellipse()
                .fill(
                    RadialGradient(
                        colors: [
                            Color(red: 0.42, green: 0.80, blue: 1.0).opacity(0.32),
                            Color(red: 0.68, green: 0.44, blue: 0.96).opacity(0.22),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: 30,
                        endRadius: 420
                    )
                )
                .frame(width: 820, height: 640)
                .blur(radius: 30)

            HStack(spacing: small ? pixel : 42) {
                ForEach(0..<bars.count, id: \.self) { i in
                    let bar = bars[i]
                    let width = small ? pixel * (i == 2 ? 2 : 1) : 86
                    ZStack {
                        Capsule()
                            .fill(bar.glow.opacity(0.55))
                            .frame(width: width, height: bar.height)
                            .blur(radius: 28)

                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: bar.colors.map { $0.opacity(0.92) },
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: width, height: bar.height)
                            .shadow(color: Color.black.opacity(0.45), radius: 18, x: 0, y: 14)

                        // Inner glass reflection highlight
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.65), Color.white.opacity(0.05)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 50, height: max(40, bar.height - 36))
                            .offset(x: -8, y: -4)

                        // Crisp Liquid Glass specular rim
                        Capsule()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.92), bar.glow.opacity(0.55), Color.white.opacity(0.30)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 5
                            )
                            .frame(width: width, height: bar.height)
                    }
                }
            }
        }
        .frame(width: 1024, height: 1024)
    }
}

@MainActor
func renderIcon(small: Bool) -> CGImage {
    // Preserve the original 1024 pt composition inside the macOS 100 pt safe area.
    let icon = MeloWaveIconView(small: small)
        .scaleEffect(824.0 / 1024.0)
        .frame(width: 824, height: 824)
        .clipShape(RoundedRectangle(cornerRadius: 185, style: .continuous))
        .compositingGroup()
        .shadow(color: .black.opacity(0.28), radius: 18, y: 14)
        .frame(width: 1024, height: 1024)
    let renderer = ImageRenderer(content: icon)
    renderer.scale = 2
    guard let image = renderer.cgImage else { fatalError("Could not render Melo artwork") }
    return image
}

func png(_ image: CGImage, pixels: Int) -> Data {
    guard let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { fatalError("Could not create \(pixels) px bitmap") }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    guard let resized = context.makeImage(),
          let data = NSBitmapImageRep(cgImage: resized).representation(using: .png, properties: [:])
    else { fatalError("Could not encode \(pixels) px PNG") }
    return data
}

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: generate_icon.swift <output_iconset_dir>\n", stderr)
    exit(1)
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
try MainActor.assumeIsolated {
    _ = NSApplication.shared
    let artwork = renderIcon(small: false)
    for points in [16, 32, 128, 256, 512] {
        for scale in 1...2 {
            let pixels = points * scale
            let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
            let image = pixels == 16 ? renderIcon(small: true) : artwork
            try png(image, pixels: pixels).write(to: outputDir.appendingPathComponent(name))
        }
    }
}
