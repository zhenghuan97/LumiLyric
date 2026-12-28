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
        XCTAssertEqual(StatsText.comparison(today: 600, yesterday: 1320), "较昨日 -12 分钟")
        XCTAssertEqual(StatsText.comparison(today: 600, yesterday: 600), "与昨日持平")
        XCTAssertEqual(StatsText.comparison(today: 605, yesterday: 600), "与昨日持平")
    }

    func testSettingsAndRanges() {
        let tabs = SettingsTab.allCases
        XCTAssertEqual(tabs.firstIndex(of: .listeningStats), tabs.firstIndex(of: .quotes).map { $0 + 1 })
        XCTAssertEqual(SettingsTab(rawValue: "listeningStats")?.title, "听歌统计")
        XCTAssertEqual(StatsRange.allCases.map(\.rawValue), ["近 7 天", "近 30 天", "全部"])
    }

    @MainActor
    func testMenuRouteDismissesControlsAndSelectsStatsInNewAndExistingWindow() throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = temporaryStatsStore()
        let model = LyricsViewModel(
            themeStore: ThemeStore(userDefaults: defaults),
            audioDeviceManager: AudioDeviceManager(backend: SimulatedAudioBackend()),
            statsStore: store
        )
        let settings = SettingsWindowController(viewModel: model, onResetFloatingPosition: {})
        defer {
            model.onOpenSettingsSection = nil
            settings.closeWindow()
            model.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        var dismissed = false
        var routed: NSWindow?
        model.onOpenSettingsSection = { raw in
            XCTAssertTrue(dismissed)
            routed = settings.prepareWindow(sectionRawValue: raw)
        }
        MenuBarController.showListeningStats(for: model) { dismissed = true }
        let first = try XCTUnwrap(routed)
        XCTAssertEqual(first.title, "Melo 设置")
        let host = try XCTUnwrap(first.contentViewController as? NSHostingController<SettingsRootView>)
        XCTAssertTrue(host.rootView.viewModel.statsStore === store)
        XCTAssertEqual(host.rootView.navigationState.selection, .listeningStats)
        XCTAssertTrue(settings.prepareWindow(sectionRawValue: "quotes") === first)
        XCTAssertEqual(host.rootView.navigationState.selection, .quotes)
        dismissed = false
        routed = nil
        MenuBarController.showListeningStats(for: model) { dismissed = true }
        XCTAssertTrue(routed === first)
        XCTAssertEqual(host.rootView.navigationState.selection, .listeningStats)
        XCTAssertFalse(first.isVisible)
    }

    func testSourceLabelsAccountForRoundingAcrossAllSegments() {
        for range in StatsRange.allCases {
            let items = ListeningStatsSummary.demoPreview(range: range, now: now, calendar: calendar).sourceBreakdown
            let values = items.compactMap { Int(StatsText.percentage($0, in: items).dropLast()) }
            XCTAssertEqual(values.reduce(0, +), 100)
        }
        let tiny = SourceBreakdownItem(source: .spotify, seconds: 1, ratio: 0.0001)
        XCTAssertEqual(StatsText.percentage(tiny, in: [tiny]), "<1%")
        let major = SourceBreakdownItem(source: .appleMusic, seconds: 9999, ratio: 0.9999)
        XCTAssertEqual(StatsText.percentage(major, in: [major, tiny]), "99%")
        XCTAssertEqual(StatsText.percentage(tiny, in: [major, tiny]), "<1%")
        let only = SourceBreakdownItem(source: .appleMusic, seconds: 9999, ratio: 1)
        XCTAssertEqual(StatsText.percentage(only, in: [only]), "100%")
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
        XCTAssertEqual((1...4).map(scale.label), ["30 分", "1 小时", "1.5 小时", "2 小时"])
        let longer = ListeningChartScale(peak: 9000)
        XCTAssertEqual((1...4).map(longer.label), ["45 分", "1.5 小时", "2.25 小时", "3 小时"])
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

    func testInvalidChartValuesAndOverflowingDurationsRemainSafe() {
        for value in [Double.nan, .infinity, -.infinity, 1e300] {
            XCTAssertEqual(StatsText.duration(value), "—")
            let scale = ListeningChartScale(peak: value)
            XCTAssertTrue(scale.maximum.isFinite)
            XCTAssertGreaterThan(scale.maximum, 0)
            XCTAssertLessThanOrEqual(scale.maximum, ListeningStatsLimits.dailySeconds)
            XCTAssertTrue((0...1).contains(scale.fraction(value)))
            XCTAssertFalse(scale.label(4).isEmpty)
            XCTAssertEqual(scale.label(.max), "0")
        }
        XCTAssertNil(ListeningChartScale.index(at: .infinity, width: .infinity, count: 7))
    }

    @MainActor
    func testAlertRoutesSuccessfulClearAndWriteFailureWithoutDiscardingRecords() throws {
        let confirmation = ListeningStatsAlert.confirmClear
        XCTAssertEqual(confirmation.title, "清空全部听歌记录？")
        XCTAssertTrue(confirmation.message.contains("无法撤销"))
        let store = temporaryStatsStore(calendar: calendar)
        let track = TrackInfo(id: "id", title: "测试", artist: "歌手", album: "", duration: 80)
        store.recordListening(track: track, source: .spotify, start: now, seconds: 45, now: now)
        let parent = store.storageURL.deletingLastPathComponent()
        try Data("blocked".utf8).write(to: parent)
        let failure = try XCTUnwrap(ListeningStatsAlert.clearRecords(in: store))
        XCTAssertEqual(failure.title, "操作失败")
        XCTAssertEqual(failure.message, store.lastSaveError)
        XCTAssertEqual(store.todaySeconds(now: now), 45)
        try FileManager.default.removeItem(at: parent)
        XCTAssertNil(ListeningStatsAlert.clearRecords(in: store))
        XCTAssertNil(store.lastSaveError)
        XCTAssertTrue(store.days.isEmpty)
    }

    @MainActor
    func testAllTimeDatesAndBothAveragesUseTheCorrectWindows() throws {
        let today = ListeningStatsStore.localDayKey(for: now, calendar: calendar)
        for count in [1, 7, 30, 31, 60, 365] {
            let first = try XCTUnwrap(calendar.date(byAdding: .day, value: 1 - count, to: now))
            let key = ListeningStatsStore.localDayKey(for: first, calendar: calendar)
            var days = [key: DailyListeningRecord(dayKey: key, totalSeconds: 3600)]
            days[today] = DailyListeningRecord(dayKey: today, totalSeconds: 1800, trackPlayCount: 3)
            let summary = ListeningStatsCalculator.summary(
                from: .init(days: days), calendar: calendar, range: .all, now: now
            )
            XCTAssertEqual(summary.dailySeries.count, min(count, 30))
            XCTAssertEqual(summary.rangeDayCount, count)
            XCTAssertEqual(summary.hasEarlierHistory, count > 30)
            XCTAssertEqual(summary.rangeDailyAverageSeconds, (count == 1 ? 1800.0 : 5400.0) / Double(count))
            XCTAssertTrue(StatsText.dates(summary).hasPrefix(key.replacingOccurrences(of: "-", with: ".")))
            let metric = StatsText.average(summary, chart: false)
            let chart = StatsText.average(summary, chart: true)
            if count > 30 {
                XCTAssertTrue(metric.hasPrefix("区间日均 "))
                XCTAssertEqual(chart, "近 30 天日均 1 分钟")
            } else {
                XCTAssertEqual(metric, chart)
                XCTAssertTrue(chart.hasPrefix("日均 "))
            }
            let poster = try XCTUnwrap(ListeningStatsPosterExporter.png(
                summary: summary, period: .range(.all), isPreview: false
            ))
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: poster))
            XCTAssertEqual(bitmap.pixelsWide, 1080)
            XCTAssertEqual(bitmap.pixelsHigh, 1440)
            XCTAssertFalse(bitmap.hasAlpha)
            let page = ListeningStatsDashboard(
                selection: .constant(.init(range: .all)), summary: summary, hasRecords: true,
                share: {}, export: {}, clear: {}
            )
            .frame(width: 480).fixedSize(horizontal: false, vertical: true)
            .background(Color(nsColor: .windowBackgroundColor))
            let png = try XCTUnwrap(LyricShareCardExporter.opaquePNG(page))
            XCTAssertEqual(NSBitmapImageRep(data: png)?.pixelsWide, 960)
            if count == 365 { try savePreview(png, name: "dashboard-all") }
        }
    }

    @MainActor
    func testHoverDetailsKeepChartHeightStableOnListeningAndRestDays() throws {
        let summary = ListeningStatsSummary.demoPreview(now: now, calendar: calendar)
        let days = summary.dailySeries
        XCTAssertEqual(StatsText.playCount(summary.rangeTrackCount), "130 次")
        let last = try XCTUnwrap(days.last)
        XCTAssertEqual(DailyListeningChart(summary: summary).description(last), "12月15日 周二 · 1 小时 24 分 · 6 次")
        let rest = try XCTUnwrap(days.firstIndex { $0.totalSeconds == 0 })
        var images = Set<Data>()
        var heights = Set<Int>()
        for index in [nil, rest, days.count - 1] {
            let chart = DailyListeningChart(summary: summary, selected: index)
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
        XCTAssertTrue(selection.canManageRecords)
        XCTAssertTrue(selection.isEmpty(selection.summary(store: store, now: now)))
        selection.isPreview = true
        XCTAssertFalse(selection.canManageRecords)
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
        XCTAssertEqual(report.previewNotice, "示例数据 · 不会写入真实统计")
        XCTAssertEqual(report.filename(for: .range(.days30)), "Melo 示例-近 30 天听歌报告.png")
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
        XCTAssertNil(real.previewNotice)
        XCTAssertEqual(real.filename(for: .today), "Melo 今日听歌报告.png")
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
        let rendered = try XCTUnwrap(ListeningReportImage(png: png))
        let retained = rendered.image
        XCTAssertTrue(retained === rendered.image)
        XCTAssertEqual(rendered.png, png)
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
