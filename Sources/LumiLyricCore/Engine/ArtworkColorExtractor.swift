import AppKit
import CoreGraphics
import Foundation

public struct ArtworkPalette: Sendable, Equatable {
    public let primary: RGBA
    public let secondary: RGBA
    public let accent: RGBA
    public let backgroundTint: RGBA

    public init(primary: RGBA, secondary: RGBA, accent: RGBA, backgroundTint: RGBA) {
        self.primary = primary
        self.secondary = secondary
        self.accent = accent
        self.backgroundTint = backgroundTint
    }

    /// Deep backdrop tone used as the darkest aurora layer.
    public var deep: RGBA { backgroundTint }

    /// Four harmonious colors (primary, secondary, accent, deep) for the fluid aurora.
    public var auroraColors: [RGBA] { [primary, secondary, accent, deep] }

    public static let `default` = ArtworkPalette(
        primary: RGBA(hex: 0x5B7CFA),
        secondary: RGBA(hex: 0xC063F6),
        accent: RGBA(hex: 0x67E8F9),
        backgroundTint: RGBA(hex: 0x161B33)
    )
}

public enum ArtworkColorExtractor {
    /// Extracts a vivid, contrast-safe palette from any CGImage without blocking the UI.
    public static func extractPalette(from cgImage: CGImage) -> ArtworkPalette {
        let sampleSize = 28
        let bytesPerPixel = 4
        let bytesPerRow = sampleSize * bytesPerPixel
        var buffer = [UInt8](repeating: 0, count: sampleSize * sampleSize * bytesPerPixel)

        let drewOK = buffer.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress,
                  let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: baseAddress,
                    width: sampleSize,
                    height: sampleSize,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))
            return true
        }
        guard drewOK else {
            return .default
        }

        struct ColorBucket {
            var rSum: Double = 0
            var gSum: Double = 0
            var bSum: Double = 0
            var weightSum: Double = 0
            var count: Int = 0
        }

        // Quantize into 12 hue buckets + 1 neutral bucket
        var hueBuckets = Array(repeating: ColorBucket(), count: 12)
        var totalR = 0.0, totalG = 0.0, totalB = 0.0
        var validPixels = 0.0

        for idx in stride(from: 0, to: buffer.count, by: 4) {
            let a = Double(buffer[idx + 3]) / 255.0
            if a < 0.2 { continue }

            let r = Double(buffer[idx]) / 255.0
            let g = Double(buffer[idx + 1]) / 255.0
            let b = Double(buffer[idx + 2]) / 255.0

            totalR += r
            totalG += g
            totalB += b
            validPixels += 1

            let (h, s, v) = rgbToHSV(r: r, g: g, b: b)
            // Ignore near-black and washed-out white for vibrant buckets
            if s < 0.16 || v < 0.14 || (v > 0.96 && s < 0.22) {
                continue
            }

            let bucketIndex = min(11, Int(h * 12.0) % 12)
            let vibrancyWeight = (0.4 + s * 1.4) * (0.5 + (1.0 - abs(v - 0.65)))
            hueBuckets[bucketIndex].rSum += r * vibrancyWeight
            hueBuckets[bucketIndex].gSum += g * vibrancyWeight
            hueBuckets[bucketIndex].bSum += b * vibrancyWeight
            hueBuckets[bucketIndex].weightSum += vibrancyWeight
            hueBuckets[bucketIndex].count += 1
        }

        guard validPixels > 0 else {
            return .default
        }

        let avg = RGBA(red: totalR / validPixels, green: totalG / validPixels, blue: totalB / validPixels)

        let rankedBuckets = hueBuckets
            .enumerated()
            .filter { $0.element.weightSum > 0.01 }
            .sorted { $0.element.weightSum > $1.element.weightSum }

        let rawPrimary: RGBA
        let rawSecondary: RGBA

        if let best = rankedBuckets.first {
            let b = best.element
            rawPrimary = RGBA(red: b.rSum / b.weightSum, green: b.gSum / b.weightSum, blue: b.bSum / b.weightSum)
            if let distinctSecond = rankedBuckets.dropFirst().first(where: { circularHueDistance($0.offset, best.offset) >= 2 }) {
                let s = distinctSecond.element
                rawSecondary = RGBA(red: s.rSum / s.weightSum, green: s.gSum / s.weightSum, blue: s.bSum / s.weightSum)
            } else if rankedBuckets.count > 1 {
                let s = rankedBuckets[1].element
                rawSecondary = RGBA(red: s.rSum / s.weightSum, green: s.gSum / s.weightSum, blue: s.bSum / s.weightSum)
            } else {
                rawSecondary = shiftHue(rawPrimary, by: 0.12)
            }
        } else {
            // Pure monochrome or very low-saturation artwork fallback
            rawPrimary = clampAccentContrast(avg.blended(with: ArtworkPalette.default.primary, fraction: 0.55))
            rawSecondary = clampAccentContrast(shiftHue(rawPrimary, by: 0.14))
        }

        let primary = clampAccentContrast(rawPrimary)
        let secondary = clampAccentContrast(rawSecondary)
        let accent = clampHighlightContrast(primary.blended(with: secondary, fraction: 0.35))
        let backgroundTint = makeDarkAmbientBackground(from: primary, average: avg)

        return ArtworkPalette(
            primary: primary,
            secondary: secondary,
            accent: accent,
            backgroundTint: backgroundTint
        )
    }

    public static func extractPalette(from image: NSImage) -> ArtworkPalette {
        var rect = NSRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            return .default
        }
        return extractPalette(from: cgImage)
    }

    /// Ensures colors used as glows/accents are never too dark or overly washed out.
    public static func clampAccentContrast(_ color: RGBA) -> RGBA {
        let (h, s, v) = rgbToHSV(r: color.red, g: color.green, b: color.blue)
        let clampedS = min(max(s, 0.38), 0.90)
        let clampedV = min(max(v, 0.68), 0.95)
        let (r, g, b) = hsvToRGB(h: h, s: clampedS, v: clampedV)
        var candidate = RGBA(red: r, green: g, blue: b, alpha: 1.0)
        if candidate.relativeLuminance < 0.14 {
            candidate = candidate.blended(with: RGBA(hex: 0xFFFFFF), fraction: 0.25)
        }
        return candidate
    }

    /// Ensures highlight text color remains readable on dark frosted cards (luminance >= 0.32).
    public static func clampHighlightContrast(_ color: RGBA) -> RGBA {
        let (h, s, v) = rgbToHSV(r: color.red, g: color.green, b: color.blue)
        let clampedS = min(max(s, 0.25), 0.78)
        let clampedV = min(max(v, 0.78), 0.98)
        let (r, g, b) = hsvToRGB(h: h, s: clampedS, v: clampedV)
        var candidate = RGBA(red: r, green: g, blue: b, alpha: 1.0)
        if candidate.relativeLuminance < 0.32 {
            candidate = candidate.blended(with: RGBA(hex: 0xFFFFFF), fraction: 0.45)
        }
        return candidate
    }

    /// Deep, saturated version of an album color that stays readable as dark ink on white (luminance <= 0.16).
    public static func clampDarkInkContrast(_ color: RGBA) -> RGBA {
        let (h, s, v) = rgbToHSV(r: color.red, g: color.green, b: color.blue)
        let clampedS = s < 0.12 ? s : min(max(s, 0.62), 0.92)
        var value = min(v, 0.58)
        var candidate = RGBA(red: 0, green: 0, blue: 0)
        for _ in 0..<8 {
            let (r, g, b) = hsvToRGB(h: h, s: clampedS, v: value)
            candidate = RGBA(red: r, green: g, blue: b, alpha: 1.0)
            if candidate.relativeLuminance <= 0.16 { break }
            value *= 0.86
        }
        return candidate
    }

    private static func makeDarkAmbientBackground(from primary: RGBA, average: RGBA) -> RGBA {
        let mix = primary.blended(with: average, fraction: 0.35)
        let (h, s, _) = rgbToHSV(r: mix.red, g: mix.green, b: mix.blue)
        let (r, g, b) = hsvToRGB(h: h, s: min(s, 0.62), v: 0.22)
        return RGBA(red: r, green: g, blue: b, alpha: 1.0)
    }

    private static func circularHueDistance(_ a: Int, _ b: Int) -> Int {
        let d = abs(a - b)
        return min(d, 12 - d)
    }

    private static func shiftHue(_ color: RGBA, by delta: Double) -> RGBA {
        let (h, s, v) = rgbToHSV(r: color.red, g: color.green, b: color.blue)
        let shiftedH = (h + delta).truncatingRemainder(dividingBy: 1.0)
        let (r, g, b) = hsvToRGB(h: shiftedH < 0 ? shiftedH + 1.0 : shiftedH, s: max(s, 0.45), v: max(v, 0.65))
        return RGBA(red: r, green: g, blue: b, alpha: 1.0)
    }

    private static func rgbToHSV(r: Double, g: Double, b: Double) -> (Double, Double, Double) {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC

        var h = 0.0
        if delta > 0.0001 {
            if maxC == r {
                h = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
            } else if maxC == g {
                h = ((b - r) / delta) + 2.0
            } else {
                h = ((r - g) / delta) + 4.0
            }
            h /= 6.0
            if h < 0 { h += 1.0 }
        }
        let s = maxC > 0.0001 ? (delta / maxC) : 0.0
        return (h, s, maxC)
    }

    private static func hsvToRGB(h: Double, s: Double, v: Double) -> (Double, Double, Double) {
        let c = v * s
        let x = c * (1.0 - abs((h * 6.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = v - c
        let sector = Int(h * 6.0) % 6
        let (r1, g1, b1): (Double, Double, Double)
        switch sector {
        case 0: (r1, g1, b1) = (c, x, 0)
        case 1: (r1, g1, b1) = (x, c, 0)
        case 2: (r1, g1, b1) = (0, c, x)
        case 3: (r1, g1, b1) = (0, x, c)
        case 4: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        return (r1 + m, g1 + m, b1 + m)
    }
}

@MainActor
public final class ArtworkManager: ObservableObject {
    @Published public private(set) var currentImage: NSImage?
    @Published public private(set) var palette: ArtworkPalette = .default

    private var imageCache: [String: (NSImage, ArtworkPalette)] = [:]
    private var activeURL: String?
    private var fetchTask: Task<Void, Never>?

    public init() {}

    public func loadArtwork(for track: TrackInfo?) {
        fetchTask?.cancel()

        guard let track else {
            activeURL = nil
            currentImage = nil
            palette = .default
            return
        }

        if track.isDemo {
            let cacheID = "demo:\(track.id)"
            activeURL = cacheID
            if let cached = imageCache[cacheID] {
                currentImage = cached.0
                palette = cached.1
                return
            }
            let img = DemoTrackProvider.generateDemoArtwork(for: track.id, size: 512)
            let pal = ArtworkColorExtractor.extractPalette(from: img)
            imageCache[cacheID] = (img, pal)
            currentImage = img
            palette = pal
            return
        }

        let url = track.artworkURL.flatMap(URL.init(string:))
        let appleTrackID = track.source == .appleMusic ? String(track.id.dropFirst("appleMusic:".count)) : nil
        guard let urlString = url?.absoluteString ?? appleTrackID.map({ "appleMusic-artwork:\($0)" }) else {
            activeURL = nil
            currentImage = nil
            palette = .default
            return
        }

        if activeURL == urlString, currentImage != nil {
            return
        }
        activeURL = urlString

        if let cached = imageCache[urlString] {
            currentImage = cached.0
            palette = cached.1
            return
        }

        // Clear stale artwork immediately so a download failure never pairs old artwork with a new song
        currentImage = nil
        palette = .default

        fetchTask = Task { [weak self] in
            let data: Data?
            if let url {
                var req = URLRequest(url: url)
                req.timeoutInterval = 8.0
                data = (try? await URLSession.shared.data(for: req))?.0
            } else if let appleTrackID {
                data = await Task.detached(priority: .utility) {
                    SpotifyBridge.fetchAppleMusicArtwork(trackID: appleTrackID)
                }.value
            } else {
                data = nil
            }
            guard let data, !Task.isCancelled else { return }

            let extracted: (NSImage, ArtworkPalette)? = await Task.detached(priority: .utility) {
                guard let image = NSImage(data: data) else { return nil }
                let pal = ArtworkColorExtractor.extractPalette(from: image)
                return (image, pal)
            }.value

            guard let self, !Task.isCancelled, self.activeURL == urlString, let extracted else {
                return
            }

            if self.imageCache.count >= 12 {
                self.imageCache.removeAll()
            }
            self.imageCache[urlString] = extracted
            self.currentImage = extracted.0
            self.palette = extracted.1
        }
    }
}
