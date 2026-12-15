import XCTest
@testable import LumiLyricCore

final class PlaybackTimelineTests: XCTestCase {
    func testSmoothInterpolationWhilePlayingAndFreezeWhilePaused() {
        var timeline = PlaybackTimeline()
        timeline.sync(position: 10.0, isPlaying: true, duration: 180.0, at: 100.0, forceSnap: true)

        // 1.25s later -> 11.25s
        XCTAssertEqual(timeline.rawPosition(at: 101.25), 11.25, accuracy: 0.0001)

        // Pause at 12.0s
        timeline.sync(position: 12.0, isPlaying: false, duration: 180.0, at: 102.0)
        XCTAssertEqual(timeline.rawPosition(at: 102.0), 12.0, accuracy: 0.0001)
        XCTAssertEqual(timeline.rawPosition(at: 115.0), 12.0, accuracy: 0.0001)
    }

    func testUserOffsetShiftsEffectiveTimeAndLineSelection() {
        var timeline = PlaybackTimeline(
            anchorPosition: 10.0,
            anchorMediaTime: 50.0,
            duration: 120.0,
            isPlaying: true,
            userOffset: 0.5
        )
        XCTAssertEqual(timeline.effectivePosition(at: 51.0), 11.5, accuracy: 0.0001)

        timeline.userOffset = -2.0
        XCTAssertEqual(timeline.effectivePosition(at: 51.0), 9.0, accuracy: 0.0001)

        let lines = [
            LyricLine(startTime: 5.0, endTime: 10.0, text: "A"),
            LyricLine(startTime: 10.0, endTime: 15.0, text: "B")
        ]
        XCTAssertEqual(timeline.activeLineIndex(in: lines, at: 51.0), 0)
        timeline.userOffset = 0.0
        XCTAssertEqual(timeline.activeLineIndex(in: lines, at: 51.0), 1)
    }

    func testDriftConvergenceAndHardSeekSnap() {
        var timeline = PlaybackTimeline()
        timeline.sync(position: 20.0, isPlaying: true, duration: 200.0, at: 10.0, forceSnap: true)

        // Minor drift (< 0.12s) should be ignored to avoid jitter
        timeline.sync(position: 22.05, isPlaying: true, duration: 200.0, at: 12.0, driftThreshold: 0.12)
        XCTAssertEqual(timeline.rawPosition(at: 12.0), 22.0, accuracy: 0.0001)

        // Moderate drift (0.4s) should converge smoothly toward sample (22.0 + 0.4 * 0.6 = 22.24)
        timeline.sync(position: 22.40, isPlaying: true, duration: 200.0, at: 12.0, driftThreshold: 0.12)
        XCTAssertEqual(timeline.rawPosition(at: 12.0), 22.24, accuracy: 0.001)

        // Large jump (> 1.5s, user scrub) should hard snap immediately
        timeline.sync(position: 85.0, isPlaying: true, duration: 200.0, at: 13.0, driftThreshold: 0.12)
        XCTAssertEqual(timeline.rawPosition(at: 13.0), 85.0, accuracy: 0.0001)
    }

    func testWordLevelProgressAndInterludeDetection() {
        let doc = DemoTrackProvider.document
        var timeline = PlaybackTimeline()
        timeline.sync(position: 1.5, isPlaying: true, duration: DemoTrackProvider.track.duration, at: 0.0, forceSnap: true)

        // A short intro previews the first lyric without showing interlude dots.
        let intro = timeline.interludeState(in: doc.lines, at: 0.0)
        XCTAssertNil(intro)
        XCTAssertEqual(timeline.displayLineIndex(in: doc.lines, at: 0.0), 0)

        // Inside first line (4.0s .. 7.2s)
        let firstLine = doc.lines[0]
        timeline.sync(position: firstLine.startTime + 0.5, isPlaying: true, duration: DemoTrackProvider.track.duration, at: 10.0, forceSnap: true)
        let progress = timeline.lineProgress(for: firstLine, at: 10.0)
        XCTAssertGreaterThan(progress, 0.05)
        XCTAssertLessThan(progress, 0.95)
    }

    func testOrdinaryGapsKeepTheLyricAndEightSecondGapShowsDots() {
        let first = LyricLine(startTime: 0, endTime: 2, text: "First lyric")
        var timeline = PlaybackTimeline()
        timeline.sync(position: 5, isPlaying: false, duration: 30, at: 0, forceSnap: true)
        for gap in [4.0, 5.0, 6.0, 7.99, 8.0] {
            let lines = [first, LyricLine(startTime: 2 + gap, endTime: 20, text: "Next lyric")]
            XCTAssertEqual(timeline.displayLineIndex(in: lines, at: 0), 0)
            XCTAssertEqual(timeline.interludeState(in: lines, at: 0) != nil, gap >= 8)
        }
        let marker = LyricLine(startTime: 4, endTime: 7, text: " …。。。 ")
        XCTAssertEqual(timeline.displayLineIndex(in: [first, marker], at: 0), 0)
        XCTAssertNil(timeline.displayLineIndex(in: [marker], at: 0))
        let longIntro = [LyricLine(startTime: 8, endTime: 10, text: "Coming up")]
        XCTAssertNil(timeline.interludeState(in: longIntro, at: 0))
        timeline.seek(to: 0, at: 0)
        XCTAssertNotNil(timeline.interludeState(in: longIntro, at: 0))
    }

    func testParsedTimestampOnlyLRCHonorsMonotonicEightSecondThreshold() {
        for (stamp, seconds) in [("05.00", 5.0), ("07.50", 7.5), ("08.00", 8.0), ("10.00", 10.0),
                                 ("10.80", 10.8), ("10.81", 10.81)] {
            let doc = LRCParser.parse(mainContent: "[00:00.00]First lyric\n[00:\(stamp)]Next lyric")
            XCTAssertTrue(doc.isSynced)
            XCTAssertTrue(doc.lines[0].words.isEmpty)
            XCTAssertEqual(doc.lines[0].endTime, seconds, accuracy: 0.001)
            var timeline = PlaybackTimeline()
            timeline.sync(position: 1, isPlaying: false, duration: 30, at: 0)
            XCTAssertNil(timeline.interludeState(in: doc.lines, at: 0))
            timeline.sync(position: 4, isPlaying: false, duration: 30, at: 0, forceSnap: true)
            XCTAssertEqual(timeline.interludeState(in: doc.lines, at: 0) != nil, seconds >= 8, stamp)
            XCTAssertEqual(timeline.displayLineIndex(in: doc.lines, at: 0), 0)
        }
    }

    func testPreviousDisplayLineSkipsPointSymbolsAndEmptyLyrics() {
        let lines = [
            LyricLine(startTime: 0, text: "First"),
            LyricLine(startTime: 1, text: " ♪ … — - ～ ． "),
            LyricLine(startTime: 2, text: ""),
            LyricLine(startTime: 3, text: "Hello — again")
        ]
        let timeline = PlaybackTimeline()
        XCTAssertEqual(timeline.previousDisplayLineIndex(in: lines, before: 3), 0)
        XCTAssertEqual(timeline.nextDisplayLineIndex(in: lines, after: 0), 3)
        XCTAssertNil(timeline.previousDisplayLineIndex(in: lines, before: 0))
    }
}
