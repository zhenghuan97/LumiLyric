import CoreGraphics
import XCTest
@testable import LumiLyricCore

final class ArtworkColorExtractorTests: XCTestCase {
    private func makeSolidImage(r: UInt8, g: UInt8, b: UInt8, width: Int = 32, height: Int = 32) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = r
            bytes[i + 1] = g
            bytes[i + 2] = b
            bytes[i + 3] = 255
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return context.makeImage()!
    }

    func testExtractsVibrantRedAccentFromRedArtwork() {
        let redImage = makeSolidImage(r: 230, g: 40, b: 70)
        let palette = ArtworkColorExtractor.extractPalette(from: redImage)

        XCTAssertGreaterThan(palette.primary.red, palette.primary.green)
        XCTAssertGreaterThan(palette.primary.red, palette.primary.blue)
        XCTAssertGreaterThanOrEqual(palette.accent.relativeLuminance, 0.30)
    }

    func testPureBlackArtworkAppliesContrastFallback() {
        let blackImage = makeSolidImage(r: 0, g: 0, b: 0)
        let palette = ArtworkColorExtractor.extractPalette(from: blackImage)

        // Must never return unreadable black highlight text
        XCTAssertGreaterThanOrEqual(palette.accent.relativeLuminance, 0.32)
        XCTAssertGreaterThan(palette.primary.relativeLuminance, 0.10)
    }

    func testPureWhiteArtworkAppliesContrastFallback() {
        let whiteImage = makeSolidImage(r: 255, g: 255, b: 255)
        let palette = ArtworkColorExtractor.extractPalette(from: whiteImage)

        XCTAssertGreaterThanOrEqual(palette.accent.relativeLuminance, 0.32)
        // Background tint should stay dark enough for white/accent text readability
        XCTAssertLessThan(palette.backgroundTint.relativeLuminance, 0.20)
    }
}
