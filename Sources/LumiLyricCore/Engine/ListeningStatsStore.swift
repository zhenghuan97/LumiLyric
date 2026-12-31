import Combine
import Foundation

// MARK: - Persisted Models

/// Generous file limits allow a full day per supported source, including clock changes.
enum ListeningStatsLimits {
    static let hourlySeconds = 3_600.0 * Double(MusicPlayerSource.allCases.count)
    static let dailySeconds = 24 * hourlySeconds

    static func bounded(_ value: Double, maximum: Double = dailySeconds) -> Double {
        value.isFinite ? min(max(0, value), maximum) : 0
    }
}

private extension KeyedDecodingContainer {
    /// Decode as a Double first so even a JSON count like 1e300 is bounded before conversion.
    func boundedCount(_ key: Key, maximum: Double = ListeningStatsLimits.dailySeconds) throws -> Int {
        let value = try decodeIfPresent(Double.self, forKey: key) ?? 0
        return Int(ListeningStatsLimits.bounded(value, maximum: maximum))
    }
}

/// Aggregated listening statistics for a single normalized track inside one day.
public struct TrackListeningStat: Codable, Sendable, Equatable, Identifiable {
    public let trackKey: String
    public let title: String
    public let artist: String
    public let album: String
    public let source: MusicPlayerSource
    public var seconds: Double
    public var playCount: Int

    public var id: String { trackKey }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            trackKey: try container.decode(String.self, forKey: .trackKey),
            title: try container.decode(String.self, forKey: .title),
            artist: try container.decode(String.self, forKey: .artist),
            album: try container.decode(String.self, forKey: .album),
            source: try container.decode(MusicPlayerSource.self, forKey: .source),
            seconds: ListeningStatsLimits.bounded(try container.decodeIfPresent(Double.self, forKey: .seconds) ?? 0),
            playCount: try container.boundedCount(.playCount)
        )
    }

    public init(
        trackKey: String,
        title: String,
        artist: String,
        album: String,
        source: MusicPlayerSource,
        seconds: Double = 0,
        playCount: Int = 0
    ) {
        self.trackKey = trackKey
        self.title = title
        self.artist = artist
        self.album = album
        self.source = source
        self.seconds = max(0, seconds)
        self.playCount = max(0, playCount)
    }

    /// Normalized, source-aware key used to deduplicate the same song across samples.
    /// Album is intentionally excluded so metadata quirks (Deluxe / Single) do not split one song.
    public static func canonicalKey(
        title: String,
        artist: String,
        source: MusicPlayerSource
    ) -> String {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(source.rawValue)|\(normalizedArtist)|\(normalizedTitle)"
    }
}

/// One local calendar day (`yyyy-MM-dd`) of listening statistics.
public struct DailyListeningRecord: Codable, Sendable, Equatable, Identifiable {
    public let dayKey: String
    public var totalSeconds: Double
    public var trackPlayCount: Int
    public var secondsBySource: [String: Double]
    public var secondsByHour: [Int: Double]
    public var topTracks: [String: TrackListeningStat]
    public var topArtists: [String: Double]

    public var id: String { dayKey }

    public init(
        dayKey: String,
        totalSeconds: Double = 0,
        trackPlayCount: Int = 0,
        secondsBySource: [String: Double] = [:],
        secondsByHour: [Int: Double] = [:],
        topTracks: [String: TrackListeningStat] = [:],
        topArtists: [String: Double] = [:]
    ) {
        self.dayKey = dayKey
        self.totalSeconds = max(0, totalSeconds)
        self.trackPlayCount = max(0, trackPlayCount)
        self.secondsBySource = secondsBySource
        self.secondsByHour = secondsByHour
        self.topTracks = topTracks
        self.topArtists = topArtists
    }

    private enum CodingKeys: String, CodingKey {
        case dayKey, totalSeconds, trackPlayCount, secondsBySource, secondsByHour, topTracks, topArtists
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.dayKey = try container.decode(String.self, forKey: .dayKey)
        self.totalSeconds = ListeningStatsLimits.bounded(try container.decodeIfPresent(Double.self, forKey: .totalSeconds) ?? 0)
        self.trackPlayCount = try container.boundedCount(.trackPlayCount)
        let sources = try container.decodeIfPresent([String: Double].self, forKey: .secondsBySource) ?? [:]
        self.secondsBySource = sources.mapValues { ListeningStatsLimits.bounded($0) }
        let hours = try container.decodeIfPresent([Int: Double].self, forKey: .secondsByHour) ?? [:]
        self.secondsByHour = hours.filter { (0...23).contains($0.key) }.mapValues {
            ListeningStatsLimits.bounded($0, maximum: ListeningStatsLimits.hourlySeconds)
        }
        self.topTracks = try container.decodeIfPresent([String: TrackListeningStat].self, forKey: .topTracks) ?? [:]
        let artists = try container.decodeIfPresent([String: Double].self, forKey: .topArtists) ?? [:]
        self.topArtists = artists.mapValues { ListeningStatsLimits.bounded($0) }
    }
}

/// On-disk document for the local listening statistics database.
public struct ListeningStatsDocument: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var days: [String: DailyListeningRecord]

    public init(
        schemaVersion: Int = ListeningStatsDocument.currentSchemaVersion,
        days: [String: DailyListeningRecord] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.days = days
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, days
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = max(Self.currentSchemaVersion, try container.boundedCount(.schemaVersion, maximum: 65_535))
        self.days = try container.decodeIfPresent([String: DailyListeningRecord].self, forKey: .days) ?? [:]
    }
}

// MARK: - Query / Presentation Models

public enum StatsRange: String, CaseIterable, Sendable {
    case week7 = "近 7 天"
    case days30 = "近 30 天"
    case all = "全部"

    /// Number of calendar days represented by the rolling ranges (`nil` means entire history).
    public var rollingDayCount: Int? {
        switch self {
        case .week7: return 7
        case .days30: return 30
        case .all: return nil
        }
    }
}

public struct DailyBarPoint: Sendable, Equatable, Identifiable, Decodable {
    public let dayKey: String
    public let date: Date
    public let weekdayLabel: String
    public let shortDateLabel: String
    public let totalSeconds: Double
    public let trackPlayCount: Int
    public let secondsBySource: [String: Double]

    public var id: String { dayKey }

    public init(
        dayKey: String,
        date: Date,
        weekdayLabel: String,
        shortDateLabel: String,
        totalSeconds: Double,
        trackPlayCount: Int,
        secondsBySource: [String: Double]
    ) {
        self.dayKey = dayKey
        self.date = date
        self.weekdayLabel = weekdayLabel
        self.shortDateLabel = shortDateLabel
        self.totalSeconds = max(0, totalSeconds)
        self.trackPlayCount = max(0, trackPlayCount)
        self.secondsBySource = secondsBySource
    }
}

public struct SourceBreakdownItem: Sendable, Equatable, Identifiable {
    public let source: MusicPlayerSource
    public let seconds: Double
    public let ratio: Double

    public var id: String { source.rawValue }

    public init(source: MusicPlayerSource, seconds: Double, ratio: Double) {
        self.source = source
        self.seconds = max(0, seconds)
        self.ratio = ListeningStatsLimits.bounded(ratio, maximum: 1)
    }
}

public struct ArtistStatItem: Sendable, Equatable, Identifiable {
    public let artist: String
    public let seconds: Double
    public let ratio: Double

    public var id: String { artist }

    public init(artist: String, seconds: Double, ratio: Double) {
        self.artist = artist
        self.seconds = max(0, seconds)
        self.ratio = min(max(ratio, 0), 1)
    }
}

/// Read-only dashboard snapshot produced by `ListeningStatsStore.summary(for:now:)`.
public struct ListeningStatsSummary: Sendable, Equatable {
    /// A day qualifies as a listening "check-in" day once it reaches this many seconds.
    public static let qualifyingDayThresholdSeconds: Double = 60

    public let todaySeconds: Double
    public let yesterdaySeconds: Double
    public let todayTrackCount: Int
    public let rangeTotalSeconds: Double
    public let rangeDailyAverageSeconds: Double
    public let rangeTrackCount: Int
    public let currentStreakDays: Int
    public let longestStreakDays: Int
    public let rangeStartDayKey: String?
    public let rangeDayCount: Int
    /// Only the latest 30 calendar days are materialized, even for all-time reports.
    public let dailySeries: [DailyBarPoint]
    public var hasEarlierHistory: Bool { rangeDayCount > dailySeries.count }
    public let sourceBreakdown: [SourceBreakdownItem]
    public let hourlyDistribution: [Double]
    public let peakHourRangeLabel: String
    public let topArtists: [ArtistStatItem]
    public let topTracks: [TrackListeningStat]

    public init(
        todaySeconds: Double = 0,
        yesterdaySeconds: Double = 0,
        todayTrackCount: Int = 0,
        rangeTotalSeconds: Double = 0,
        rangeDailyAverageSeconds: Double = 0,
        rangeTrackCount: Int = 0,
        currentStreakDays: Int = 0,
        longestStreakDays: Int = 0,
        rangeStartDayKey: String? = nil,
        rangeDayCount: Int? = nil,
        dailySeries: [DailyBarPoint] = [],
        sourceBreakdown: [SourceBreakdownItem] = [],
        hourlyDistribution: [Double] = Array(repeating: 0, count: 24),
        peakHourRangeLabel: String = "暂无听歌记录",
        topArtists: [ArtistStatItem] = [],
        topTracks: [TrackListeningStat] = []
    ) {
        self.todaySeconds = max(0, todaySeconds)
        self.yesterdaySeconds = max(0, yesterdaySeconds)
        self.todayTrackCount = max(0, todayTrackCount)
        self.rangeTotalSeconds = max(0, rangeTotalSeconds)
        self.rangeDailyAverageSeconds = max(0, rangeDailyAverageSeconds)
        self.rangeTrackCount = max(0, rangeTrackCount)
        self.currentStreakDays = max(0, currentStreakDays)
        self.longestStreakDays = max(0, longestStreakDays)
        self.rangeStartDayKey = rangeStartDayKey ?? dailySeries.first?.dayKey
        self.rangeDayCount = rangeDayCount ?? dailySeries.count
        self.dailySeries = dailySeries
        self.sourceBreakdown = sourceBreakdown
        self.hourlyDistribution = hourlyDistribution
        self.peakHourRangeLabel = peakHourRangeLabel
        self.topArtists = topArtists
        self.topTracks = topTracks
    }
}

// MARK: - Pure Aggregation Engine

/// Reports can also focus on today while retaining the full history for streaks.
enum ListeningStatsPeriod: Hashable, Sendable {
    case today
    case range(StatsRange)

    var title: String {
        switch self {
        case .today: "今日"
        case .range(let range): range.rawValue
        }
    }
}

enum ListeningStatsCalculator {
    static func dayKey(for date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return formattedDayKey(
            year: components.year ?? 1970,
            month: components.month ?? 1,
            day: components.day ?? 1
        )
    }

    static func formattedDayKey(year: Int, month: Int, day: Int) -> String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    static func date(fromDayKey key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-")
        guard key.utf8.count == 10, parts.count == 3,
              let year = Int(parts[0]), (1...9999).contains(year),
              let month = Int(parts[1]), (1...13).contains(month),
              let day = Int(parts[2]), (1...31).contains(day) else { return nil }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.timeZone = calendar.timeZone
        guard let date = calendar.date(from: components), dayKey(for: date, calendar: calendar) == key else { return nil }
        return calendar.startOfDay(for: date)
    }

    static func summary(
        from document: ListeningStatsDocument,
        calendar: Calendar,
        range: StatsRange,
        now: Date
    ) -> ListeningStatsSummary {
        summary(from: document, calendar: calendar, period: .range(range), now: now)
    }

    static func summary(
        from document: ListeningStatsDocument,
        calendar: Calendar,
        period: ListeningStatsPeriod,
        now: Date
    ) -> ListeningStatsSummary {
        let today = calendar.startOfDay(for: now)
        let todayKey = dayKey(for: today, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let yesterdayKey = dayKey(for: yesterday, calendar: calendar)

        let todayRecord = document.days[todayKey]
        let yesterdayRecord = document.days[yesterdayKey]
        let todaySeconds = max(0, todayRecord?.totalSeconds ?? 0)
        let yesterdaySeconds = max(0, yesterdayRecord?.totalSeconds ?? 0)
        let todayTrackCount = max(0, todayRecord?.trackPlayCount ?? 0)

        let rollingStart: Date?
        switch period {
        case .today:
            rollingStart = today
        case .range(let range):
            rollingStart = range.rollingDayCount.flatMap { calendar.date(byAdding: .day, value: 1 - $0, to: today) }
        }

        var rangeStart = rollingStart
        var rangeTotalSeconds: Double = 0
        var rangeTrackCount = 0
        var sourceTotals: [String: Double] = [:]
        var hourly = [Double](repeating: 0, count: 24)
        var artistTotals: [String: Double] = [:]
        var trackTotals: [String: TrackListeningStat] = [:]
        var qualifyingDates: [Date] = []

        // Visit only recorded days. Gaps count towards the average, but never allocate
        // per-day objects outside the visible window, even for a very old first record.
        for (key, record) in document.days {
            guard let date = date(fromDayKey: key, calendar: calendar), date <= today else { continue }
            if record.totalSeconds >= ListeningStatsSummary.qualifyingDayThresholdSeconds {
                qualifyingDates.append(date)
            }
            if let rollingStart, date < rollingStart { continue }
            rangeStart = min(date, rangeStart ?? date)
            rangeTotalSeconds += max(0, record.totalSeconds)
            rangeTrackCount += max(0, record.trackPlayCount)
            for (source, seconds) in record.secondsBySource {
                sourceTotals[source, default: 0] += max(0, seconds)
            }
            for (hour, seconds) in record.secondsByHour where hourly.indices.contains(hour) {
                hourly[hour] += max(0, seconds)
            }
            for (artist, seconds) in record.topArtists where !artist.isEmpty {
                artistTotals[artist, default: 0] += max(0, seconds)
            }
            for (key, stat) in record.topTracks {
                if var existing = trackTotals[key] {
                    existing.seconds += max(0, stat.seconds)
                    existing.playCount += max(0, stat.playCount)
                    trackTotals[key] = existing
                } else {
                    trackTotals[key] = stat
                }
            }
        }

        let rangeDayCount = rangeStart.map {
            1 + (calendar.dateComponents([.day], from: $0, to: today).day ?? 0)
        } ?? 0
        let rangeDailyAverageSeconds = rangeTotalSeconds / Double(max(1, rangeDayCount))
        let window = min(30, rangeDayCount)
        let series: [DailyBarPoint] = (0..<window).compactMap { index in
            guard let date = calendar.date(byAdding: .day, value: index + 1 - window, to: today) else { return nil }
            let key = dayKey(for: date, calendar: calendar)
            let record = document.days[key]
            return DailyBarPoint(
                dayKey: key,
                date: date,
                weekdayLabel: weekdayLabel(for: date, calendar: calendar),
                shortDateLabel: shortDateLabel(for: date, calendar: calendar),
                totalSeconds: record?.totalSeconds ?? 0,
                trackPlayCount: record?.trackPlayCount ?? 0,
                secondsBySource: record?.secondsBySource ?? [:]
            )
        }

        // A damaged file can claim more player time than the day total.
        let sourceSeconds = max(rangeTotalSeconds, sourceTotals.values.reduce(0, +))
        let sourceOrder = Dictionary(
            uniqueKeysWithValues: MusicPlayerSource.allCases.enumerated().map { ($1, $0) }
        )
        let breakdown = MusicPlayerSource.allCases.compactMap { source -> SourceBreakdownItem? in
            let seconds = sourceTotals[source.rawValue] ?? 0
            guard seconds > 0 else { return nil }
            return SourceBreakdownItem(
                source: source,
                seconds: seconds,
                ratio: sourceSeconds > 0 ? seconds / sourceSeconds : 0
            )
        }.sorted { lhs, rhs in
            if lhs.seconds != rhs.seconds { return lhs.seconds > rhs.seconds }
            return (sourceOrder[lhs.source] ?? 0) < (sourceOrder[rhs.source] ?? 0)
        }

        let peakHourLabel: String
        if let peakHour = peakHourIndex(in: hourly), hourly[peakHour] > 0 {
            peakHourLabel = peakHourRangeLabel(for: peakHour)
        } else {
            peakHourLabel = "暂无听歌记录"
        }

        let topArtistItems: [ArtistStatItem] = artistTotals
            .filter { $0.value > 0 }
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(8)
            .map { item in
                ArtistStatItem(
                    artist: item.key,
                    seconds: item.value,
                    ratio: rangeTotalSeconds > 0 ? item.value / rangeTotalSeconds : 0
                )
            }

        let topTrackItems: [TrackListeningStat] = trackTotals.values
            .filter { $0.seconds > 0 || $0.playCount > 0 }
            .sorted { lhs, rhs in
                if lhs.seconds != rhs.seconds { return lhs.seconds > rhs.seconds }
                if lhs.playCount != rhs.playCount { return lhs.playCount > rhs.playCount }
                if lhs.title != rhs.title { return lhs.title < rhs.title }
                return lhs.trackKey < rhs.trackKey
            }
            .prefix(8)
            .map { $0 }

        let (currentStreak, longestStreak) = streaks(
            qualifyingDates: qualifyingDates.sorted(), calendar: calendar, yesterday: yesterday
        )

        return ListeningStatsSummary(
            todaySeconds: todaySeconds,
            yesterdaySeconds: yesterdaySeconds,
            todayTrackCount: todayTrackCount,
            rangeTotalSeconds: rangeTotalSeconds,
            rangeDailyAverageSeconds: rangeDailyAverageSeconds,
            rangeTrackCount: rangeTrackCount,
            currentStreakDays: currentStreak,
            longestStreakDays: longestStreak,
            rangeStartDayKey: rangeStart.map { dayKey(for: $0, calendar: calendar) },
            rangeDayCount: rangeDayCount,
            dailySeries: series,
            sourceBreakdown: breakdown,
            hourlyDistribution: hourly,
            peakHourRangeLabel: peakHourLabel,
            topArtists: topArtistItems,
            topTracks: topTrackItems
        )
    }

    private static func streaks(
        qualifyingDates: [Date],
        calendar: Calendar,
        yesterday: Date
    ) -> (current: Int, longest: Int) {
        var longest = 0
        var run = 0
        var previous: Date?
        for date in qualifyingDates {
            if let previous, calendar.dateComponents([.day], from: previous, to: date).day == 1 {
                run += 1
            } else {
                run = 1
            }
            longest = max(longest, run)
            previous = date
        }
        // Today's streak is still active when only yesterday has qualified so far.
        return (previous.map { $0 >= yesterday } == true ? run : 0, longest)
    }

    static func peakHourIndex(in hourly: [Double]) -> Int? {
        guard hourly.count == 24 else { return nil }
        var peak = 0
        for hour in 1..<24 where hourly[hour] > hourly[peak] {
            peak = hour
        }
        return peak
    }

    static func peakHourRangeLabel(for hour: Int) -> String {
        switch hour {
        case 22, 23, 0, 1:
            return "深夜聆听（22:00–02:00）"
        case 2...5:
            return "凌晨私语（02:00–06:00）"
        case 6...8:
            return "清晨唤醒（06:00–09:00）"
        case 9...11:
            return "上午律动（09:00–12:00）"
        case 12...13:
            return "午间小憩（12:00–14:00）"
        case 14...17:
            return "午后专注（14:00–18:00）"
        case 18...19:
            return "傍晚漫步（18:00–20:00）"
        case 20...21:
            return "夜晚沉醉（20:00–22:00）"
        default:
            return "暂无听歌记录"
        }
    }

    static func weekdayLabel(for date: Date, calendar: Calendar) -> String {
        let labels = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let weekday = calendar.component(.weekday, from: date)
        let index = min(max(weekday - 1, 0), labels.count - 1)
        return labels[index]
    }

    static func shortDateLabel(for date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.month, .day], from: date)
        return "\(components.month ?? 1)/\(components.day ?? 1)"
    }
}

// MARK: - Demo Preview Data

public extension ListeningStatsSummary {
    /// Deterministic 30-day fictional preview for the iteration-2 dashboard.
    /// Built purely in memory: this never touches the real statistics file.
    static func demoPreview(
        range: StatsRange = .days30, now: Date = Date(), calendar: Calendar = .current
    ) -> ListeningStatsSummary {
        let document = ListeningStatsCalculator.demoDocument(now: now, calendar: calendar)
        return ListeningStatsCalculator.summary(
            from: document,
            calendar: calendar,
            range: range,
            now: now
        )
    }
}

extension ListeningStatsCalculator {
    private struct DemoCatalogEntry {
        let title: String
        let artist: String
        let album: String
        let source: MusicPlayerSource
    }

    private static let demoCatalog: [DemoCatalogEntry] = [
        DemoCatalogEntry(title: "星海流光", artist: "Melo Studio", album: "Starlit Sessions", source: .appleMusic),
        DemoCatalogEntry(title: "午夜航站楼", artist: "林间信使", album: "夜航", source: .neteaseMusic),
        DemoCatalogEntry(title: "霓虹雨巷", artist: "北岛信号", album: "霓虹雨巷", source: .spotify),
        DemoCatalogEntry(title: "纸飞机的夏天", artist: "晴天邮局", album: "夏日来信", source: .neteaseMusic),
        DemoCatalogEntry(title: "橙子汽水", artist: "晴天邮局", album: "夏日来信", source: .spotify),
        DemoCatalogEntry(title: "银河慢车", artist: "Melo Studio", album: "星海拾光", source: .appleMusic),
        DemoCatalogEntry(title: "雨后电台", artist: "林间信使", album: "夜航", source: .spotify),
        DemoCatalogEntry(title: "月光便利店", artist: "北岛信号", album: "霓虹雨巷", source: .appleMusic),
        DemoCatalogEntry(title: "云上漫步", artist: "薄荷星球", album: "漂浮日记", source: .neteaseMusic),
        DemoCatalogEntry(title: "晚风告白", artist: "薄荷星球", album: "漂浮日记", source: .spotify)
    ]

    static func demoDocument(now: Date, calendar: Calendar) -> ListeningStatsDocument {
        let today = calendar.startOfDay(for: now)
        // Vary the fictional daily routine, including rest days and a longer weekend.
        let dailyMinutes = [
            38, 71, 46, 95, 0, 57, 88, 114, 67, 54,
            81, 0, 0, 75, 42, 66, 93, 51, 39, 0,
            64, 82, 55, 78, 42, 96, 70, 116, 66, 84
        ]
        let hourWeights: [(hour: Int, weight: Double)] = [
            (8, 0.10), (9, 0.14), (12, 0.06), (14, 0.16),
            (15, 0.12), (19, 0.08), (21, 0.14), (22, 0.20)
        ]
        let trackWeights = [0.28, 0.22, 0.18, 0.14, 0.10, 0.08]

        var days: [String: DailyListeningRecord] = [:]
        for (dayIndex, minutes) in dailyMinutes.enumerated() where minutes > 0 {
            let offset = dayIndex - (dailyMinutes.count - 1)
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            let key = dayKey(for: date, calendar: calendar)

            let total = Double(minutes * 60)
            let spotifyWeight = 0.42 + Double(dayIndex % 5) * 0.03
            let appleWeight = 0.33 - Double(dayIndex % 3) * 0.02
            let neteaseWeight = max(0.05, 1.0 - spotifyWeight - appleWeight)
            let sourceWeightSum = spotifyWeight + appleWeight + neteaseWeight
            let spotifySeconds = (total * spotifyWeight / sourceWeightSum).rounded()
            let appleSeconds = (total * appleWeight / sourceWeightSum).rounded()
            let neteaseSeconds = max(0, total - spotifySeconds - appleSeconds)
            let secondsBySource: [String: Double] = [
                MusicPlayerSource.spotify.rawValue: spotifySeconds,
                MusicPlayerSource.appleMusic.rawValue: appleSeconds,
                MusicPlayerSource.neteaseMusic.rawValue: neteaseSeconds
            ]

            var hourly: [Int: Double] = [:]
            var allocated: Double = 0
            for (index, entry) in hourWeights.enumerated() {
                let isLast = index == hourWeights.count - 1
                let seconds = isLast
                    ? max(0, total - allocated)
                    : (total * entry.weight).rounded()
                if !isLast { allocated += seconds }
                hourly[entry.hour, default: 0] += seconds
            }

            let otherCount = 3 + dayIndex % 3
            var chosen: [DemoCatalogEntry] = [demoCatalog[0]]
            for step in 0..<otherCount {
                let catalogIndex = 1 + (dayIndex + step) % (demoCatalog.count - 1)
                chosen.append(demoCatalog[catalogIndex])
            }
            let weightCount = min(chosen.count, trackWeights.count)
            let selectedWeights = Array(trackWeights.prefix(weightCount))
            let weightSum = selectedWeights.reduce(0, +)

            var topTracks: [String: TrackListeningStat] = [:]
            var topArtists: [String: Double] = [:]
            var secondsAllocated: Double = 0
            for index in 0..<weightCount {
                let info = chosen[index]
                let isLast = index == weightCount - 1
                let seconds = isLast
                    ? max(0, total - secondsAllocated)
                    : (total * selectedWeights[index] / weightSum).rounded()
                if !isLast { secondsAllocated += seconds }
                let trackKey = TrackListeningStat.canonicalKey(
                    title: info.title,
                    artist: info.artist,
                    source: info.source
                )
                topTracks[trackKey] = TrackListeningStat(
                    trackKey: trackKey,
                    title: info.title,
                    artist: info.artist,
                    album: info.album,
                    source: info.source,
                    seconds: seconds,
                    playCount: 1
                )
                topArtists[info.artist, default: 0] += seconds
            }

            days[key] = DailyListeningRecord(
                dayKey: key,
                totalSeconds: total,
                trackPlayCount: weightCount,
                secondsBySource: secondsBySource,
                secondsByHour: hourly,
                topTracks: topTracks,
                topArtists: topArtists
            )
        }
        return ListeningStatsDocument(days: days)
    }
}

// MARK: - Local Store

@MainActor
public final class ListeningStatsStore: ObservableObject {
    nonisolated public static let defaultFileName = "listening-stats.json"
    nonisolated public static let persistenceInterval: TimeInterval = 60
    nonisolated public static let dailyTopLimit = 30

    nonisolated public static var defaultStorageURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("LumiLyric", isDirectory: true)
            .appendingPathComponent(defaultFileName)
    }

    nonisolated public static func localDayKey(for date: Date, calendar: Calendar = .current) -> String {
        ListeningStatsCalculator.dayKey(for: date, calendar: calendar)
    }

    @Published public private(set) var document: ListeningStatsDocument
    /// Monotonic revision bumped on every in-memory mutation, for lightweight UI subscription.
    @Published public private(set) var revision: Int = 0
    /// Non-nil when the previous file on disk could not be decoded and was safely backed up.
    @Published public private(set) var loadWarning: String?
    @Published public private(set) var lastSaveError: String?

    public private(set) var corruptedBackupURL: URL?

    public let storageURL: URL
    public let calendar: Calendar

    private var isDirty = false
    private var lastPersistenceTimestamp: Date?
    /// Invalidates playback anchors only after an explicit clear succeeds on disk.
    private(set) var clearGeneration = 0
    var onPlay: ((ListeningPlay, _ finished: Bool) -> Void)?
    var onClear: (() -> Void)?

    public init(storageURL: URL? = nil, calendar: Calendar = .current) {
        self.storageURL = storageURL ?? Self.defaultStorageURL
        self.calendar = calendar
        self.document = ListeningStatsDocument()
        loadFromDisk()
    }

    // MARK: Read API

    public var days: [String: DailyListeningRecord] { document.days }
    public var hasPendingChanges: Bool { isDirty }

    public func record(for dayKey: String) -> DailyListeningRecord? {
        document.days[dayKey]
    }

    public func todaySeconds(now: Date = Date()) -> Double {
        let key = Self.localDayKey(for: now, calendar: calendar)
        return max(0, document.days[key]?.totalSeconds ?? 0)
    }

    public func summary(for range: StatsRange, now: Date = Date()) -> ListeningStatsSummary {
        ListeningStatsCalculator.summary(
            from: document,
            calendar: calendar,
            range: range,
            now: now
        )
    }

    // MARK: Mutation API (used by `ListeningSessionTracker`)

    /// Establishes the 60-second persistence clock without writing to disk.
    func markPlaybackActivity(at now: Date) {
        ensurePersistenceBaseline(now)
    }

    /// Adds `seconds` of effective playback that started at `start`, splitting precisely across
    /// local hour and midnight boundaries. Memory is always updated immediately; disk writes are
    /// throttled to at most once per `persistenceInterval` unless a flush trigger occurs.
    public func recordListening(
        track: TrackInfo,
        source: MusicPlayerSource,
        start: Date,
        seconds: Double,
        now: Date
    ) {
        guard seconds.isFinite, seconds > 0 else { return }
        let end = start.addingTimeInterval(seconds)
        guard end > start else { return }

        ensurePersistenceBaseline(start)

        var cursor = start
        var safety = 0
        while cursor < end && safety < 512 {
            safety += 1
            let hourInterval = calendar.dateInterval(of: .hour, for: cursor)
            var nextBoundary = hourInterval?.end ?? end
            if nextBoundary <= cursor {
                nextBoundary = min(end, cursor.addingTimeInterval(1))
            }
            let segmentEnd = min(end, nextBoundary)
            let segment = segmentEnd.timeIntervalSince(cursor)
            if segment <= 0 {
                cursor = segmentEnd > cursor ? segmentEnd : end
                continue
            }
            let components = calendar.dateComponents([.year, .month, .day, .hour], from: cursor)
            let key = ListeningStatsCalculator.formattedDayKey(
                year: components.year ?? 1970,
                month: components.month ?? 1,
                day: components.day ?? 1
            )
            let hour = min(max(components.hour ?? 0, 0), 23)
            applySegment(dayKey: key, hour: hour, track: track, source: source, seconds: segment)
            cursor = segmentEnd
        }

        isDirty = true
        revision &+= 1
        persistIfDue(now: now)
    }

    public func recordTrackPlay(track: TrackInfo, source: MusicPlayerSource, now: Date) {
        ensurePersistenceBaseline(now)
        let key = Self.localDayKey(for: now, calendar: calendar)
        var record = document.days[key] ?? DailyListeningRecord(dayKey: key)
        record.trackPlayCount += 1
        let trackKey = TrackListeningStat.canonicalKey(title: track.title, artist: track.artist, source: source)
        if var stat = record.topTracks[trackKey] {
            stat.playCount += 1
            record.topTracks[trackKey] = stat
        } else {
            record.topTracks[trackKey] = TrackListeningStat(
                trackKey: trackKey,
                title: track.title,
                artist: track.artist,
                album: track.album,
                source: source,
                seconds: 0,
                playCount: 1
            )
        }
        document.days[key] = record
        isDirty = true
        revision &+= 1
        persistIfDue(now: now)
    }

    private func applySegment(
        dayKey: String,
        hour: Int,
        track: TrackInfo,
        source: MusicPlayerSource,
        seconds: Double
    ) {
        var record = document.days[dayKey] ?? DailyListeningRecord(dayKey: dayKey)
        record.totalSeconds += seconds
        record.secondsBySource[source.rawValue, default: 0] += seconds
        record.secondsByHour[hour, default: 0] += seconds

        let trackKey = TrackListeningStat.canonicalKey(
            title: track.title,
            artist: track.artist,
            source: source
        )
        if var stat = record.topTracks[trackKey] {
            stat.seconds += seconds
            record.topTracks[trackKey] = stat
        } else {
            record.topTracks[trackKey] = TrackListeningStat(
                trackKey: trackKey,
                title: track.title,
                artist: track.artist,
                album: track.album,
                source: source,
                seconds: seconds,
                playCount: 0
            )
        }

        let artistKey = Self.normalizedArtist(track.artist)
        record.topArtists[artistKey, default: 0] += seconds
        document.days[dayKey] = record
    }

    private static func normalizedArtist(_ artist: String) -> String {
        let trimmed = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未知歌手" : trimmed
    }

    // MARK: Persistence

    /// Persists dirty state immediately. Returns `true` when nothing needed writing or the write succeeded.
    @discardableResult
    public func flush(now: Date = Date()) -> Bool {
        guard isDirty else { return true }
        return writeToDisk(now: now)
    }

    /// Clears memory and disk. If the disk write fails, memory is left untouched and `false` is returned.
    public func clearAll() -> Bool {
        let empty = ListeningStatsDocument()
        guard let data = encodeDocument(empty, pretty: false) else {
            lastSaveError = "听歌统计编码失败，请稍后重试"
            return false
        }
        do {
            let directory = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: storageURL, options: .atomic)
            document = empty
            clearGeneration &+= 1
            onClear?()
            isDirty = false
            lastPersistenceTimestamp = Date()
            lastSaveError = nil
            revision &+= 1
            return true
        } catch {
            lastSaveError = "听歌统计清空失败，请检查磁盘空间和写入权限"
            return false
        }
    }

    /// Pretty-printed JSON suitable for user backup/export. Per-day Top lists are pruned to 30 entries.
    public func exportJSONData() -> Data? {
        encodeDocument(prunedDocumentForDisk(), pretty: true)
    }

    private func ensurePersistenceBaseline(_ date: Date) {
        if lastPersistenceTimestamp == nil {
            lastPersistenceTimestamp = date
        }
    }

    private func persistIfDue(now: Date) {
        guard isDirty else { return }
        ensurePersistenceBaseline(now)
        guard let last = lastPersistenceTimestamp,
              now.timeIntervalSince(last) >= Self.persistenceInterval else { return }
        writeToDisk(now: now)
    }

    @discardableResult
    private func writeToDisk(now: Date) -> Bool {
        let payload = prunedDocumentForDisk()
        guard let data = encodeDocument(payload, pretty: false) else {
            lastPersistenceTimestamp = now
            lastSaveError = "听歌统计编码失败，请稍后重试"
            return false
        }
        do {
            let directory = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: storageURL, options: .atomic)
            isDirty = false
            lastPersistenceTimestamp = now
            lastSaveError = nil
            return true
        } catch {
            // Throttle retries to the next persistence window rather than hammering the disk.
            lastPersistenceTimestamp = now
            lastSaveError = "听歌统计保存失败，请检查磁盘空间和写入权限"
            return false
        }
    }

    private func encodeDocument(_ document: ListeningStatsDocument, pretty: Bool) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return try? encoder.encode(document)
    }

    private func prunedDocumentForDisk() -> ListeningStatsDocument {
        var pruned = document
        for (key, var record) in pruned.days {
            if record.topTracks.count > Self.dailyTopLimit {
                let sorted = record.topTracks.values.sorted { lhs, rhs in
                    if lhs.seconds != rhs.seconds { return lhs.seconds > rhs.seconds }
                    if lhs.playCount != rhs.playCount { return lhs.playCount > rhs.playCount }
                    return lhs.trackKey < rhs.trackKey
                }
                let kept = sorted.prefix(Self.dailyTopLimit)
                record.topTracks = Dictionary(uniqueKeysWithValues: kept.map { ($0.trackKey, $0) })
            }
            if record.topArtists.count > Self.dailyTopLimit {
                let sorted = record.topArtists.sorted { lhs, rhs in
                    if lhs.value != rhs.value { return lhs.value > rhs.value }
                    return lhs.key < rhs.key
                }
                record.topArtists = Dictionary(
                    uniqueKeysWithValues: sorted.prefix(Self.dailyTopLimit).map { ($0.key, $0.value) }
                )
            }
            pruned.days[key] = record
        }
        return pruned
    }

    private func loadFromDisk() {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: storageURL.path) else { return }
        do {
            let data = try Data(contentsOf: storageURL)
            guard !data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            let decoded = try JSONDecoder().decode(ListeningStatsDocument.self, from: data)
            document = decoded
        } catch {
            // Never crash and never silently overwrite a corrupt file: reset memory to an empty
            // document and keep a copy of the unreadable payload next to the original file.
            document = ListeningStatsDocument()
            let backupURL = corruptBackupURL()
            do {
                let directory = backupURL.deletingLastPathComponent()
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                if fileManager.fileExists(atPath: backupURL.path) {
                    try fileManager.removeItem(at: backupURL)
                }
                try fileManager.copyItem(at: storageURL, to: backupURL)
                corruptedBackupURL = backupURL
                loadWarning = "听歌统计文件已损坏，已备份原文件并重置为空统计。"
            } catch {
                corruptedBackupURL = nil
                loadWarning = "听歌统计文件已损坏且备份失败，已重置为空统计。"
            }
        }
    }

    private func corruptBackupURL() -> URL {
        let ext = storageURL.pathExtension.isEmpty ? "json" : storageURL.pathExtension
        return storageURL
            .deletingPathExtension()
            .appendingPathExtension("corrupt")
            .appendingPathExtension(ext)
    }
}
