import XCTest
@testable import LumiLyricCore

final class Iteration9Tests: XCTestCase {
    func testCompactNotchLyricShowsOnlyTheCurrentTimedLine() {
        let lines = [
            LyricLine(id: "first", startTime: 2, endTime: 5, text: "第一句\n歌词"),
            LyricLine(id: "instrumental", startTime: 5, endTime: 8, text: "♪"),
            LyricLine(id: "second", startTime: 8, endTime: 11, text: "下一句")
        ]
        let timeline = PlaybackTimeline(duration: 20, isPlaying: true, userOffset: 0.5)
        let intro = NotchIslandPolicy.compactLyric(in: lines, timeline: timeline, now: 0)
        XCTAssertNil(intro.text)
        XCTAssertEqual(intro.nextChange, 2)
        let titleDuringIntro = NotchIslandPolicy.compactLyric(in: lines, timeline: timeline, now: 0, introTitle: "新歌")
        XCTAssertEqual(titleDuringIntro.text, "新歌")
        XCTAssertEqual(titleDuringIntro.nextChange, 2)
        let first = NotchIslandPolicy.compactLyric(in: lines, timeline: timeline, now: 1.5)
        XCTAssertEqual(first.text, "第一句 歌词")
        XCTAssertEqual(first.nextChange, 5)
        let interlude = NotchIslandPolicy.compactLyric(in: lines, timeline: timeline, now: 6)
        XCTAssertNil(interlude.text)
        XCTAssertEqual(interlude.nextChange, 8)
        let second = NotchIslandPolicy.compactLyric(in: lines, timeline: timeline, now: 8)
        XCTAssertEqual(second.text, "下一句")
        XCTAssertEqual(second.nextChange, 11)
        let outro = NotchIslandPolicy.compactLyric(in: lines, timeline: timeline, now: 12)
        XCTAssertNil(outro.text)
        XCTAssertNil(outro.nextChange)
    }

    func testArbiterPrefersPlayingThenMostRecentlyActive() {
        var sources: [MusicPlayerSource: MusicSourceArbiter.Candidate] = [
            .spotify: .init(status: .playing, lastActivity: 1),
            .appleMusic: .init(status: .paused, lastActivity: 2),
            .neteaseMusic: .init(status: .notRunning, lastActivity: 3)
        ]
        XCTAssertEqual(MusicSourceArbiter.activeSource(in: sources), .spotify)
        sources[.appleMusic] = .init(status: .playing, lastActivity: 4)
        XCTAssertEqual(MusicSourceArbiter.activeSource(in: sources), .appleMusic)
        sources[.neteaseMusic] = .init(status: .playing, lastActivity: 5)
        XCTAssertEqual(MusicSourceArbiter.activeSource(in: sources), .neteaseMusic)
        sources[.neteaseMusic] = .init(status: .paused, lastActivity: 5)
        XCTAssertEqual(MusicSourceArbiter.activeSource(in: sources), .appleMusic)
        sources[.appleMusic] = .init(status: .paused, lastActivity: 4)
        sources[.spotify] = .init(status: .paused, lastActivity: 1)
        XCTAssertEqual(MusicSourceArbiter.activeSource(in: sources), .neteaseMusic)
        XCTAssertEqual(MusicSourceArbiter.activeSource(in: [.spotify: .init(status: .stopped, lastActivity: 0)]), .spotify)
        XCTAssertNil(MusicSourceArbiter.activeSource(in: [.spotify: .init(status: .notRunning, lastActivity: 1)]))
    }

    func testLegacyTrackDefaultsToSpotify() throws {
        let json = Data(#"{"id":"1","title":"Song","artist":"Artist","album":"","duration":42,"isDemo":false}"#.utf8)
        var track = try JSONDecoder().decode(TrackInfo.self, from: json)
        XCTAssertEqual(track.source, .spotify)
        track.source = .appleMusic
        XCTAssertEqual(try JSONDecoder().decode(TrackInfo.self, from: JSONEncoder().encode(track)).source, .appleMusic)
    }

    func testRomanizationAlignsWithYRCAndTranslation() {
        let doc = LRCParser.parse(
            mainContent: "[1000,900](1000,900,0)夜\n[5000,900](5000,900,0)空\n[9000,900](9000,900,0)星",
            translationContent: "[00:05.05]天空",
            romanizationContent: "[00:05.10]sora\n[00:01.00]yoru\n[00:07.00]unmatched"
        )
        XCTAssertEqual(doc.lines.map(\.romanization), ["yoru", "sora", nil])
        XCTAssertEqual(doc.lines.map(\.translation), [nil, "天空", nil])
        XCTAssertTrue(doc.lines.allSatisfy(\.hasWordTiming))
        XCTAssertNil(LRCParser.parse(mainContent: "[00:01.00]夜", romanizationContent: "yoru").lines.first?.romanization)
    }

    func testTraditionalToSimplified() {
        XCTAssertEqual(LyricTextConverter.toSimplified("繁體樂隊與夢想 · Spotify"), "繁体乐队与梦想 · Spotify")
    }

    func testNetEaseWindowTitleFallback() {
        XCTAssertNil(NetEaseAccessibility.parseWindowTitle("网易云音乐"))
        XCTAssertNil(NetEaseAccessibility.parseWindowTitle("发现音乐 - 网易云音乐"))
        let track = NetEaseAccessibility.parseWindowTitle("Song - Live - Artist - 网易云音乐")
        XCTAssertEqual(track?.0, "Song - Live")
        XCTAssertEqual(track?.1, "Artist")
    }

    func testPreferredCandidateIsReusedForSameTrackID() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = LyricsService(cacheDirectory: directory)
        let track = TrackInfo(id: "appleMusic:123", title: "Song", artist: "Artist",
                              album: "", duration: 100, source: .appleMusic)
        let correctedMetadata = TrackInfo(id: track.id, title: "Song (Live)", artist: track.artist,
                                          album: track.album, duration: 102, source: track.source)
        let document = LRCParser.parse(mainContent: "[00:01.00]夜", romanizationContent: "[00:01.00]yoru",
                                       trackKey: track.cacheKey, source: .lrclib)
        let candidate = LyricCandidate(id: "preferred", source: .lrclib, title: "Song",
                                       artist: "Artist", document: document)
        let resolved = await service.resolveCandidate(candidate, for: track)
        XCTAssertEqual(resolved, document)
        let cached = await service.fetchLyrics(for: correctedMetadata)
        XCTAssertTrue(cached.fromCache)
        XCTAssertEqual(cached.document?.lines.first?.romanization, "yoru")
    }

    func testInterludePersistsUntilNextLineStarts() {
        let lines = [
            LyricLine(startTime: 1, endTime: 2, text: "First"),
            LyricLine(startTime: 12, endTime: 14, text: "Second")
        ]
        var timeline = PlaybackTimeline()
        timeline.seek(to: 11.95, at: 1)
        XCTAssertNotNil(timeline.interludeState(in: lines, at: 1))
        timeline.seek(to: 12, at: 1)
        XCTAssertNil(timeline.interludeState(in: lines, at: 1))
        XCTAssertEqual(timeline.displayLineIndex(in: lines, at: 1), 1)
    }

    func testIntroSeekNearFirstLineDoesNotShowDots() {
        let lines = [LyricLine(startTime: 16, endTime: 20, text: "First")]
        var timeline = PlaybackTimeline()
        XCTAssertNotNil(timeline.interludeState(in: lines, at: 0))
        timeline.seek(to: 15.7, at: 1)
        XCTAssertNil(timeline.interludeState(in: lines, at: 1))
    }

    func testExpandedNotchFitsActualSecondaryLinesAndKeepsTopEdge() {
        var geometry = NotchGeometry(midX: 700, top: 900, hardwareWidth: 180)
        let compact = geometry.frame(for: .expanded)
        geometry.secondaryLineCount = 1
        let oneLine = geometry.frame(for: .expanded)
        geometry.secondaryLineCount = 2
        geometry.showsNextLine = true
        let full = geometry.frame(for: .expanded)
        XCTAssertEqual(compact.maxY, full.maxY)
        XCTAssertEqual(oneLine.height - compact.height, 18)
        XCTAssertEqual(full.height - oneLine.height, 40)
    }

    func testExpandedNotchCoversTopShouldersAndReservesSafeContentInset() {
        for menuHeight: CGFloat in [28, 32, 37] {
            let geometry = NotchGeometry(midX: 756, top: 982, hardwareWidth: 185,
                                         menuHeight: menuHeight, screenWidth: 1512)
            XCTAssertEqual(geometry.topSafePadding, max(menuHeight, 32) + 12)
            for mode in [IslandMode.expanded, .trackBanner] {
                let frame = geometry.frame(for: mode)
                XCTAssertEqual(frame.maxY, 982)
                XCTAssertGreaterThanOrEqual(frame.height - geometry.topSafePadding, 64)
                let path = geometry.shape(for: mode).path(in: CGRect(origin: .zero, size: frame.size))
                XCTAssertTrue(path.contains(CGPoint(x: 20, y: 1)))
                XCTAssertTrue(path.contains(CGPoint(x: frame.width - 20, y: 1)))
                XCTAssertFalse(path.contains(CGPoint(x: 1, y: 12)))
            }
            XCTAssertEqual(geometry.frame(for: .expanded).height, geometry.topSafePadding + 104)
        }
    }
}

