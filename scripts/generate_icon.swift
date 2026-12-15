#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output_iconset_dir>\n", stderr)
    exit(1)
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

func renderIcon(pixels: Int) -> Data? {
    let size = CGFloat(pixels)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: pixels * 4,
        bitsPerPixel: 32
    ) else {
        return nil
    }

    NSGraphicsContext.saveGraphicsState()
    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext

    ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))

    // macOS icon padding & squircle path
    let inset = size * 0.085
    let cardRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius = cardRect.width * 0.225
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Soft outer drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.018), blur: size * 0.045, color: NSColor.black.withAlphaComponent(0.32).cgColor)
    ctx.setFillColor(NSColor(srgbRed: 0.07, green: 0.08, blue: 0.18, alpha: 1.0).cgColor)
    ctx.addPath(cardPath)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle for internal aurora background
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        NSColor(srgbRed: 0.08, green: 0.10, blue: 0.26, alpha: 1.0).cgColor,
        NSColor(srgbRed: 0.22, green: 0.14, blue: 0.48, alpha: 1.0).cgColor,
        NSColor(srgbRed: 0.08, green: 0.34, blue: 0.56, alpha: 1.0).cgColor
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.52, 1.0]) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: cardRect.minX, y: cardRect.maxY),
            end: CGPoint(x: cardRect.maxX, y: cardRect.minY),
            options: []
        )
    }

    // Luminous aurora blobs
    let blobs: [(CGPoint, CGFloat, NSColor)] = [
        (CGPoint(x: size * 0.28, y: size * 0.72), size * 0.44, NSColor(srgbRed: 0.98, green: 0.34, blue: 0.68, alpha: 0.62)),
        (CGPoint(x: size * 0.76, y: size * 0.28), size * 0.48, NSColor(srgbRed: 0.20, green: 0.90, blue: 0.95, alpha: 0.58)),
        (CGPoint(x: size * 0.62, y: size * 0.68), size * 0.34, NSColor(srgbRed: 0.54, green: 0.42, blue: 1.0, alpha: 0.50))
    ]
    for (center, radius, color) in blobs {
        let colors = [color.cgColor, color.withAlphaComponent(0).cgColor] as CFArray
        if let rad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) {
            ctx.drawRadialGradient(rad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
        }
    }

    // Subtle glass sheen at top
    let sheenRect = CGRect(x: cardRect.minX, y: cardRect.midY, width: cardRect.width, height: cardRect.height * 0.55)
    let sheenColors = [
        NSColor.white.withAlphaComponent(0.22).cgColor,
        NSColor.white.withAlphaComponent(0.0).cgColor
    ] as CFArray
    if let sheenGrad = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: [0, 1]) {
        ctx.drawLinearGradient(
            sheenGrad,
            start: CGPoint(x: sheenRect.midX, y: cardRect.maxY),
            end: CGPoint(x: sheenRect.midX, y: cardRect.midY),
            options: []
        )
    }

    // Floating frosted lyric pill motif in lower half
    let pillW = cardRect.width * 0.66
    let pillH = cardRect.height * 0.14
    let pillRect = CGRect(x: size * 0.5 - pillW * 0.5, y: cardRect.minY + cardRect.height * 0.16, width: pillW, height: pillH)
    let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.20).cgColor)
    ctx.addPath(pillPath)
    ctx.fillPath()

    // Karaoke illuminated left portion inside the pill
    let litW = pillW * 0.56
    let litRect = CGRect(x: pillRect.minX + pillH * 0.18, y: pillRect.minY + pillH * 0.28, width: litW, height: pillH * 0.44)
    let litPath = CGPath(roundedRect: litRect, cornerWidth: litRect.height / 2, cornerHeight: litRect.height / 2, transform: nil)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.96).cgColor)
    ctx.addPath(litPath)
    ctx.fillPath()

    let dimX = litRect.maxX + pillH * 0.16
    let dimW = pillRect.maxX - pillH * 0.18 - dimX
    if dimW > 2 {
        let dimRect = CGRect(x: dimX, y: litRect.minY, width: dimW, height: litRect.height)
        let dimPath = CGPath(roundedRect: dimRect, cornerWidth: dimRect.height / 2, cornerHeight: dimRect.height / 2, transform: nil)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.36).cgColor)
        ctx.addPath(dimPath)
        ctx.fillPath()
    }

    // Luminous 5-bar waveform / aurora crown emblem in upper-center
    let barRatios: [CGFloat] = [0.14, 0.26, 0.36, 0.23, 0.16]
    let barWidth = cardRect.width * 0.068
    let barGap = cardRect.width * 0.044
    let totalBarsW = CGFloat(barRatios.count) * barWidth + CGFloat(barRatios.count - 1) * barGap
    let startX = size * 0.5 - totalBarsW * 0.5
    let centerY = cardRect.minY + cardRect.height * 0.58

    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: size * 0.04, color: NSColor(srgbRed: 0.42, green: 0.92, blue: 1.0, alpha: 0.72).cgColor)
    for (idx, ratio) in barRatios.enumerated() {
        let h = cardRect.height * ratio
        let x = startX + CGFloat(idx) * (barWidth + barGap)
        let y = centerY - h * 0.5
        let barRect = CGRect(x: x, y: y, width: barWidth, height: h)
        let barPath = CGPath(roundedRect: barRect, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil)
        ctx.setFillColor(NSColor.white.withAlphaComponent(idx == 2 ? 1.0 : 0.90).cgColor)
        ctx.addPath(barPath)
        ctx.fillPath()
    }
    ctx.restoreGState()

    // Crisp rim border
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.28).cgColor)
    ctx.setLineWidth(max(1.0, size * 0.008))
    ctx.addPath(cardPath)
    ctx.strokePath()

    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()

    return rep.representation(using: .png, properties: [:])
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in specs {
    guard let png = renderIcon(pixels: px) else {
        fputs("Failed to render \(filename)\n", stderr)
        exit(1)
    }
    try png.write(to: outputDir.appendingPathComponent(filename))
}
