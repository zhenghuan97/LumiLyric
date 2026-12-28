import SwiftUI
import XCTest
@testable import LumiLyricCore

final class LyricScrollTests: XCTestCase {
    private func offset(_ progress: Double, width: CGFloat = 400) -> CGFloat {
        LyricScroll(progress: progress).offset(textWidth: width, viewportWidth: 300)
    }

    func testFittingAndExactWidthLinesStayStill() {
        for width in [CGFloat(0), 90, 300] {
            XCTAssertEqual(LyricScroll.overflow(textWidth: width, viewportWidth: 300), 0)
            for progress in [0, 0.15, 0.50, 0.85, 1.0] {
                XCTAssertEqual(offset(progress, width: width), 0)
            }
            XCTAssertFalse(LyricScroll.shouldTick(textWidth: width, viewportWidth: 300, duration: 4,
                                                  isPlaying: true, isVisible: true))
        }
    }

    func testHoldsAtBothEndsAndMovesMonotonicallyInBetween() {
        for p in [-1, 0, 0.15, 0.22] { XCTAssertEqual(offset(p), 0) }
        for p in [0.82, 0.85, 1, 2] { XCTAssertEqual(offset(p), -100) }
        XCTAssertEqual(offset(0.50), -45.0074074, accuracy: 0.00001)
        XCTAssertEqual(offset(0.52), -50, accuracy: 0.00001)
        var previous = offset(0.22)
        for step in 23...82 {
            let current = offset(Double(step) / 100)
            XCTAssertLessThan(current, previous)
            previous = current
        }
        XCTAssertLessThan(abs(offset(0.23)), 0.1)
        XCTAssertLessThan(abs(offset(0.81) + 100), 0.1)
    }

    func testOnlyEdgesWithMoreContentFade() {
        let start = LyricScroll(progress: 0.15)
        let middle = LyricScroll(progress: 0.52)
        let end = LyricScroll(progress: 0.85)
        XCTAssertEqual([start.leftFade, middle.leftFade, end.leftFade], [0, 1, 1])
        XCTAssertEqual([start.rightFade, middle.rightFade, end.rightFade], [1, 1, 0])
        let entering = LyricScroll(progress: 0.25)
        XCTAssertGreaterThan(entering.leftFade, 0)
        XCTAssertLessThan(entering.leftFade, 1)
    }

    func testClockRequiresVisiblePlaybackAndMoreThanOnePointOfOverflow() {
        func ticks(width: CGFloat = 400, viewport: CGFloat = 300, duration: Double = 4,
                   playing: Bool = true, visible: Bool = true) -> Bool {
            LyricScroll.shouldTick(textWidth: width, viewportWidth: viewport, duration: duration,
                                   isPlaying: playing, isVisible: visible)
        }
        XCTAssertTrue(ticks())
        XCTAssertFalse(ticks(width: 301))
        XCTAssertFalse(ticks(playing: false))
        XCTAssertFalse(ticks(visible: false))
        XCTAssertFalse(ticks(viewport: 0))
        for invalid in [0, -1, Double.nan, .infinity, -.infinity] {
            XCTAssertFalse(ticks(duration: invalid))
            XCTAssertFalse(ticks(width: invalid))
            XCTAssertFalse(ticks(viewport: invalid))
            XCTAssertEqual(offset(0.5, width: invalid), 0)
            XCTAssertEqual(offset(invalid), 0)
        }
    }

    func testWordTimingWinsOverElapsedTimeAndHonorsUserOffset() {
        let line = LyricLine(startTime: 10, endTime: 20, text: "abcde", words: [
            LyricWord(startTime: 10, duration: 2, text: "abcd"),
            LyricWord(startTime: 18, duration: 2, text: "e")
        ])
        let timeline = PlaybackTimeline(anchorPosition: 10, anchorMediaTime: 20, isPlaying: true, userOffset: 0.5)
        XCTAssertEqual(timeline.lineProgress(for: line, at: 20.5), 0.4, accuracy: 0.0001)
        XCTAssertEqual(timeline.lineProgress(for: line, at: 23), 0.8, accuracy: 0.0001)
        XCTAssertEqual(timeline.lineProgress(for: line, at: 28.5), 0.9, accuracy: 0.0001)
    }

    func testPlainLRCHonorsShortSpansAndRejectsInvalidTimes() {
        let timeline = PlaybackTimeline(isPlaying: true)
        var line = LyricLine(startTime: 2, endTime: 2.1, text: "Short")
        XCTAssertEqual(timeline.lineProgress(for: line, at: 2.05), 0.5, accuracy: 0.0001)
        XCTAssertEqual(timeline.lineProgress(for: line, at: .nan), 0)
        let invalidClock = PlaybackTimeline(isPlaying: true, userOffset: .infinity)
        XCTAssertFalse(invalidClock.hasFiniteTiming)
        XCTAssertEqual(invalidClock.lineProgress(for: line, at: 2.05), 0)
        let invalidCaption = NotchIslandPolicy.compactLyric(in: [line], timeline: invalidClock, now: 2.05)
        XCTAssertNil(invalidCaption.line)
        XCTAssertNil(invalidCaption.nextChange)
        for invalidEnd in [2, 1, Double.nan, .infinity] {
            line.endTime = invalidEnd
            XCTAssertEqual(timeline.lineProgress(for: line, at: 3), 0)
        }
    }

    func testRepeatedCompactCaptionKeepsNewTimingAndResetsPosition() throws {
        let lines = [
            LyricLine(startTime: 2, endTime: 6, text: "same\nwords"),
            LyricLine(startTime: 6, endTime: 10, text: "same words")
        ]
        let timeline = PlaybackTimeline(isPlaying: true)
        let intro = NotchIslandPolicy.compactLyric(in: lines, timeline: timeline, now: 0, introTitle: "same words")
        let first = NotchIslandPolicy.compactLyric(in: lines, timeline: timeline, now: 5.8)
        let next = NotchIslandPolicy.compactLyric(in: lines, timeline: timeline, now: 6)
        XCTAssertNil(intro.line)
        XCTAssertEqual(first.text, next.text)
        XCTAssertEqual(offset(timeline.lineProgress(for: try XCTUnwrap(first.line), at: 5.8)), -100)
        XCTAssertEqual(offset(timeline.lineProgress(for: try XCTUnwrap(next.line), at: 6)), 0)
    }

    @MainActor
    private func inkPixels(in bitmap: NSBitmapImageRep) -> Set<Int> {
        // Compare glyph locations independently of subtle differences in glow compositing.
        var pixels = Set<Int>()
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.brightnessComponent > 0.55 {
                    pixels.insert(y * bitmap.pixelsWide + x)
                }
            }
        }
        return pixels
    }

    @MainActor
    func testShortRenderedLineMatchesUnmaskedCenteredText() throws {
        let text = Text(verbatim: "Short").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
        let reference = try XCTUnwrap(LyricShareCardExporter.opaquePNG(
            text.frame(width: 278, height: 22).background(.black)
        ))
        for progress in [0, 0.52, 1] {
            let line = FollowLyricLine(progress: progress, width: 278) { text }
            let image = try XCTUnwrap(LyricShareCardExporter.opaquePNG(
                line.frame(width: 278, height: 22).background(.black)
            ))
            XCTAssertEqual(image, reference)
        }
    }

    @MainActor
    func testWordTimedLineRevealsTheSameTailAsTrailingAlignment() throws {
        let words = (0..<20).map { LyricWord(startTime: Double($0), duration: 1, text: $0 == 19 ? "尾" : "星") }
        let line = LyricLine(startTime: 0, endTime: 20, text: words.map(\.text).joined(), words: words)
        let karaoke = KaraokeTextView(line: line, currentTime: 20, progress: 1, isActive: true,
                                     font: .system(size: 15, weight: .semibold), config: .preset(.minimalSubtitle),
                                     palette: .default, singleLineOnly: true)
        let scrolled = FollowLyricLine(progress: 1, width: 160) { karaoke }
        let reference = karaoke.fixedSize(horizontal: true, vertical: false)
        func tail(_ view: some View) throws -> Set<Int> {
            let data = try XCTUnwrap(LyricShareCardExporter.opaquePNG(
                view.frame(width: 80, height: 24, alignment: .trailing).clipped().background(.black)
            ))
            return try inkPixels(in: XCTUnwrap(NSBitmapImageRep(data: data)))
        }
        let expected = try tail(reference)
        XCTAssertGreaterThan(expected.count, 400)
        XCTAssertLessThan(try tail(scrolled).symmetricDifference(expected).count, expected.count / 100)
    }

    @MainActor
    func testCompactPillRendersDistinctStartMiddleAndEndAt2x() throws {
        let line = LyricLine(startTime: 0, endTime: 10, text: String(repeating: "Over the hills ", count: 5) + "home")
        let caption = CompactLyricCaption(text: line.text, line: line)
        var images: [Set<Int>] = []
        for position in [0, 1, 5.2, 9, 10] {
            let pill = CompactLyricPill(
                caption: caption, width: 300, palette: .default,
                timeline: PlaybackTimeline(anchorPosition: position), isPlaying: false,
                isVisible: true, intensity: .minimal
            )
            let image = try XCTUnwrap(LyricShareCardExporter.opaquePNG(
                pill.frame(width: 300, height: 22).background(.black)
            ))
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: image))
            XCTAssertEqual(bitmap.pixelsWide, 600)
            XCTAssertEqual(bitmap.pixelsHigh, 44)
            XCTAssertFalse(bitmap.hasAlpha)
            images.append(inkPixels(in: bitmap))
        }
        XCTAssertEqual(images[0], images[1])
        XCTAssertEqual(images[3], images[4])
        XCTAssertEqual(Set(images).count, 3)
    }
}
