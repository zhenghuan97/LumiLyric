import AppKit
import XCTest
@testable import LumiLyricCore

final class Iteration10Tests: XCTestCase {
    func testPosterSelectionKeepsTappedLineInAllAuditCases() {
        let cases = [
            (2...3, 6, 3...6), (2...4, 0, 0...3),
            (2...3, 1, 1...3), (2...3, 0, 0...3), (2...5, 7, 4...7),
            (2...5, 2, 2...2), (2...5, 5, 5...5),
            (2...5, 3, 3...5), (2...5, 4, 2...4), (2...2, 2, 2...2)
        ]
        for (current, tapped, expected) in cases {
            XCTAssertEqual(LyricPosterPolicy.updatedSelection(current: current, tapped: tapped, lineCount: 8), expected)
        }
        XCTAssertEqual(LyricPosterPolicy.updatedSelection(current: 0...0, tapped: 9, lineCount: 1), 0...0)
        XCTAssertNil(LyricPosterPolicy.updatedSelection(current: 0...0, tapped: 0, lineCount: 0))
    }

    func testPosterSelectionIsContiguousAndClampedInBothDirections() {
        XCTAssertEqual(LyricPosterPolicy.selection(anchor: 4, endpoint: 20, lineCount: 8), 4...7)
        XCTAssertEqual(LyricPosterPolicy.selection(anchor: 5, endpoint: -10, lineCount: 9), 2...5)
        XCTAssertEqual(LyricPosterPolicy.selection(anchor: 9, endpoint: 9, lineCount: 1), 0...0)
        XCTAssertNil(LyricPosterPolicy.selection(anchor: 0, endpoint: 0, lineCount: 0))
        XCTAssertGreaterThan(LyricPosterPolicy.fontSize(lineCount: 1), LyricPosterPolicy.fontSize(lineCount: 4))
    }

    func testPosterFilenameRejectsSeparatorsAndControlCharacters() {
        XCTAssertEqual(LyricPosterPolicy.safeFilename(title: " /星海:流光\\?*\n "), "星海 流光 - LumiLyric.png")
        XCTAssertEqual(LyricPosterPolicy.safeFilename(title: "../:"), "歌词海报 - LumiLyric.png")
        XCTAssertLessThan(LyricPosterPolicy.safeFilename(title: String(repeating: "星", count: 200)).utf8.count, 255)
        XCTAssertLessThan(LyricPosterPolicy.safeFilename(title: String(repeating: "👨‍👩‍👧‍👦", count: 60)).utf8.count, 255)
    }

    @MainActor
    func testPosterRendererWritesOpaque1080By1440PNG() throws {
        let line = LyricLine(startTime: 0, text: "让这一刻的色彩，与专辑封面同频共振", translation: "Every colour in time.")
        let content = LyricPosterContent(title: "星海流光", artist: "LumiLyric Studio",
                                        artwork: nil, palette: .default, lines: [line])
        let outputs = try LyricPosterStyle.allCases.map { style in
            let data = try XCTUnwrap(LyricShareCardExporter.png(content: content, style: style, showTranslation: true))
            let image = try XCTUnwrap(NSBitmapImageRep(data: data))
            XCTAssertGreaterThan(data.count, 20_000)
            XCTAssertEqual(image.pixelsWide, 1080)
            XCTAssertEqual(image.pixelsHigh, 1440)
            XCTAssertEqual(image.colorAt(x: 0, y: 0)?.alphaComponent ?? 0, 1, accuracy: 0.001)
            return data
        }
        XCTAssertEqual(Set(outputs).count, 3)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(LyricShareCardExporter.writePNG(outputs[0], to: board))
        XCTAssertEqual(board.data(forType: .png), outputs[0])
        let pasted = try XCTUnwrap(NSImage(pasteboard: board))
        XCTAssertEqual(pasted.representations.first?.pixelsWide, 1080)
        XCTAssertEqual(pasted.representations.first?.pixelsHigh, 1440)
    }

    func testVinylStyleRoundTripsAndLegacyStyleStillResolves() throws {
        var config = ThemeConfig.preset(.minimalSubtitle)
        config.floatingStyle = .vinylMini
        config.vinylWidth = 510
        let data = try JSONEncoder().encode(config)
        XCTAssertEqual(try JSONDecoder().decode(ThemeConfig.self, from: data).resolvedFloatingStyle, .vinylMini)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "floatingStyle")
        legacy.removeValue(forKey: "vinylWidth")
        let decoded = try JSONDecoder().decode(ThemeConfig.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(decoded.resolvedFloatingStyle, .subtitle)
        XCTAssertNil(decoded.vinylWidth)
        XCTAssertEqual(FloatingStyle.immersiveCard.next, .vinylMini)
        XCTAssertEqual(FloatingStyle.vinylMini.next, .subtitle)
    }

    @MainActor
    func testVinylFloatingHeightAndWidthStayWithinBounds() {
        var config = ThemeConfig.preset(.liquidGlass)
        config.floatingStyle = .vinylMini
        config.primaryFontSize = 18
        XCTAssertEqual(FloatingLyricsController.targetHeight(for: config), 86)
        config.primaryFontSize = 40
        XCTAssertEqual(FloatingLyricsController.targetHeight(for: config), 98)
        XCTAssertEqual(VinylPlaybackPolicy.width(100), 420)
        XCTAssertEqual(VinylPlaybackPolicy.width(900), 580)
    }

    func testVinylLoweringLiftingAndPowerGate() {
        XCTAssertEqual(VinylPlaybackPolicy.tonearmAngle(playing: true, visible: true), 18)
        XCTAssertEqual(VinylPlaybackPolicy.tonearmAngle(playing: false, visible: true), -8)
        XCTAssertEqual(VinylPlaybackPolicy.tonearmAngle(playing: true, visible: false), -8)
        XCTAssertTrue(VinylPlaybackPolicy.rotates(playing: true, visible: true, intensity: .vivid))
        XCTAssertFalse(VinylPlaybackPolicy.rotates(playing: true, visible: true, intensity: .minimal))
        XCTAssertFalse(VinylPlaybackPolicy.rotates(playing: false, visible: true, intensity: .vivid))
        XCTAssertFalse(VinylPlaybackPolicy.rotates(playing: true, visible: false, intensity: .vivid))
        XCTAssertEqual(VinylPlaybackPolicy.rotation(elapsed: 1), 24, accuracy: 0.001)
        XCTAssertEqual(VinylPlaybackPolicy.rotation(elapsed: 15), 0, accuracy: 0.001)
        XCTAssertEqual(VinylPlaybackPolicy.rotation(elapsed: 0.05), 0, accuracy: 0.001)
    }
}

