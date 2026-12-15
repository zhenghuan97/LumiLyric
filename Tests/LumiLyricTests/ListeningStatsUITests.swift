import AppKit
import SwiftUI
import XCTest
@testable import LumiLyricCore

final class ListeningStatsUITests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return calendar
    }

    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 20))!
    }

    func testDurationAndComparisonUseWholeMinutes() {
        XCTAssertEqual(StatsText.duration(0), "0 分钟")
        XCTAssertEqual(StatsText.duration(45), "< 1 分钟")
        XCTAssertEqual(StatsText.duration(12 * 60), "12 分钟")
        XCTAssertEqual(StatsText.duration(3600), "1 小时")
        XCTAssertEqual(StatsText.duration(3900), "1 小时 5 分")
        XCTAssertEqual(StatsText.comparison(today: 1800, yesterday: 720), "较昨日 +18 分钟")
        XCTAssertEqual(StatsText.comparison(today: 600, yesterday: 1320), "较昨日 少 12 分钟")
        XCTAssertEqual(StatsText.comparison(today: 600, yesterday: 600), "与昨日持平")
        XCTAssertEqual(StatsText.comparison(today: 605, yesterday: 600), "与昨日持平")
    }

    func testSettingsAndRanges() {
        let tabs = SettingsTab.allCases
        XCTAssertEqual(tabs.firstIndex(of: .listeningStats), tabs.firstIndex(of: .quotes).map { $0 + 1 })
        XCTAssertEqual(SettingsTab(rawValue: "listeningStats")?.title, "听歌统计")
        XCTAssertEqual(StatsRange.allCases.map(\.rawValue), ["近 7 天", "近 30 天", "全部"])
    }

    func testSourceLabelsAccountForRoundingAcrossAllSegments() {
        for range in StatsRange.allCases {
            let items = ListeningStatsSummary.demoPreview(range: range, now: now, calendar: calendar).sourceBreakdown
            let values = items.compactMap { Int(StatsText.percentage($0, in: items).dropLast()) }
            XCTAssertEqual(values.reduce(0, +), 100)
        }
        let tiny = SourceBreakdownItem(source: .spotify, seconds: 1, ratio: 0.0001)
        XCTAssertEqual(StatsText.percentage(tiny, in: [tiny]), "<1%")
        let shares = [
            SourceBreakdownItem(source: .spotify, seconds: 474, ratio: 0.474),
            SourceBreakdownItem(source: .appleMusic, seconds: 311, ratio: 0.311),
            SourceBreakdownItem(source: .neteaseMusic, seconds: 215, ratio: 0.215)
        ]
        XCTAssertEqual(shares.map { StatsText.percentage($0, in: shares) }, ["47%", "31%", "22%"])
    }

    func testChartScalingAndSparseTicks() {
        let empty = ListeningChartScale(peak: 0)
        XCTAssertEqual(empty.fraction(0), 0)
        XCTAssertTrue(empty.fraction(0).isFinite)
        let scale = ListeningChartScale(peak: 6800)
        XCTAssertEqual(scale.maximum, 7200)
        XCTAssertEqual(scale.fraction(-1), 0)
        XCTAssertEqual(scale.fraction(3600), 0.5)
        XCTAssertEqual(scale.fraction(8000), 1)
        XCTAssertEqual(scale.label(1), "30 分")
        XCTAssertEqual(scale.label(4), "2 小时")
        XCTAssertEqual(ListeningChartScale.labelIndices(count: 7), Array(0..<7))
        let ticks = ListeningChartScale.labelIndices(count: 30)
        XCTAssertEqual(ticks.first, 0)
        XCTAssertEqual(ticks.last, 29)
        XCTAssertTrue(zip(ticks, ticks.dropFirst()).allSatisfy { $1 - $0 >= 5 })
    }

    func testHoverSelectsWholeDaySlotIncludingBothEdges() {
        XCTAssertNil(ListeningChartScale.index(at: 1, width: 0, count: 7))
        XCTAssertNil(ListeningChartScale.index(at: 80, width: 700, count: 0))
        XCTAssertNil(ListeningChartScale.index(at: -1, width: 700, count: 7))
        XCTAssertNil(ListeningChartScale.index(at: 701, width: 700, count: 7))
        XCTAssertEqual(ListeningChartScale.index(at: 0, width: 700, count: 7), 0)
        XCTAssertEqual(ListeningChartScale.index(at: 99.9, width: 700, count: 7), 0)
        XCTAssertEqual(ListeningChartScale.index(at: 100, width: 700, count: 7), 1)
        XCTAssertEqual(ListeningChartScale.index(at: 700, width: 700, count: 7), 6)
        for index in 0..<30 {
            XCTAssertEqual(ListeningChartScale.index(at: CGFloat(index * 20 + 10), width: 600, count: 30), index)
        }
    }

    @MainActor
    func testHoverDetailsKeepChartHeightStableOnListeningAndRestDays() throws {
        let days = ListeningStatsSummary.demoPreview(now: now, calendar: calendar).dailySeries
        let rest = try XCTUnwrap(days.firstIndex { $0.totalSeconds == 0 })
        var images = Set<Data>()
        var heights = Set<Int>()
        for index in [nil, rest, days.count - 1] {
            let chart = DailyListeningChart(series: days, selected: index)
                .frame(width: 408).padding(16)
                .background(.white)
                .environment(\.colorScheme, .light)
            let png = try XCTUnwrap(LyricShareCardExporter.opaquePNG(chart))
            if index == days.count - 1 { try savePreview(png, name: "hover") }
            images.insert(png)
            heights.insert(try XCTUnwrap(NSBitmapImageRep(data: png)).pixelsHigh)
        }
        XCTAssertEqual(images.count, 3)
        XCTAssertEqual(heights.count, 1)
    }

    @MainActor
    func testEmptyPreviewAndReturnToRealRecordsAreIsolated() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("stats.json")
        let store = ListeningStatsStore(storageURL: url, calendar: calendar)
        var selection = ListeningStatsState()
        XCTAssertTrue(selection.isEmpty(selection.summary(store: store, now: now)))
        selection.isPreview = true
        let week = selection.summary(store: store, now: now)
        XCTAssertFalse(selection.isEmpty(week))
        XCTAssertEqual(week.dailySeries.count, 7)
        XCTAssertEqual(week.rangeTotalSeconds, week.dailySeries.map(\.totalSeconds).reduce(0, +))
        XCTAssertEqual(week.artistRanking.count, 5)
        XCTAssertEqual(week.trackRanking.count, 5)
        selection.range = .days30
        let month = selection.summary(store: store, now: now)
        XCTAssertGreaterThan(month.rangeTotalSeconds, week.rangeTotalSeconds)
        XCTAssertEqual(month.dailySeries.count, 30)
        selection.isPreview = false
        XCTAssertTrue(selection.isEmpty(selection.summary(store: store, now: now)))
        XCTAssertEqual(store.revision, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        let track = TrackInfo(id: "fixture", title: "测试单曲", artist: "测试歌手", album: "", duration: 90)
        store.recordListening(track: track, source: .spotify, start: now, seconds: 45, now: now)
        let real = selection.summary(store: store, now: now)
        XCTAssertFalse(selection.isEmpty(real))
        selection.isPreview = true
        XCTAssertEqual(selection.summary(store: store, now: now), month)
        selection.isPreview = false
        XCTAssertEqual(selection.summary(store: store, now: now), real)
    }

    @MainActor
    func testReportKeepsItsSnapshotAndTodayUsesOnlyTodaysTracks() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ListeningStatsStore(storageURL: directory.appendingPathComponent("stats.json"), calendar: calendar)
        let report = ListeningReport(store: store, selection: .init(range: .all, isPreview: true), now: now)
        XCTAssertEqual(report.initialPeriod, .range(.all))
        let today = report.summary(for: .today)
        let month = report.summary(for: .range(.days30))
        XCTAssertEqual(today.rangeTotalSeconds, month.todaySeconds)
        XCTAssertEqual(today.rangeTrackCount, month.todayTrackCount)
        XCTAssertEqual(today.currentStreakDays, month.currentStreakDays)
        XCTAssertEqual(today.dailySeries.count, 1)
        XCTAssertEqual(today.topTracks.map(\.seconds).reduce(0, +), today.todaySeconds)
        XCTAssertEqual(today.hourlyDistribution.reduce(0, +), today.todaySeconds)
        XCTAssertEqual(today.sourceBreakdown.map(\.seconds).reduce(0, +), today.todaySeconds)
        XCTAssertEqual(report.summary(for: .range(.week7)), .demoPreview(range: .week7, now: now, calendar: calendar))

        let real = ListeningReport(store: store, selection: .init(), now: now)
        let track = TrackInfo(id: "local", title: "测试", artist: "测试歌手", album: "", duration: 120)
        store.recordListening(track: track, source: .spotify, start: now, seconds: 40, now: now)
        XCTAssertEqual(real.summary(for: .today).rangeTotalSeconds, 0)
        XCTAssertEqual(store.todaySeconds(now: now), 40)
    }

    @MainActor
    func testPosterIsOpaqueNonblankAndRoundTripsOnPrivatePasteboard() throws {
        let summary = ListeningStatsSummary.demoPreview(now: now, calendar: calendar)
        let png = try XCTUnwrap(ListeningStatsPosterExporter.png(
            summary: summary, period: .range(.days30), isPreview: true
        ))
        try savePreview(png, name: "poster")
        let image = try XCTUnwrap(NSBitmapImageRep(data: png))
        XCTAssertEqual(image.pixelsWide, 1080)
        XCTAssertEqual(image.pixelsHigh, 1440)
        XCTAssertFalse(image.hasAlpha)
        XCTAssertEqual(png[25], 2, "PNG must use RGB without an alpha channel")
        var brightPixels = 0
        var darkPixels = 0
        for y in stride(from: 0, to: image.pixelsHigh, by: 8) {
            for x in stride(from: 0, to: image.pixelsWide, by: 8) {
                let color = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                if color.greenComponent > 0.8 { brightPixels += 1 }
                if color.greenComponent < 0.25 { darkPixels += 1 }
            }
        }
        XCTAssertGreaterThan(brightPixels, 150)
        XCTAssertGreaterThan(darkPixels, 2000)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(ListeningStatsPosterExporter.writePNG(png, to: board))
        XCTAssertEqual(board.data(forType: .png), png)
        XCTAssertNotNil(board.data(forType: .tiff))
        let pasted = try XCTUnwrap(NSImage(pasteboard: board))
        XCTAssertEqual(pasted.representations.first?.pixelsWide, 1080)
        XCTAssertEqual(pasted.representations.first?.pixelsHigh, 1440)
    }

    @MainActor
    func testDashboardRendersAtNormalAndMinimumWidths() throws {
        let cases: [(String, StatsRange, Bool, CGFloat, ColorScheme)] = [
            ("7d", .week7, true, 780, .light),
            ("30d", .days30, true, 780, .dark),
            ("empty", .week7, false, 700, .light),
            ("compact", .days30, true, 480, .light)
        ]
        for (name, range, preview, width, scheme) in cases {
            let summary = preview ? ListeningStatsSummary.demoPreview(range: range, now: now, calendar: calendar)
                                  : ListeningStatsSummary()
            let page = ListeningStatsDashboard(
                selection: .constant(.init(range: range, isPreview: preview)),
                summary: summary, hasRecords: false, share: {}, export: {}, clear: {}
            )
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, scheme)
            .environment(\.locale, Locale(identifier: "zh-Hans"))
            let png = try XCTUnwrap(LyricShareCardExporter.opaquePNG(page))
            try savePreview(png, name: "dashboard-\(name)")
            let image = try XCTUnwrap(NSBitmapImageRep(data: png))
            XCTAssertFalse(image.hasAlpha)
            XCTAssertEqual(image.pixelsWide, Int(width) * 2)
            XCTAssertGreaterThan(image.pixelsHigh, preview ? 1400 : 700)
        }
    }

    /// Set LUMILYRIC_STATS_PREVIEW_DIR to a temporary directory for manual 2× visual inspection.
    private func savePreview(_ png: Data, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["LUMILYRIC_STATS_PREVIEW_DIR"] else { return }
        let path = URL(fileURLWithPath: directory).appendingPathComponent("lumilyric-stats-\(name).png")
        try png.write(to: path, options: .atomic)
    }
}
