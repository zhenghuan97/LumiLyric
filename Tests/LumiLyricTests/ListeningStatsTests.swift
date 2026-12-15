import Foundation
import XCTest
@testable import LumiLyricCore

private final class StatsOfflineLyricsProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

final class ListeningStatsTests: XCTestCase {
    // MARK: - Helpers

    private func makeCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        calendar.locale = Locale(identifier: "zh_CN")
        return calendar
    }

    private func makeDate(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        _ hour: Int = 0,
        _ minute: Int = 0,
        _ second: Int = 0,
        calendar: Calendar
    ) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        components.timeZone = calendar.timeZone
        return calendar.date(from: components)!
    }

    @MainActor
    private func makeTempStore(
        calendar: Calendar
    ) -> (store: ListeningStatsStore, fileURL: URL, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lumilyric-stats-test-\(UUID().uuidString)", isDirectory: true)
        let fileURL = directory.appendingPathComponent("listening-stats.json")
        return (ListeningStatsStore(storageURL: fileURL, calendar: calendar), fileURL, directory)
    }

    private func makeTrack(
        _ title: String,
        artist: String = "Artist",
        album: String = "Album",
        duration: Double = 200,
        source: MusicPlayerSource = .spotify,
        isDemo: Bool = false
    ) -> TrackInfo {
        TrackInfo(
            id: "\(source.rawValue):\(artist):\(title)",
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            isDemo: isDemo,
            source: source
        )
    }

    @MainActor
    private func feed(
        _ tracker: ListeningSessionTracker,
        _ status: PlaybackStatus = .playing,
        track: TrackInfo?,
        source: MusicPlayerSource? = nil,
        demo: Bool = false,
        at now: Date
    ) {
        tracker.ingest(status: status, track: track, source: source, isDemoMode: demo, now: now)
    }

    /// Seeds `seconds` of continuous listening ending at `end` using chunks of at most 15s.
    @MainActor
    private func seedListening(
        store: ListeningStatsStore,
        track: TrackInfo,
        source: MusicPlayerSource? = nil,
        seconds: Double,
        endingAt end: Date
    ) {
        let tracker = ListeningSessionTracker(store: store)
        let start = end.addingTimeInterval(-seconds)
        feed(tracker, track: track, source: source, at: start)
        var cursor = start
        while cursor < end {
            let step = min(15, end.timeIntervalSince(cursor))
            cursor = cursor.addingTimeInterval(step)
            feed(tracker, track: track, source: source, at: cursor)
        }
    }

    @MainActor
    private func readDiskDocument(at url: URL) throws -> ListeningStatsDocument {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(ListeningStatsDocument.self, from: data)
    }

    // MARK: 1. Model & Basic Accumulation

    func testDefaultStoragePathAndSchemaVersionStayStable() throws {
        XCTAssertEqual(ListeningStatsStore.defaultFileName, "listening-stats.json")
        XCTAssertTrue(ListeningStatsStore.defaultStorageURL.path
            .hasSuffix("/Library/Application Support/LumiLyric/listening-stats.json"))
        XCTAssertEqual(ListeningStatsDocument.currentSchemaVersion, 1)

        let document = ListeningStatsDocument()
        XCTAssertEqual(document.schemaVersion, 1)
        XCTAssertTrue(document.days.isEmpty)
        let encoded = try JSONEncoder().encode(document)
        let decoded = try JSONDecoder().decode(ListeningStatsDocument.self, from: encoded)
        XCTAssertEqual(decoded, document)
    }

    @MainActor
    func testPlayingSamplesAccumulateSecondsAndHourSlots() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let track = makeTrack("星海流光", artist: "LumiLyric Studio")
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)

        feed(tracker, track: track, at: start)
        feed(tracker, track: track, at: start.addingTimeInterval(5))

        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(5)), 5, accuracy: 0.0001)
        let key = ListeningStatsStore.localDayKey(for: start, calendar: calendar)
        XCTAssertEqual(key, "2024-06-15")
        let record = store.record(for: key)
        XCTAssertEqual(record?.totalSeconds ?? -1, 5, accuracy: 0.0001)
        XCTAssertEqual(record?.secondsBySource[MusicPlayerSource.spotify.rawValue] ?? -1, 5, accuracy: 0.0001)
        XCTAssertEqual(record?.secondsByHour[10] ?? -1, 5, accuracy: 0.0001)
        XCTAssertEqual(record?.secondsByHour[11], nil)
        let trackKey = TrackListeningStat.canonicalKey(title: track.title, artist: track.artist, source: .spotify)
        let stat = record?.topTracks[trackKey]
        XCTAssertEqual(stat?.title, "星海流光")
        XCTAssertEqual(stat?.artist, "LumiLyric Studio")
        XCTAssertEqual(stat?.album, "Album")
        XCTAssertEqual(stat?.source, .spotify)
        XCTAssertEqual(stat?.seconds ?? -1, 5, accuracy: 0.0001)
        XCTAssertEqual(stat?.playCount, 0)
        XCTAssertEqual(record?.topArtists["LumiLyric Studio"] ?? -1, 5, accuracy: 0.0001)
        XCTAssertEqual(record?.trackPlayCount, 0)
    }

    @MainActor
    func testNonPlayingStatusesNeverAccumulateAndCloseSessions() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let track = makeTrack("Song A")
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)

        feed(tracker, track: track, at: start)
        feed(tracker, track: track, at: start.addingTimeInterval(4))
        var expected = 4.0
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(4)), expected, accuracy: 0.0001)

        var cursor = start.addingTimeInterval(10)
        for status in [PlaybackStatus.paused, .stopped, .notRunning, .adOrPodcast] {
            feed(tracker, status, track: track, at: cursor)
            XCTAssertEqual(store.todaySeconds(now: cursor), expected, accuracy: 0.0001,
                           "\(status) must not credit time")

            // Re-entering playing only sets a fresh anchor; the non-playing gap is not credited.
            feed(tracker, track: track, at: cursor.addingTimeInterval(5))
            XCTAssertEqual(store.todaySeconds(now: cursor.addingTimeInterval(5)), expected, accuracy: 0.0001,
                           "\(status) gap must not be credited on resume")
            feed(tracker, track: track, at: cursor.addingTimeInterval(7))
            expected += 2
            XCTAssertEqual(store.todaySeconds(now: cursor.addingTimeInterval(7)), expected, accuracy: 0.0001)
            cursor = cursor.addingTimeInterval(20)
        }

        XCTAssertEqual(expected, 12, accuracy: 0.0001)
        XCTAssertEqual(store.summary(for: .week7, now: start).todaySeconds, 12, accuracy: 0.0001)
    }

    // MARK: 2. Demo Mode Isolation

    @MainActor
    func testDemoModeAndDemoTracksNeverCountOrWriteDisk() {
        let calendar = makeCalendar()
        let (store, fileURL, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let realTrack = makeTrack("Real Song")
        let demoFlaggedTrack = makeTrack("Bundled Demo Song", isDemo: true)
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)

        feed(tracker, track: realTrack, demo: true, at: start)
        for step in stride(from: 15.0, through: 60.0, by: 15.0) {
            feed(tracker, track: realTrack, demo: true, at: start.addingTimeInterval(step))
        }
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(60)), 0)
        XCTAssertTrue(store.document.days.isEmpty)
        XCTAssertEqual(store.revision, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        // A track flagged isDemo is also never counted even if the mode flag is false.
        for step in stride(from: 0.0, through: 30.0, by: 10.0) {
            feed(tracker, track: demoFlaggedTrack, demo: false, at: start.addingTimeInterval(step))
        }
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(30)), 0)
        XCTAssertTrue(store.document.days.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    // MARK: 3. Cross-Midnight & Cross-Hour Precision

    @MainActor
    func testCrossMidnightSplitsPreciselyAcrossDaysAndHours() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let track = makeTrack("Midnight Drift", artist: "Lumi")
        let beforeMidnight = makeDate(2024, 3, 10, 23, 59, 55, calendar: calendar)
        let afterMidnight = makeDate(2024, 3, 11, 0, 0, 5, calendar: calendar)

        feed(tracker, track: track, at: beforeMidnight)
        feed(tracker, track: track, at: afterMidnight)

        let previousDay = store.record(for: "2024-03-10")
        let nextDay = store.record(for: "2024-03-11")
        XCTAssertEqual(previousDay?.totalSeconds ?? -1, 5, accuracy: 0.0001)
        XCTAssertEqual(previousDay?.secondsByHour[23] ?? -1, 5, accuracy: 0.0001)
        XCTAssertEqual(previousDay?.secondsBySource[MusicPlayerSource.spotify.rawValue] ?? -1, 5, accuracy: 0.0001)
        XCTAssertEqual(nextDay?.totalSeconds ?? -1, 5, accuracy: 0.0001)
        XCTAssertEqual(nextDay?.secondsByHour[0] ?? -1, 5, accuracy: 0.0001)
        XCTAssertEqual(nextDay?.secondsBySource[MusicPlayerSource.spotify.rawValue] ?? -1, 5, accuracy: 0.0001)

        let trackKey = TrackListeningStat.canonicalKey(title: track.title, artist: track.artist, source: .spotify)
        XCTAssertEqual(previousDay?.topTracks[trackKey]?.seconds ?? -1, 5, accuracy: 0.0001)
        XCTAssertEqual(nextDay?.topTracks[trackKey]?.seconds ?? -1, 5, accuracy: 0.0001)
        XCTAssertEqual(previousDay?.trackPlayCount, 0)
        XCTAssertEqual(nextDay?.trackPlayCount, 0)

        let summary = store.summary(for: .week7, now: afterMidnight)
        XCTAssertEqual(summary.todaySeconds, 5, accuracy: 0.0001)
        XCTAssertEqual(summary.yesterdaySeconds, 5, accuracy: 0.0001)
    }

    @MainActor
    func testCrossHourSplitsHourlyBuckets() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let track = makeTrack("Cross Hour")
        let before = makeDate(2024, 6, 15, 21, 59, 58, calendar: calendar)
        let after = makeDate(2024, 6, 15, 22, 0, 2, calendar: calendar)

        feed(tracker, track: track, at: before)
        feed(tracker, track: track, at: after)

        let record = store.record(for: "2024-06-15")
        XCTAssertEqual(record?.totalSeconds ?? -1, 4, accuracy: 0.0001)
        XCTAssertEqual(record?.secondsByHour[21] ?? -1, 2, accuracy: 0.0001)
        XCTAssertEqual(record?.secondsByHour[22] ?? -1, 2, accuracy: 0.0001)
    }

    // MARK: 4. Sleep / Lid Jump Protection

    @MainActor
    func testSleepOrLidJumpDoesNotInflateListeningTime() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let track = makeTrack("Long Night")
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)

        feed(tracker, track: track, at: start)
        feed(tracker, track: track, at: start.addingTimeInterval(2))
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(2)), 2, accuracy: 0.0001)

        // Simulate a 1-hour sleep / lid close gap between two samples.
        feed(tracker, track: track, at: start.addingTimeInterval(3602))
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(3602)), 2, accuracy: 0.0001)

        // Resumes normally after the anchor reset.
        feed(tracker, track: track, at: start.addingTimeInterval(3604))
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(3604)), 4, accuracy: 0.0001)
        let record = store.record(for: "2024-06-15")
        XCTAssertEqual(record?.secondsByHour[10] ?? -1, 2, accuracy: 0.0001)
        XCTAssertEqual(record?.secondsByHour[11] ?? -1, 2, accuracy: 0.0001)
    }

    @MainActor
    func testGapThresholdBoundaryAndNonPositiveDeltaPolicy() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let track = makeTrack("Boundary")
        let start = makeDate(2024, 6, 15, 12, 0, 0, calendar: calendar)

        feed(tracker, track: track, at: start)
        // Exactly 15s is still a normal continuous step and is credited in full.
        feed(tracker, track: track, at: start.addingTimeInterval(15))
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(15)), 15, accuracy: 0.0001)

        // 15.1s exceeds the safety threshold: treated as interruption, zero credited.
        feed(tracker, track: track, at: start.addingTimeInterval(30.1))
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(30.1)), 15, accuracy: 0.0001)

        // Next normal 9.9s step is credited.
        feed(tracker, track: track, at: start.addingTimeInterval(40))
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(40)), 24.9, accuracy: 0.0001)

        // Duplicate timestamp (delta == 0) is ignored.
        feed(tracker, track: track, at: start.addingTimeInterval(40))
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(40)), 24.9, accuracy: 0.0001)

        // Backwards clock jump is ignored and resets the baseline.
        feed(tracker, track: track, at: start.addingTimeInterval(30))
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(40)), 24.9, accuracy: 0.0001)
        feed(tracker, track: track, at: start.addingTimeInterval(35))
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(35)), 29.9, accuracy: 0.0001)
    }

    // MARK: 5. Multi-Source Breakdown

    @MainActor
    func testMultiplePlayerSourcesAreSplitAndRatiosComputed() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let spotifyTrack = makeTrack("Spotify Song", artist: "SP", source: .spotify)
        let appleTrack = makeTrack("Apple Song", artist: "AM", source: .appleMusic)
        let neteaseTrack = makeTrack("Netease Song", artist: "NE", source: .neteaseMusic)
        let start = makeDate(2024, 6, 15, 9, 0, 0, calendar: calendar)

        // Spotify: 60s
        feed(tracker, track: spotifyTrack, at: start)
        for step in stride(from: 10.0, through: 60.0, by: 10.0) {
            feed(tracker, track: spotifyTrack, at: start.addingTimeInterval(step))
        }
        let appleStart = start.addingTimeInterval(60)
        // Apple Music: 30s
        feed(tracker, track: appleTrack, at: appleStart)
        feed(tracker, track: appleTrack, at: appleStart.addingTimeInterval(15))
        feed(tracker, track: appleTrack, at: appleStart.addingTimeInterval(30))
        let neteaseStart = appleStart.addingTimeInterval(30)
        // NetEase: 10s
        feed(tracker, track: neteaseTrack, at: neteaseStart)
        feed(tracker, track: neteaseTrack, at: neteaseStart.addingTimeInterval(10))

        let now = neteaseStart.addingTimeInterval(10)
        let record = store.record(for: "2024-06-15")
        XCTAssertEqual(record?.totalSeconds ?? -1, 100, accuracy: 0.0001)
        XCTAssertEqual(record?.secondsBySource[MusicPlayerSource.spotify.rawValue] ?? -1, 60, accuracy: 0.0001)
        XCTAssertEqual(record?.secondsBySource[MusicPlayerSource.appleMusic.rawValue] ?? -1, 30, accuracy: 0.0001)
        XCTAssertEqual(record?.secondsBySource[MusicPlayerSource.neteaseMusic.rawValue] ?? -1, 10, accuracy: 0.0001)

        let summary = store.summary(for: .week7, now: now)
        XCTAssertEqual(summary.sourceBreakdown.count, 3)
        XCTAssertEqual(summary.sourceBreakdown.map(\.source), [.spotify, .appleMusic, .neteaseMusic])
        XCTAssertEqual(summary.sourceBreakdown[0].seconds, 60, accuracy: 0.0001)
        XCTAssertEqual(summary.sourceBreakdown[0].ratio, 0.6, accuracy: 0.0001)
        XCTAssertEqual(summary.sourceBreakdown[1].seconds, 30, accuracy: 0.0001)
        XCTAssertEqual(summary.sourceBreakdown[1].ratio, 0.3, accuracy: 0.0001)
        XCTAssertEqual(summary.sourceBreakdown[2].seconds, 10, accuracy: 0.0001)
        XCTAssertEqual(summary.sourceBreakdown[2].ratio, 0.1, accuracy: 0.0001)
        XCTAssertEqual(summary.sourceBreakdown.reduce(0) { $0 + $1.ratio }, 1.0, accuracy: 0.0001)
    }

    // MARK: 6. Play Count Anti-Inflation

    @MainActor
    func testTrackPlayCountRequiresFifteenSecondsAndIgnoresPauseResume() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let track = makeTrack("Repeat Me")
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)
        let trackKey = TrackListeningStat.canonicalKey(title: track.title, artist: track.artist, source: .spotify)

        feed(tracker, track: track, at: start)
        feed(tracker, track: track, at: start.addingTimeInterval(10))
        XCTAssertEqual(store.record(for: "2024-06-15")?.trackPlayCount, 0)

        // Pause and resume the same track: accumulated progress continues, no gap credited.
        feed(tracker, .paused, track: track, at: start.addingTimeInterval(15))
        feed(tracker, track: track, at: start.addingTimeInterval(30))
        feed(tracker, track: track, at: start.addingTimeInterval(35))
        var record = store.record(for: "2024-06-15")
        XCTAssertEqual(record?.trackPlayCount, 1)
        XCTAssertEqual(record?.topTracks[trackKey]?.playCount, 1)
        XCTAssertEqual(record?.totalSeconds ?? -1, 15, accuracy: 0.0001)

        // Another pause/resume of the same track must not add a second play.
        feed(tracker, .paused, track: track, at: start.addingTimeInterval(40))
        feed(tracker, track: track, at: start.addingTimeInterval(50))
        feed(tracker, track: track, at: start.addingTimeInterval(60))
        record = store.record(for: "2024-06-15")
        XCTAssertEqual(record?.trackPlayCount, 1)
        XCTAssertEqual(record?.topTracks[trackKey]?.playCount, 1)
        XCTAssertEqual(record?.totalSeconds ?? -1, 25, accuracy: 0.0001)
    }

    @MainActor
    func testShortTrackCountsPlayOnceCompleted() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let shortTrack = makeTrack("Interlude", duration: 8)
        let unknownDurationTrack = makeTrack("Unknown Duration", duration: 0)
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)

        feed(tracker, track: shortTrack, at: start)
        feed(tracker, track: shortTrack, at: start.addingTimeInterval(8))
        XCTAssertEqual(store.record(for: "2024-06-15")?.trackPlayCount, 1)
        // Continuing the same session does not add another play.
        feed(tracker, track: shortTrack, at: start.addingTimeInterval(16))
        XCTAssertEqual(store.record(for: "2024-06-15")?.trackPlayCount, 1)

        let secondStart = start.addingTimeInterval(20)
        feed(tracker, track: unknownDurationTrack, at: secondStart)
        feed(tracker, track: unknownDurationTrack, at: secondStart.addingTimeInterval(10))
        XCTAssertEqual(store.record(for: "2024-06-15")?.trackPlayCount, 1)
        feed(tracker, track: unknownDurationTrack, at: secondStart.addingTimeInterval(15))
        XCTAssertEqual(store.record(for: "2024-06-15")?.trackPlayCount, 2)
    }

    @MainActor
    func testSwitchingTrackBeforeThresholdDoesNotCountPlay() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let trackA = makeTrack("Track A")
        let trackB = makeTrack("Track B")
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)

        feed(tracker, track: trackA, at: start)
        feed(tracker, track: trackA, at: start.addingTimeInterval(10))
        feed(tracker, track: trackB, at: start.addingTimeInterval(10))
        feed(tracker, track: trackB, at: start.addingTimeInterval(15))

        let record = store.record(for: "2024-06-15")
        XCTAssertEqual(record?.trackPlayCount, 0)
        let keyA = TrackListeningStat.canonicalKey(title: trackA.title, artist: trackA.artist, source: .spotify)
        let keyB = TrackListeningStat.canonicalKey(title: trackB.title, artist: trackB.artist, source: .spotify)
        XCTAssertEqual(record?.topTracks[keyA]?.seconds ?? -1, 10, accuracy: 0.0001)
        XCTAssertEqual(record?.topTracks[keyA]?.playCount, 0)
        XCTAssertEqual(record?.topTracks[keyB]?.seconds ?? -1, 5, accuracy: 0.0001)
        XCTAssertEqual(record?.topTracks[keyB]?.playCount, 0)
    }

    @MainActor
    func testSwitchingBackToSameTrackCountsSecondPlay() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let trackA = makeTrack("Track A")
        let trackB = makeTrack("Track B")
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)

        feed(tracker, track: trackA, at: start)
        feed(tracker, track: trackA, at: start.addingTimeInterval(15))
        // Switch to B, play 16s.
        feed(tracker, track: trackB, at: start.addingTimeInterval(15))
        feed(tracker, track: trackB, at: start.addingTimeInterval(30))
        feed(tracker, track: trackB, at: start.addingTimeInterval(31))
        // Switch back to A, play 15s.
        feed(tracker, track: trackA, at: start.addingTimeInterval(31))
        feed(tracker, track: trackA, at: start.addingTimeInterval(46))

        let record = store.record(for: "2024-06-15")
        let keyA = TrackListeningStat.canonicalKey(title: trackA.title, artist: trackA.artist, source: .spotify)
        let keyB = TrackListeningStat.canonicalKey(title: trackB.title, artist: trackB.artist, source: .spotify)
        XCTAssertEqual(record?.trackPlayCount, 3)
        XCTAssertEqual(record?.topTracks[keyA]?.playCount, 2)
        XCTAssertEqual(record?.topTracks[keyB]?.playCount, 1)
        XCTAssertEqual(record?.topTracks[keyA]?.seconds ?? -1, 30, accuracy: 0.0001)
        XCTAssertEqual(record?.topTracks[keyB]?.seconds ?? -1, 16, accuracy: 0.0001)
        XCTAssertEqual(record?.totalSeconds ?? -1, 46, accuracy: 0.0001)
    }

    // MARK: 7. Streaks

    @MainActor
    func testStreakTodayCountsAndChainsBackwards() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = makeDate(2024, 6, 15, 20, 0, 0, calendar: calendar)
        let track = makeTrack("Daily Track")

        seedListening(store: store, track: track, seconds: 120,
                      endingAt: makeDate(2024, 6, 15, 12, 2, 0, calendar: calendar))
        seedListening(store: store, track: track, seconds: 120,
                      endingAt: makeDate(2024, 6, 14, 12, 2, 0, calendar: calendar))
        seedListening(store: store, track: track, seconds: 120,
                      endingAt: makeDate(2024, 6, 13, 12, 2, 0, calendar: calendar))
        // Below the 60s threshold: must not extend the streak.
        seedListening(store: store, track: track, seconds: 30,
                      endingAt: makeDate(2024, 6, 12, 12, 0, 30, calendar: calendar))

        let summary = store.summary(for: .week7, now: now)
        XCTAssertEqual(summary.todaySeconds, 120, accuracy: 0.0001)
        XCTAssertEqual(summary.currentStreakDays, 3)
        XCTAssertEqual(summary.longestStreakDays, 3)
    }

    @MainActor
    func testStreakSurvivesThroughYesterdayWhenTodayNotYetQualified() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = makeDate(2024, 6, 15, 8, 0, 0, calendar: calendar)
        let track = makeTrack("Daily Track")

        seedListening(store: store, track: track, seconds: 60,
                      endingAt: makeDate(2024, 6, 14, 12, 1, 0, calendar: calendar))
        seedListening(store: store, track: track, seconds: 60,
                      endingAt: makeDate(2024, 6, 13, 12, 1, 0, calendar: calendar))
        seedListening(store: store, track: track, seconds: 30,
                      endingAt: makeDate(2024, 6, 15, 7, 0, 30, calendar: calendar))

        let summary = store.summary(for: .week7, now: now)
        XCTAssertEqual(summary.todaySeconds, 30, accuracy: 0.0001)
        XCTAssertEqual(summary.currentStreakDays, 2)
        XCTAssertEqual(summary.longestStreakDays, 2)
    }

    @MainActor
    func testStreakResetsAfterMissedDayAndThresholdBoundary() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = makeDate(2024, 6, 15, 20, 0, 0, calendar: calendar)
        let track = makeTrack("Daily Track")

        seedListening(store: store, track: track, seconds: 60,
                      endingAt: makeDate(2024, 6, 12, 12, 1, 0, calendar: calendar))
        seedListening(store: store, track: track, seconds: 60,
                      endingAt: makeDate(2024, 6, 13, 12, 1, 0, calendar: calendar))
        seedListening(store: store, track: track, seconds: 59.9,
                      endingAt: makeDate(2024, 6, 14, 12, 0, 0, calendar: calendar).addingTimeInterval(59.9))
        seedListening(store: store, track: track, seconds: 59.9,
                      endingAt: makeDate(2024, 6, 15, 12, 0, 0, calendar: calendar).addingTimeInterval(59.9))

        var summary = store.summary(for: .week7, now: now)
        XCTAssertEqual(summary.currentStreakDays, 0)
        XCTAssertEqual(summary.longestStreakDays, 2)

        // Reaching exactly 60s today qualifies today (yesterday is still below threshold).
        seedListening(store: store, track: track, seconds: 0.2, endingAt: now)
        summary = store.summary(for: .week7, now: now)
        XCTAssertEqual(summary.todaySeconds, 60.1, accuracy: 0.0001)
        XCTAssertEqual(summary.currentStreakDays, 1)
        XCTAssertEqual(summary.longestStreakDays, 2)
    }

    @MainActor
    func testLongestStreakTracksHistoricalRuns() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = makeDate(2024, 6, 15, 20, 0, 0, calendar: calendar)
        let track = makeTrack("Daily Track")

        for day in 1...4 {
            seedListening(store: store, track: track, seconds: 90,
                          endingAt: makeDate(2024, 6, day, 12, 1, 30, calendar: calendar))
        }
        for day in 10...11 {
            seedListening(store: store, track: track, seconds: 90,
                          endingAt: makeDate(2024, 6, day, 12, 1, 30, calendar: calendar))
        }

        var summary = store.summary(for: .week7, now: now)
        XCTAssertEqual(summary.currentStreakDays, 0)
        XCTAssertEqual(summary.longestStreakDays, 4)

        seedListening(store: store, track: track, seconds: 90,
                      endingAt: makeDate(2024, 6, 14, 12, 1, 30, calendar: calendar))
        seedListening(store: store, track: track, seconds: 90,
                      endingAt: makeDate(2024, 6, 15, 12, 1, 30, calendar: calendar))
        summary = store.summary(for: .week7, now: now)
        XCTAssertEqual(summary.currentStreakDays, 2)
        XCTAssertEqual(summary.longestStreakDays, 4)
    }

    // MARK: 8. Zero-Filled Series

    @MainActor
    func testWeek7AndDays30SeriesZeroFillInAscendingOrder() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = makeDate(2024, 6, 15, 12, 0, 0, calendar: calendar)
        let track = makeTrack("Series Track")

        seedListening(store: store, track: track, seconds: 100,
                      endingAt: makeDate(2024, 6, 5, 12, 1, 40, calendar: calendar))
        seedListening(store: store, track: track, seconds: 120,
                      endingAt: makeDate(2024, 6, 15, 12, 2, 0, calendar: calendar))

        let week = store.summary(for: .week7, now: now)
        XCTAssertEqual(week.dailySeries.count, 7)
        XCTAssertEqual(week.dailySeries.first?.dayKey, "2024-06-09")
        XCTAssertEqual(week.dailySeries.last?.dayKey, "2024-06-15")
        XCTAssertEqual(week.dailySeries.map(\.dayKey), week.dailySeries.map(\.dayKey).sorted())
        for (index, point) in week.dailySeries.enumerated() {
            XCTAssertFalse(point.weekdayLabel.isEmpty)
            XCTAssertFalse(point.shortDateLabel.isEmpty)
            if index > 0 {
                let previous = week.dailySeries[index - 1]
                let expected = calendar.date(byAdding: .day, value: 1, to: previous.date)!
                XCTAssertEqual(point.date, expected)
            }
        }
        let zeroPoints = week.dailySeries.filter { $0.totalSeconds == 0 }
        XCTAssertEqual(zeroPoints.count, 6)
        for point in zeroPoints {
            XCTAssertEqual(point.trackPlayCount, 0)
            XCTAssertTrue(point.secondsBySource.isEmpty)
        }
        XCTAssertEqual(week.dailySeries.last?.totalSeconds ?? -1, 120, accuracy: 0.0001)
        XCTAssertEqual(week.rangeTotalSeconds, 120, accuracy: 0.0001)
        XCTAssertEqual(week.rangeDailyAverageSeconds, 120.0 / 7.0, accuracy: 0.0001)
        XCTAssertEqual(week.rangeTrackCount, 1)

        let month = store.summary(for: .days30, now: now)
        XCTAssertEqual(month.dailySeries.count, 30)
        XCTAssertEqual(month.dailySeries.first?.dayKey, "2024-05-17")
        XCTAssertEqual(month.dailySeries.last?.dayKey, "2024-06-15")
        XCTAssertEqual(month.dailySeries.map(\.dayKey), month.dailySeries.map(\.dayKey).sorted())
        XCTAssertEqual(month.dailySeries.first(where: { $0.dayKey == "2024-06-05" })?.totalSeconds ?? -1, 100, accuracy: 0.0001)
        XCTAssertEqual(month.rangeTotalSeconds, 220, accuracy: 0.0001)
        XCTAssertEqual(month.rangeDailyAverageSeconds, 220.0 / 30.0, accuracy: 0.0001)
        XCTAssertEqual(month.rangeTrackCount, 2)
    }

    @MainActor
    func testAllRangeCoversFullHistoryWithZeroFillAndEmptyState() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = makeDate(2024, 6, 15, 12, 0, 0, calendar: calendar)
        let track = makeTrack("History Track")

        let emptyAll = store.summary(for: .all, now: now)
        XCTAssertTrue(emptyAll.dailySeries.isEmpty)
        XCTAssertEqual(emptyAll.rangeTotalSeconds, 0)
        XCTAssertEqual(emptyAll.sourceBreakdown.count, 0)
        XCTAssertEqual(emptyAll.hourlyDistribution.count, 24)
        XCTAssertTrue(emptyAll.hourlyDistribution.allSatisfy { $0 == 0 })
        XCTAssertEqual(emptyAll.peakHourRangeLabel, "暂无听歌记录")
        XCTAssertTrue(emptyAll.topTracks.isEmpty)
        XCTAssertTrue(emptyAll.topArtists.isEmpty)

        seedListening(store: store, track: track, seconds: 90,
                      endingAt: makeDate(2024, 5, 20, 12, 1, 30, calendar: calendar))
        seedListening(store: store, track: track, seconds: 60,
                      endingAt: makeDate(2024, 6, 15, 12, 1, 0, calendar: calendar))

        let all = store.summary(for: .all, now: now)
        XCTAssertEqual(all.dailySeries.count, 27)
        XCTAssertEqual(all.dailySeries.first?.dayKey, "2024-05-20")
        XCTAssertEqual(all.dailySeries.last?.dayKey, "2024-06-15")
        XCTAssertEqual(all.rangeTotalSeconds, 150, accuracy: 0.0001)
        XCTAssertEqual(all.dailySeries.filter { $0.totalSeconds == 0 }.count, 25)
        XCTAssertEqual(all.dailySeries.map(\.dayKey), all.dailySeries.map(\.dayKey).sorted())
    }

    // MARK: 9. Ranking & Top-30 Pruning

    @MainActor
    func testTopArtistsAndTopTracksSortedAndLimitedToEight() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)
        var cursor = start

        for value in stride(from: 10, through: 1, by: -1) {
            let track = makeTrack("Song \(value)", artist: "Artist \(value)")
            feed(tracker, track: track, at: cursor)
            cursor = cursor.addingTimeInterval(Double(value))
            feed(tracker, track: track, at: cursor)
        }

        let summary = store.summary(for: .week7, now: cursor)
        XCTAssertEqual(summary.topTracks.count, 8)
        XCTAssertEqual(summary.topArtists.count, 8)
        XCTAssertEqual(summary.topTracks.map(\.title), (3...10).reversed().map { "Song \($0)" })
        XCTAssertEqual(summary.topArtists.map(\.artist), (3...10).reversed().map { "Artist \($0)" })
        XCTAssertEqual(summary.topTracks.first?.seconds ?? -1, 10, accuracy: 0.0001)
        XCTAssertEqual(summary.topTracks.last?.seconds ?? -1, 3, accuracy: 0.0001)
        XCTAssertEqual(summary.topArtists.first?.seconds ?? -1, 10, accuracy: 0.0001)
        XCTAssertEqual(summary.topArtists.first?.ratio ?? -1, 10.0 / 55.0, accuracy: 0.0001)
        XCTAssertEqual(summary.rangeTotalSeconds, 55, accuracy: 0.0001)
    }

    @MainActor
    func testDailyTopListsPrunedToThirtyOnDisk() throws {
        let calendar = makeCalendar()
        let (store, fileURL, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        var cursor = makeDate(2024, 6, 15, 8, 0, 0, calendar: calendar)
        let dayKey = "2024-06-15"

        for value in 1...35 {
            let track = makeTrack(
                String(format: "Track %02d", value),
                artist: String(format: "Artist %02d", value)
            )
            let tracker = ListeningSessionTracker(store: store)
            let start = cursor
            feed(tracker, track: track, at: start)
            var remaining = Double(value)
            while remaining > 0 {
                let step = min(15, remaining)
                cursor = cursor.addingTimeInterval(step)
                feed(tracker, track: track, at: cursor)
                remaining -= step
            }
        }

        let inMemory = store.record(for: dayKey)
        XCTAssertEqual(inMemory?.topTracks.count, 35)
        XCTAssertEqual(inMemory?.topArtists.count, 35)
        XCTAssertEqual(inMemory?.totalSeconds ?? -1, 630, accuracy: 0.0001)

        XCTAssertTrue(store.flush(now: cursor))
        let reloaded = ListeningStatsStore(storageURL: fileURL, calendar: calendar)
        let record = reloaded.record(for: dayKey)
        XCTAssertEqual(record?.topTracks.count, 30)
        XCTAssertEqual(record?.topArtists.count, 30)
        XCTAssertNotNil(record?.topTracks[TrackListeningStat.canonicalKey(title: "Track 35", artist: "Artist 35", source: .spotify)])
        XCTAssertNotNil(record?.topTracks[TrackListeningStat.canonicalKey(title: "Track 06", artist: "Artist 06", source: .spotify)])
        XCTAssertNil(record?.topTracks[TrackListeningStat.canonicalKey(title: "Track 05", artist: "Artist 05", source: .spotify)])
        XCTAssertNil(record?.topTracks[TrackListeningStat.canonicalKey(title: "Track 01", artist: "Artist 01", source: .spotify)])
        XCTAssertEqual(record?.topArtists["Artist 35"] ?? -1, 35, accuracy: 0.0001)
        XCTAssertEqual(record?.topArtists["Artist 06"] ?? -1, 6, accuracy: 0.0001)
        XCTAssertNil(record?.topArtists["Artist 05"])
        XCTAssertNil(record?.topArtists["Artist 01"])
        XCTAssertEqual(record?.totalSeconds ?? -1, 630, accuracy: 0.0001)
    }

    // MARK: 10. Throttled Persistence, Flush, Reload, Corruption, Clear, Export

    @MainActor
    func testThrottledPersistenceWaitsSixtySecondsAndKeepsMemoryFresh() throws {
        let calendar = makeCalendar()
        let (store, fileURL, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let track = makeTrack("Throttle Track")
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)

        feed(tracker, track: track, at: start)
        for step in 1...29 {
            feed(tracker, track: track, at: start.addingTimeInterval(Double(step * 2)))
            XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path),
                           "Must not write to disk before 60 seconds of dirty data (step \(step))")
        }
        XCTAssertTrue(store.hasPendingChanges)
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(58)), 58, accuracy: 0.0001)

        // At 60s the throttled write fires automatically.
        feed(tracker, track: track, at: start.addingTimeInterval(60))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        let firstDisk = try readDiskDocument(at: fileURL)
        XCTAssertEqual(firstDisk.days["2024-06-15"]?.totalSeconds ?? -1, 60, accuracy: 0.0001)
        XCTAssertEqual(firstDisk.days["2024-06-15"]?.trackPlayCount, 1)

        // Continue to 118s: memory is always live, but disk stays throttled at the 60s snapshot.
        for step in 31...59 {
            feed(tracker, track: track, at: start.addingTimeInterval(Double(step * 2)))
        }
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(118)), 118, accuracy: 0.0001)
        let stillThrottled = try readDiskDocument(at: fileURL)
        XCTAssertEqual(stillThrottled.days["2024-06-15"]?.totalSeconds ?? -1, 60, accuracy: 0.0001)

        // At 120s the second persistence window elapses.
        feed(tracker, track: track, at: start.addingTimeInterval(120))
        let secondDisk = try readDiskDocument(at: fileURL)
        XCTAssertEqual(secondDisk.days["2024-06-15"]?.totalSeconds ?? -1, 120, accuracy: 0.0001)
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(120)), 120, accuracy: 0.0001)
    }

    @MainActor
    func testFlushPersistsAndReloadRestoresAllDetails() throws {
        let calendar = makeCalendar()
        let (store, fileURL, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let track = makeTrack(
            "星海流光",
            artist: "LumiLyric Studio",
            album: "Starlit Sessions",
            duration: 180,
            source: .appleMusic
        )
        let start = makeDate(2024, 6, 15, 12, 0, 0, calendar: calendar)

        feed(tracker, track: track, at: start)
        feed(tracker, track: track, at: start.addingTimeInterval(12))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertTrue(store.flush(now: start.addingTimeInterval(12)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        let reloaded = ListeningStatsStore(storageURL: fileURL, calendar: calendar)
        XCTAssertNil(reloaded.loadWarning)
        XCTAssertEqual(reloaded.document.schemaVersion, 1)
        XCTAssertEqual(reloaded.todaySeconds(now: start), 12, accuracy: 0.0001)
        let record = reloaded.record(for: "2024-06-15")
        XCTAssertEqual(record?.secondsBySource[MusicPlayerSource.appleMusic.rawValue] ?? -1, 12, accuracy: 0.0001)
        XCTAssertEqual(record?.secondsByHour[12] ?? -1, 12, accuracy: 0.0001)
        let key = TrackListeningStat.canonicalKey(title: track.title, artist: track.artist, source: .appleMusic)
        let stat = record?.topTracks[key]
        XCTAssertEqual(stat?.title, "星海流光")
        XCTAssertEqual(stat?.artist, "LumiLyric Studio")
        XCTAssertEqual(stat?.album, "Starlit Sessions")
        XCTAssertEqual(stat?.source, .appleMusic)
        XCTAssertEqual(stat?.seconds ?? -1, 12, accuracy: 0.0001)
        XCTAssertEqual(stat?.playCount, 0)
        XCTAssertEqual(record?.topArtists["LumiLyric Studio"] ?? -1, 12, accuracy: 0.0001)
        // Flushing clean state is a harmless no-op that still reports success.
        XCTAssertTrue(reloaded.flush(now: start.addingTimeInterval(120)))
    }

    @MainActor
    func testPauseAndStopTriggersFlushButRepeatedNonPlayingSamplesDoNotWrite() throws {
        let calendar = makeCalendar()
        let (store, fileURL, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let track = makeTrack("Pause Flush")
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)

        feed(tracker, track: track, at: start)
        feed(tracker, track: track, at: start.addingTimeInterval(4))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        feed(tracker, .paused, track: track, at: start.addingTimeInterval(6))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        let pausedDisk = try readDiskDocument(at: fileURL)
        XCTAssertEqual(pausedDisk.days["2024-06-15"]?.totalSeconds ?? -1, 4, accuracy: 0.0001)

        try FileManager.default.removeItem(at: fileURL)
        feed(tracker, .paused, track: track, at: start.addingTimeInterval(8))
        feed(tracker, .stopped, track: track, at: start.addingTimeInterval(10))
        feed(tracker, .notRunning, track: nil, at: start.addingTimeInterval(12))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path),
                       "Repeated non-playing samples must not rewrite the file")
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(12)), 4, accuracy: 0.0001)
    }

    @MainActor
    func testTrackChangeFlushesPreviousTrackToDisk() throws {
        let calendar = makeCalendar()
        let (store, fileURL, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let trackA = makeTrack("Track A")
        let trackB = makeTrack("Track B")
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)

        feed(tracker, track: trackA, at: start)
        feed(tracker, track: trackA, at: start.addingTimeInterval(6))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        feed(tracker, track: trackB, at: start.addingTimeInterval(8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        let disk = try readDiskDocument(at: fileURL)
        let keyA = TrackListeningStat.canonicalKey(title: trackA.title, artist: trackA.artist, source: .spotify)
        XCTAssertEqual(disk.days["2024-06-15"]?.totalSeconds ?? -1, 6, accuracy: 0.0001)
        XCTAssertEqual(disk.days["2024-06-15"]?.topTracks[keyA]?.seconds ?? -1, 6, accuracy: 0.0001)
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(8)), 6, accuracy: 0.0001)

        feed(tracker, track: trackB, at: start.addingTimeInterval(12))
        XCTAssertEqual(store.todaySeconds(now: start.addingTimeInterval(12)), 10, accuracy: 0.0001)
        let stillOnDisk = try readDiskDocument(at: fileURL)
        XCTAssertEqual(stillOnDisk.days["2024-06-15"]?.totalSeconds ?? -1, 6, accuracy: 0.0001)
    }

    @MainActor
    func testClearAllClearsMemoryAndDisk() throws {
        let calendar = makeCalendar()
        let (store, fileURL, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let track = makeTrack("Clear Me")
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)
        feed(tracker, track: track, at: start)
        feed(tracker, track: track, at: start.addingTimeInterval(10))
        XCTAssertTrue(store.flush(now: start.addingTimeInterval(10)))
        XCTAssertEqual(store.todaySeconds(now: start), 10, accuracy: 0.0001)

        XCTAssertTrue(store.clearAll())
        XCTAssertTrue(store.document.days.isEmpty)
        XCTAssertEqual(store.todaySeconds(now: start), 0)
        XCTAssertNil(store.lastSaveError)

        let disk = try readDiskDocument(at: fileURL)
        XCTAssertEqual(disk.schemaVersion, 1)
        XCTAssertTrue(disk.days.isEmpty)
        let reloaded = ListeningStatsStore(storageURL: fileURL, calendar: calendar)
        XCTAssertTrue(reloaded.document.days.isEmpty)
        XCTAssertEqual(reloaded.todaySeconds(now: start), 0)
        XCTAssertNotNil(store.exportJSONData())
    }

    @MainActor
    func testClearingDuringPlaybackResetsTimeAndPlayThresholdWithoutStoppingPlayback() {
        let calendar = makeCalendar()
        let (store, _, directory) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: directory) }
        let tracker = ListeningSessionTracker(store: store)
        let track = makeTrack("Continuous Song")
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)
        feed(tracker, track: track, at: start)
        feed(tracker, track: track, at: start.addingTimeInterval(10))
        XCTAssertTrue(store.clearAll())
        feed(tracker, track: track, at: start.addingTimeInterval(15))
        XCTAssertTrue(store.days.isEmpty)
        feed(tracker, track: track, at: start.addingTimeInterval(25))
        XCTAssertEqual(store.todaySeconds(now: start), 10)
        XCTAssertEqual(store.summary(for: .week7, now: start).todayTrackCount, 0)
        feed(tracker, track: track, at: start.addingTimeInterval(30))
        XCTAssertEqual(store.summary(for: .week7, now: start).todayTrackCount, 1)
        XCTAssertTrue(store.clearAll())
        feed(tracker, track: track, at: start.addingTimeInterval(32))
        feed(tracker, track: track, at: start.addingTimeInterval(47))
        XCTAssertEqual(store.todaySeconds(now: start), 15)
        XCTAssertEqual(store.summary(for: .week7, now: start).todayTrackCount, 1)
    }

    @MainActor
    func testFailedWriteKeepsMemoryAndReportsFailureForFlushAndClearAll() throws {
        let calendar = makeCalendar()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lumilyric-stats-blocked-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let blocker = directory.appendingPathComponent("not-a-directory")
        try Data("blocked".utf8).write(to: blocker)
        // Parent path is a regular file, so creating the directory / writing must fail.
        let storageURL = blocker.appendingPathComponent("listening-stats.json")
        let store = ListeningStatsStore(storageURL: storageURL, calendar: calendar)
        let tracker = ListeningSessionTracker(store: store)
        let track = makeTrack("Blocked")
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)
        feed(tracker, track: track, at: start)
        feed(tracker, track: track, at: start.addingTimeInterval(10))

        XCTAssertFalse(store.flush(now: start.addingTimeInterval(10)))
        XCTAssertNotNil(store.lastSaveError)
        XCTAssertEqual(store.todaySeconds(now: start), 10, accuracy: 0.0001)
        XCTAssertTrue(store.hasPendingChanges)

        XCTAssertFalse(store.clearAll())
        XCTAssertNotNil(store.lastSaveError)
        XCTAssertEqual(store.todaySeconds(now: start), 10, accuracy: 0.0001)
        XCTAssertFalse(store.document.days.isEmpty)
        feed(tracker, track: track, at: start.addingTimeInterval(15))
        XCTAssertEqual(store.todaySeconds(now: start), 15)
        XCTAssertEqual(store.summary(for: .week7, now: start).todayTrackCount, 1)
    }

    @MainActor
    func testCorruptJSONFallsBackToEmptyAndPreservesBackup() throws {
        let calendar = makeCalendar()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lumilyric-stats-corrupt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("listening-stats.json")
        let corruptBytes = Data("{ definitely not valid json".utf8)
        try corruptBytes.write(to: fileURL)

        let store = ListeningStatsStore(storageURL: fileURL, calendar: calendar)
        XCTAssertTrue(store.document.days.isEmpty)
        XCTAssertNotNil(store.loadWarning)
        let backupURL = try XCTUnwrap(store.corruptedBackupURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))
        XCTAssertEqual(try Data(contentsOf: backupURL), corruptBytes)
        // The original corrupt file is not overwritten during load.
        XCTAssertEqual(try Data(contentsOf: fileURL), corruptBytes)

        // The store remains fully usable afterwards and writes a fresh document while keeping the backup.
        let tracker = ListeningSessionTracker(store: store)
        let track = makeTrack("Fresh Start")
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)
        feed(tracker, track: track, at: start)
        feed(tracker, track: track, at: start.addingTimeInterval(5))
        XCTAssertTrue(store.flush(now: start.addingTimeInterval(5)))
        let reloaded = ListeningStatsStore(storageURL: fileURL, calendar: calendar)
        XCTAssertNil(reloaded.loadWarning)
        XCTAssertEqual(reloaded.todaySeconds(now: start), 5, accuracy: 0.0001)
        XCTAssertEqual(try Data(contentsOf: backupURL), corruptBytes)
    }

    @MainActor
    func testEmptyOrWrongShapeFileIsSafelyBackedUp() throws {
        let calendar = makeCalendar()
        let payloads: [Data] = [
            Data(),
            Data("[]".utf8),
            Data("{\"days\": 123}".utf8)
        ]
        for payload in payloads {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("lumilyric-stats-bad-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let fileURL = directory.appendingPathComponent("listening-stats.json")
            try payload.write(to: fileURL)
            let store = ListeningStatsStore(storageURL: fileURL, calendar: calendar)
            XCTAssertTrue(store.document.days.isEmpty)
            XCTAssertNotNil(store.loadWarning)
            XCTAssertNotNil(store.corruptedBackupURL)
        }
    }

    @MainActor
    func testExportJSONDataIsPrettyPrintedAndRoundTrips() throws {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let track = makeTrack("Export Me", source: .neteaseMusic)
        let start = makeDate(2024, 6, 15, 10, 0, 0, calendar: calendar)
        feed(tracker, track: track, at: start)
        feed(tracker, track: track, at: start.addingTimeInterval(10))

        let data = try XCTUnwrap(store.exportJSONData())
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("\n"))
        XCTAssertTrue(text.contains("\"schemaVersion\""))
        XCTAssertTrue(text.contains("\"days\""))
        let decoded = try JSONDecoder().decode(ListeningStatsDocument.self, from: data)
        XCTAssertEqual(decoded, store.document)
        XCTAssertEqual(decoded.days["2024-06-15"]?.secondsBySource[MusicPlayerSource.neteaseMusic.rawValue] ?? -1, 10, accuracy: 0.0001)

        let emptyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lumilyric-stats-export-empty-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: emptyDir) }
        let emptyStore = ListeningStatsStore(storageURL: emptyDir.appendingPathComponent("stats.json"), calendar: calendar)
        let emptyData = try XCTUnwrap(emptyStore.exportJSONData())
        let emptyDoc = try JSONDecoder().decode(ListeningStatsDocument.self, from: emptyData)
        XCTAssertTrue(emptyDoc.days.isEmpty)
    }

    func testDocumentDecodingToleratesMissingOptionalFields() throws {
        let legacyJSON = """
        {
          "days": {
            "2024-06-15": {
              "dayKey": "2024-06-15",
              "totalSeconds": 120
            }
          }
        }
        """
        let decoded = try JSONDecoder().decode(ListeningStatsDocument.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.schemaVersion, 1)
        let record = try XCTUnwrap(decoded.days["2024-06-15"])
        XCTAssertEqual(record.totalSeconds, 120, accuracy: 0.0001)
        XCTAssertEqual(record.trackPlayCount, 0)
        XCTAssertTrue(record.secondsBySource.isEmpty)
        XCTAssertTrue(record.secondsByHour.isEmpty)
        XCTAssertTrue(record.topTracks.isEmpty)
        XCTAssertTrue(record.topArtists.isEmpty)
    }

    func testAllTimeSummarizesSparseHistoryWithoutFillingMillenniaOfDays() throws {
        let calendar = makeCalendar()
        let now = makeDate(2026, 12, 15, 12, 0, 0, calendar: calendar)
        let old = "0001-01-01"
        let today = "2026-12-15"
        let track = TrackListeningStat(trackKey: "song", title: "Song", artist: "Artist", album: "",
                                       source: .spotify, seconds: 300, playCount: 3)
        let document = ListeningStatsDocument(days: [
            old: DailyListeningRecord(dayKey: old, totalSeconds: 300, trackPlayCount: 3,
                secondsBySource: ["spotify": 300], secondsByHour: [15: 300],
                topTracks: ["song": track], topArtists: ["Artist": 300]),
            today: DailyListeningRecord(dayKey: today, totalSeconds: 120, trackPlayCount: 1,
                secondsBySource: ["appleMusic": 120], secondsByHour: [9: 120]),
            "2026-12-16": DailyListeningRecord(dayKey: "2026-12-16", totalSeconds: 900),
            "2026-02-31": DailyListeningRecord(dayKey: "2026-02-31", totalSeconds: 900)
        ])
        let all = ListeningStatsCalculator.summary(from: document, calendar: calendar, range: .all, now: now)
        XCTAssertEqual(all.rangeStartDayKey, old)
        XCTAssertGreaterThan(all.rangeDayCount, 730_000)
        XCTAssertEqual(all.rangeTotalSeconds, 420)
        XCTAssertEqual(all.rangeTrackCount, 4)
        XCTAssertEqual(all.rangeDailyAverageSeconds, 420 / Double(all.rangeDayCount))
        XCTAssertEqual(all.dailySeries.count, 30)
        XCTAssertEqual(all.dailySeries.first?.dayKey, "2026-11-16")
        XCTAssertEqual(all.dailySeries.last?.dayKey, today)
        XCTAssertEqual(all.dailySeries.map(\.totalSeconds).reduce(0, +), 120)
        XCTAssertEqual(all.sourceBreakdown.map(\.seconds), [300, 120])
        XCTAssertEqual(all.hourlyDistribution[15], 300)
        XCTAssertEqual(all.hourlyDistribution[9], 120)
        XCTAssertEqual(all.topArtists.first?.seconds, 300)
        XCTAssertEqual(all.topTracks, [track])
        XCTAssertEqual(all.longestStreakDays, 1)
        XCTAssertEqual(all.currentStreakDays, 1)
        let week = ListeningStatsCalculator.summary(from: document, calendar: calendar, range: .week7, now: now)
        XCTAssertEqual(week.rangeTotalSeconds, 120)
        XCTAssertTrue(week.topTracks.isEmpty)
    }

    func testDecodeBoundsHugeCountsAndSecondsAtEveryLevel() throws {
        let input = """
        {"schemaVersion":1e300,"days":{"2026-12-15":{
          "dayKey":"2026-12-15","totalSeconds":1e300,"trackPlayCount":1e300,
          "secondsBySource":{"spotify":1e300,"appleMusic":-1,"neteaseMusic":1e300},
          "secondsByHour":{"0":1e300,"3":-1,"24":10},
          "topArtists":{"Artist":1e300,"Other":-1},
          "topTracks":{"id":{"trackKey":"id","title":"Song","artist":"Artist","album":"",
            "source":"spotify","seconds":1e300,"playCount":1e300}}
        }}}
        """
        let doc = try JSONDecoder().decode(ListeningStatsDocument.self, from: Data(input.utf8))
        XCTAssertEqual(doc.schemaVersion, 65_535)
        let day = try XCTUnwrap(doc.days["2026-12-15"])
        let limit = ListeningStatsLimits.dailySeconds
        XCTAssertEqual(day.totalSeconds, limit)
        XCTAssertEqual(day.trackPlayCount, Int(limit))
        XCTAssertEqual(day.secondsBySource["spotify"], limit)
        XCTAssertEqual(day.secondsBySource["appleMusic"], 0)
        XCTAssertEqual(day.secondsByHour, [0: ListeningStatsLimits.hourlySeconds, 3: 0])
        XCTAssertEqual(day.topArtists, ["Artist": limit, "Other": 0])
        XCTAssertEqual(day.topTracks["id"]?.seconds, limit)
        XCTAssertEqual(day.topTracks["id"]?.playCount, Int(limit))
        let calendar = makeCalendar()
        let now = makeDate(2026, 12, 15, 12, 0, 0, calendar: calendar)
        let all = ListeningStatsCalculator.summary(from: doc, calendar: calendar, range: .all, now: now)
        XCTAssertEqual(all.sourceBreakdown.map(\.ratio), [0.5, 0.5])
        XCTAssertEqual(try JSONDecoder().decode(ListeningStatsDocument.self, from: JSONEncoder().encode(doc)), doc)
    }

    func testDecodeNonFiniteAndNegativeValuesAsZero() throws {
        let input = """
        {"schemaVersion":-1,"days":{"2026-12-15":{
          "dayKey":"2026-12-15","totalSeconds":"Infinity","trackPlayCount":-10,
          "secondsBySource":{"spotify":"NaN"},"secondsByHour":{"0":"-Infinity"},
          "topArtists":{"Artist":"NaN"},
          "topTracks":{"id":{"trackKey":"id","title":"Song","artist":"Artist","album":"",
            "source":"spotify","seconds":-1e300,"playCount":"Infinity"}}
        }}}
        """
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN"
        )
        let doc = try decoder.decode(ListeningStatsDocument.self, from: Data(input.utf8))
        XCTAssertEqual(doc.schemaVersion, 1)
        let day = try XCTUnwrap(doc.days["2026-12-15"])
        XCTAssertEqual(day.totalSeconds, 0)
        XCTAssertEqual(day.trackPlayCount, 0)
        XCTAssertEqual(day.secondsBySource, ["spotify": 0])
        XCTAssertEqual(day.secondsByHour, [0: 0])
        XCTAssertEqual(day.topArtists, ["Artist": 0])
        XCTAssertEqual(day.topTracks["id"]?.seconds, 0)
        XCTAssertEqual(day.topTracks["id"]?.playCount, 0)
    }

    // MARK: 11. Peak Hour Labels & Summary Math

    func testPeakHourRangeLabelsCoverAllNamedWindows() {
        XCTAssertEqual(ListeningStatsCalculator.peakHourRangeLabel(for: 23), "深夜聆听（22:00–02:00）")
        XCTAssertEqual(ListeningStatsCalculator.peakHourRangeLabel(for: 0), "深夜聆听（22:00–02:00）")
        XCTAssertEqual(ListeningStatsCalculator.peakHourRangeLabel(for: 3), "凌晨私语（02:00–06:00）")
        XCTAssertEqual(ListeningStatsCalculator.peakHourRangeLabel(for: 7), "清晨唤醒（06:00–09:00）")
        XCTAssertEqual(ListeningStatsCalculator.peakHourRangeLabel(for: 9), "上午律动（09:00–12:00）")
        XCTAssertEqual(ListeningStatsCalculator.peakHourRangeLabel(for: 12), "午间小憩（12:00–14:00）")
        XCTAssertEqual(ListeningStatsCalculator.peakHourRangeLabel(for: 15), "午后专注（14:00–18:00）")
        XCTAssertEqual(ListeningStatsCalculator.peakHourRangeLabel(for: 19), "傍晚漫步（18:00–20:00）")
        XCTAssertEqual(ListeningStatsCalculator.peakHourRangeLabel(for: 21), "夜晚沉醉（20:00–22:00）")
        XCTAssertEqual(ListeningStatsCalculator.peakHourIndex(in: Array(repeating: 0, count: 24)), 0)
    }

    @MainActor
    func testSummaryPeakHourUsesHourlyDistribution() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = ListeningSessionTracker(store: store)
        let track = makeTrack("Afternoon Focus")
        let start = makeDate(2024, 6, 15, 15, 0, 0, calendar: calendar)
        feed(tracker, track: track, at: start)
        feed(tracker, track: track, at: start.addingTimeInterval(10))

        let summary = store.summary(for: .week7, now: start.addingTimeInterval(10))
        XCTAssertEqual(summary.hourlyDistribution.count, 24)
        XCTAssertEqual(summary.hourlyDistribution[15], 10, accuracy: 0.0001)
        XCTAssertEqual(summary.peakHourRangeLabel, "午后专注（14:00–18:00）")
    }

    @MainActor
    func testTodayYesterdayAndRangeAverageCalculations() {
        let calendar = makeCalendar()
        let (store, _, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = makeDate(2024, 6, 15, 12, 0, 0, calendar: calendar)
        let yesterdayTrack = makeTrack("Yesterday Song", artist: "Yesterday Artist")
        let todayTrack = makeTrack("Today Song", artist: "Today Artist")

        seedListening(store: store, track: yesterdayTrack, seconds: 120,
                      endingAt: makeDate(2024, 6, 14, 12, 2, 0, calendar: calendar))
        seedListening(store: store, track: todayTrack, seconds: 30,
                      endingAt: makeDate(2024, 6, 15, 12, 0, 30, calendar: calendar))

        let summary = store.summary(for: .week7, now: now)
        XCTAssertEqual(summary.todaySeconds, 30, accuracy: 0.0001)
        XCTAssertEqual(summary.yesterdaySeconds, 120, accuracy: 0.0001)
        XCTAssertEqual(summary.todayTrackCount, 1)
        XCTAssertEqual(summary.rangeTotalSeconds, 150, accuracy: 0.0001)
        XCTAssertEqual(summary.rangeDailyAverageSeconds, 150.0 / 7.0, accuracy: 0.0001)
        XCTAssertEqual(summary.rangeTrackCount, 2)
        XCTAssertEqual(summary.sourceBreakdown.count, 1)
        XCTAssertEqual(summary.sourceBreakdown.first?.source, .spotify)
        XCTAssertEqual(summary.sourceBreakdown.first?.seconds ?? -1, 150, accuracy: 0.0001)
        XCTAssertEqual(summary.sourceBreakdown.first?.ratio ?? -1, 1.0, accuracy: 0.0001)
        XCTAssertEqual(summary.hourlyDistribution[12], 150, accuracy: 0.0001)
        XCTAssertEqual(summary.hourlyDistribution.reduce(0, +), 150, accuracy: 0.0001)
        XCTAssertEqual(summary.topTracks.map(\.title), ["Yesterday Song", "Today Song"])
        XCTAssertEqual(summary.topArtists.map(\.artist), ["Yesterday Artist", "Today Artist"])
    }

    @MainActor
    func testDemoPreviewIsRichDeterministicAndFictional() {
        let calendar = makeCalendar()
        let now = makeDate(2024, 6, 15, 20, 0, 0, calendar: calendar)

        let summary = ListeningStatsSummary.demoPreview(now: now, calendar: calendar)
        let repeated = ListeningStatsSummary.demoPreview(now: now, calendar: calendar)
        XCTAssertEqual(summary, repeated)

        XCTAssertEqual(summary.dailySeries.count, 30)
        XCTAssertEqual(summary.dailySeries.last?.dayKey, "2024-06-15")
        XCTAssertEqual(summary.dailySeries.map(\.dayKey), summary.dailySeries.map(\.dayKey).sorted())
        for (index, point) in summary.dailySeries.enumerated() where index > 0 {
            let expected = calendar.date(byAdding: .day, value: 1, to: summary.dailySeries[index - 1].date)!
            XCTAssertEqual(point.date, expected)
        }
        XCTAssertEqual(summary.dailySeries.filter { $0.totalSeconds == 0 }.count, 4)
        XCTAssertGreaterThan(summary.rangeTotalSeconds, 60_000)
        XCTAssertEqual(summary.dailySeries.reduce(0) { $0 + $1.totalSeconds }, summary.rangeTotalSeconds, accuracy: 0.001)
        XCTAssertGreaterThan(summary.todaySeconds, 60)
        XCTAssertGreaterThan(summary.yesterdaySeconds, 60)
        XCTAssertGreaterThan(summary.todayTrackCount, 0)
        XCTAssertGreaterThanOrEqual(summary.currentStreakDays, 1)
        XCTAssertGreaterThanOrEqual(summary.longestStreakDays, summary.currentStreakDays)
        XCTAssertGreaterThanOrEqual(summary.rangeTrackCount, 30)

        XCTAssertEqual(summary.hourlyDistribution.count, 24)
        XCTAssertEqual(summary.hourlyDistribution.reduce(0, +), summary.rangeTotalSeconds, accuracy: 0.05)
        XCTAssertEqual(summary.peakHourRangeLabel, "深夜聆听（22:00–02:00）")

        XCTAssertEqual(summary.sourceBreakdown.count, 3)
        XCTAssertEqual(summary.sourceBreakdown.map(\.source), [.spotify, .appleMusic, .neteaseMusic])
        XCTAssertEqual(summary.sourceBreakdown.reduce(0) { $0 + $1.ratio }, 1.0, accuracy: 0.001)

        let topTrack = summary.topTracks.first
        XCTAssertEqual(topTrack?.title, "星海流光")
        XCTAssertEqual(topTrack?.artist, "LumiLyric Studio")
        XCTAssertLessThanOrEqual(summary.topTracks.count, 8)
        XCTAssertLessThanOrEqual(summary.topArtists.count, 8)
        XCTAssertEqual(summary.topArtists.first?.artist, "LumiLyric Studio")
    }

    // MARK: 12. LyricsViewModel Integration

    @MainActor
    private func makeIntegrationViewModel(
        store: ListeningStatsStore
    ) -> (viewModel: LyricsViewModel, cleanup: () -> Void) {
        let suite = "com.zhenghuan.LumiLyric.stats-vm.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let cache = FileManager.default.temporaryDirectory
            .appendingPathComponent("lumilyric-stats-vm-\(UUID().uuidString)", isDirectory: true)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StatsOfflineLyricsProtocol.self]
        let viewModel = LyricsViewModel(
            themeStore: ThemeStore(userDefaults: defaults, saveDebounceInterval: 0),
            lyricsService: LyricsService(cacheDirectory: cache, sessionConfiguration: config),
            quotesStore: LyricQuotesStore(storageURL: cache.appendingPathComponent("quotes.json")),
            statsStore: store
        )
        return (viewModel, {
            viewModel.stop()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: cache)
        })
    }

    @MainActor
    func testViewModelRecordsRealPlaybackAndFlushesOnStop() throws {
        let calendar = makeCalendar()
        let (store, fileURL, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (viewModel, cleanup) = makeIntegrationViewModel(store: store)
        defer { cleanup() }
        let start = makeDate(2024, 6, 15, 12, 0, 0, calendar: calendar)
        let track = makeTrack("ViewModel Song", artist: "ViewModel Artist")

        XCTAssertTrue(viewModel.statsStore === store)
        XCTAssertTrue(viewModel.listeningStatsStore === store)
        viewModel.applySpotifySnapshot(
            SpotifySnapshot(status: .playing, track: track, position: 0, sampledAt: 1),
            forceSnap: true,
            now: start
        )
        viewModel.applySpotifySnapshot(
            SpotifySnapshot(status: .playing, track: track, position: 10, sampledAt: 11),
            forceSnap: true,
            now: start.addingTimeInterval(10)
        )
        XCTAssertEqual(store.todaySeconds(now: start), 10, accuracy: 0.0001)
        XCTAssertGreaterThan(viewModel.statsVersion, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        viewModel.stop()
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        let reloaded = ListeningStatsStore(storageURL: fileURL, calendar: calendar)
        XCTAssertEqual(reloaded.todaySeconds(now: start), 10, accuracy: 0.0001)
        XCTAssertEqual(reloaded.record(for: "2024-06-15")?.trackPlayCount, 0)
    }

    @MainActor
    func testViewModelDemoModeNeverCountsAndFlushesRealSession() throws {
        let calendar = makeCalendar()
        let (store, fileURL, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (viewModel, cleanup) = makeIntegrationViewModel(store: store)
        defer { cleanup() }
        let start = makeDate(2024, 6, 15, 12, 0, 0, calendar: calendar)
        let track = makeTrack("Real Song")
        let otherTrack = makeTrack("Other Real Song")

        viewModel.applySpotifySnapshot(
            SpotifySnapshot(status: .playing, track: track, position: 0, sampledAt: 1),
            forceSnap: true,
            now: start
        )
        viewModel.applySpotifySnapshot(
            SpotifySnapshot(status: .playing, track: track, position: 8, sampledAt: 9),
            forceSnap: true,
            now: start.addingTimeInterval(8)
        )
        XCTAssertEqual(store.todaySeconds(now: start), 8, accuracy: 0.0001)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        // Entering demo mode closes the real session and flushes the 8s immediately.
        viewModel.isDemoMode = true
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(store.todaySeconds(now: start), 8, accuracy: 0.0001)

        // Snapshots arriving while in demo mode are never counted.
        for step in stride(from: 20.0, through: 50.0, by: 10.0) {
            viewModel.applySpotifySnapshot(
                SpotifySnapshot(status: .playing, track: otherTrack, position: 0, sampledAt: step),
                forceSnap: true,
                now: start.addingTimeInterval(step)
            )
        }
        XCTAssertEqual(store.todaySeconds(now: start), 8, accuracy: 0.0001)
        let diskDuringDemo = try readDiskDocument(at: fileURL)
        XCTAssertEqual(diskDuringDemo.days["2024-06-15"]?.totalSeconds ?? -1, 8, accuracy: 0.0001)

        // Leaving demo returns to real tracking without crediting the demo period.
        viewModel.isDemoMode = false
        viewModel.applySpotifySnapshot(
            SpotifySnapshot(status: .playing, track: track, position: 0, sampledAt: 60),
            forceSnap: true,
            now: start.addingTimeInterval(60)
        )
        viewModel.applySpotifySnapshot(
            SpotifySnapshot(status: .playing, track: track, position: 10, sampledAt: 70),
            forceSnap: true,
            now: start.addingTimeInterval(70)
        )
        XCTAssertEqual(store.todaySeconds(now: start), 18, accuracy: 0.0001)

        viewModel.stop()
        let reloaded = ListeningStatsStore(storageURL: fileURL, calendar: calendar)
        XCTAssertEqual(reloaded.todaySeconds(now: start), 18, accuracy: 0.0001)
    }

    @MainActor
    func testViewModelPausedSnapshotFlushesWithoutAddingGap() throws {
        let calendar = makeCalendar()
        let (store, fileURL, dir) = makeTempStore(calendar: calendar)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (viewModel, cleanup) = makeIntegrationViewModel(store: store)
        defer { cleanup() }
        let start = makeDate(2024, 6, 15, 12, 0, 0, calendar: calendar)
        let track = makeTrack("Paused Song")

        viewModel.applySpotifySnapshot(
            SpotifySnapshot(status: .playing, track: track, position: 0, sampledAt: 1),
            forceSnap: true,
            now: start
        )
        viewModel.applySpotifySnapshot(
            SpotifySnapshot(status: .playing, track: track, position: 4, sampledAt: 5),
            forceSnap: true,
            now: start.addingTimeInterval(4)
        )
        viewModel.applySpotifySnapshot(
            SpotifySnapshot(status: .paused, track: track, position: 4, sampledAt: 11),
            forceSnap: true,
            now: start.addingTimeInterval(10)
        )
        XCTAssertEqual(store.todaySeconds(now: start), 4, accuracy: 0.0001)
        let pausedDisk = try readDiskDocument(at: fileURL)
        XCTAssertEqual(pausedDisk.days["2024-06-15"]?.totalSeconds ?? -1, 4, accuracy: 0.0001)

        // Resume: pause gap is not credited, and the same track does not double count its play.
        viewModel.applySpotifySnapshot(
            SpotifySnapshot(status: .playing, track: track, position: 4, sampledAt: 21),
            forceSnap: true,
            now: start.addingTimeInterval(20)
        )
        viewModel.applySpotifySnapshot(
            SpotifySnapshot(status: .playing, track: track, position: 6, sampledAt: 23),
            forceSnap: true,
            now: start.addingTimeInterval(22)
        )
        XCTAssertEqual(store.todaySeconds(now: start), 6, accuracy: 0.0001)
        let record = store.record(for: "2024-06-15")
        XCTAssertEqual(record?.trackPlayCount, 0)
        let key = TrackListeningStat.canonicalKey(title: track.title, artist: track.artist, source: .spotify)
        XCTAssertEqual(record?.topTracks[key]?.seconds ?? -1, 6, accuracy: 0.0001)
    }
}
