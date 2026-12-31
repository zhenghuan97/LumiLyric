import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum StatsText {
    /// Keep the digits prominent while fitting long totals into a narrow metric card.
    static func metric(_ value: String, numberSize: CGFloat, unitSize: CGFloat) -> AttributedString {
        var label = AttributedString()
        for word in value.split(separator: " ") {
            if !label.characters.isEmpty {
                var space = AttributedString(" ")
                space.font = .system(size: unitSize)
                label.append(space)
            }
            var part = AttributedString(word)
            part.font = word.first?.isLetter == true
                ? .system(size: unitSize, weight: .semibold)
                : .system(size: numberSize, weight: .bold, design: .rounded).monospacedDigit()
            label.append(part)
        }
        return label
    }

    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "—" }
        guard seconds > 0 else { return "0 分钟" }
        guard seconds >= 60 else { return "< 1 分钟" }
        guard let minutes = Int(exactly: (seconds / 60).rounded(.down)) else { return "—" }
        guard minutes >= 60 else { return "\(minutes) 分钟" }
        let hours = "\(minutes / 60) 小时"
        return minutes % 60 == 0 ? hours : "\(hours) \(minutes % 60) 分"
    }

    static func comparison(today: Double, yesterday: Double) -> String {
        let delta = today - yesterday
        guard abs(delta) >= 60 else { return "与昨日持平" }
        return "较昨日 " + (delta > 0 ? "+" : "-") + duration(abs(delta))
    }

    static func playCount(_ count: Int) -> String { "\(count) 次" }

    static func average(_ summary: ListeningStatsSummary, chart: Bool) -> String {
        if summary.hasEarlierHistory && chart {
            let total = summary.dailySeries.reduce(0) { $0 + $1.totalSeconds }
            return "近 30 天日均 " + duration(total / Double(max(1, summary.dailySeries.count)))
        }
        return (summary.hasEarlierHistory ? "区间日均 " : "日均 ") + duration(summary.rangeDailyAverageSeconds)
    }

    /// Give leftover percentage points to the largest fractional remainders.
    static func percentage(_ item: SourceBreakdownItem, in items: [SourceBreakdownItem]) -> String {
        func remainder(_ source: SourceBreakdownItem) -> Double {
            (source.ratio * 100).truncatingRemainder(dividingBy: 1)
        }
        let extras = Int(items.map(remainder).reduce(0, +).rounded())
        let roundedUp = items.sorted { remainder($0) > remainder($1) }.prefix(extras)
        let percent = Int(item.ratio * 100) + (roundedUp.contains(item) ? 1 : 0)
        if percent == 100 && items.contains(where: { $0.id != item.id && $0.ratio > 0 }) { return "99%" }
        return percent == 0 && item.ratio > 0 ? "<1%" : "\(percent)%"
    }

    static func dates(_ summary: ListeningStatsSummary) -> String {
        guard let first = summary.rangeStartDayKey, let last = summary.dailySeries.last?.dayKey else { return "" }
        let range = first == last ? first : "\(first) – \(last)"
        return range.replacingOccurrences(of: "-", with: ".")
    }
}

extension Color {
    static let statsInk = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.67, green: 0.66, blue: 1, alpha: 1)
            : NSColor(srgbRed: 0.30, green: 0.27, blue: 0.83, alpha: 1)
    })
}

extension MusicPlayerSource {
    var statsColor: Color {
        switch self {
        case .spotify: Color(red: 29/255, green: 185/255, blue: 84/255)
        case .appleMusic: Color(red: 250/255, green: 36/255, blue: 60/255)
        case .neteaseMusic: Color(red: 230/255, green: 0, blue: 38/255)
        }
    }
}

struct ListeningStatsState: Equatable {
    var range = StatsRange.week7
    var isPreview = false
    var canManageRecords: Bool { !isPreview }

    @MainActor
    func summary(store: ListeningStatsStore, now: Date = Date()) -> ListeningStatsSummary {
        isPreview ? .demoPreview(range: range, now: now, calendar: store.calendar)
                  : store.summary(for: range, now: now)
    }

    func isEmpty(_ summary: ListeningStatsSummary) -> Bool {
        !isPreview && summary.rangeTotalSeconds == 0 && summary.rangeTrackCount == 0
    }
}

enum ListeningStatsAlert: Equatable {
    case confirmClear
    case failure(String)

    var title: String { self == .confirmClear ? "清空全部听歌记录？" : "操作失败" }
    var message: String {
        switch self {
        case .confirmClear: "本机听歌统计、同步明细和待传记录将被清空，无法撤销。服务器上的记录不受影响。建议先导出本机统计。"
        case .failure(let message): message
        }
    }

    @MainActor
    static func clearRecords(in store: ListeningStatsStore) -> Self? {
        store.clearAll() ? nil : .failure(store.lastSaveError ?? "清空失败，原有记录已保留。")
    }
}

struct ListeningStatsView: View {
    @ObservedObject var store: ListeningStatsStore
    @ObservedObject var sync: MeloSyncModel
    let isVisible: Bool

    @StateObject private var cloud = MeloSyncStatsModel()
    @State private var refreshCount = 0
    @State private var selection = ListeningStatsState()
    @State private var summary = ListeningStatsSummary()
    @State private var report: ListeningReport?
    @State private var alert: ListeningStatsAlert?

    private struct Request: Equatable {
        let active: Bool
        let scope: MeloSyncStatsModel.Scope
        let period: ListeningStatsPeriod
        let refresh: Int
    }

    private var request: Request {
        Request(active: isVisible && sync.status.isConfigured, scope: cloud.scope,
                period: cloud.period, refresh: refreshCount)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if sync.status.isConfigured {
                    MeloSyncStatsHeader(model: cloud) { refreshCount &+= 1 }
                }
                if sync.status.isConfigured && cloud.scope == .all {
                    MeloSyncDashboard(model: cloud)
                } else {
                    ListeningStatsDashboard(
                        selection: $selection, summary: summary, hasRecords: !store.days.isEmpty,
                        warning: selection.isPreview ? nil : store.lastSaveError ?? store.loadWarning,
                        share: { report = ListeningReport(store: store, selection: selection) },
                        export: exportJSON, clear: { alert = .confirmClear },
                        syncEnabled: sync.status.isConfigured
                    )
                }
            }
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .task(id: request) {
            if request.active { await cloud.refresh(from: sync.service) }
        }
        .onChange(of: sync.revision) { cloud.reset() }
        .onChange(of: cloud.scope) { refresh() }
        .onChange(of: selection.range) { cloud.period = .range(selection.range) }
        .onChange(of: cloud.period) {
            if case .range(let range) = cloud.period { selection.range = range }
        }
        .onChange(of: isVisible, initial: true) { refresh() }
        .onChange(of: selection) { refresh() }
        .onChange(of: store.revision) {
            if !selection.isPreview { refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            refresh()
            refreshCount &+= 1
        }
        .sheet(item: $report) { ListeningReportPreview(report: $0) }
        .alert(alert?.title ?? "", isPresented: Binding(
            get: { alert != nil }, set: { if !$0 { alert = nil } }
        ), presenting: alert) { current in
            switch current {
            case .confirmClear:
                Button("取消", role: .cancel) {}
                Button("清空记录", role: .destructive) {
                    // Dismiss the confirmation before presenting a possible write error.
                    alert = nil
                    DispatchQueue.main.async { alert = .clearRecords(in: store) }
                }
            case .failure:
                Button("好", role: .cancel) {}
            }
        } message: { Text($0.message) }
    }

    private func refresh() {
        guard isVisible, !sync.status.isConfigured || cloud.scope == .local else { return }
        summary = selection.summary(store: store)
    }

    private func exportJSON() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Melo 听歌统计.json"
        panel.title = "导出全部听歌记录"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            guard let data = store.exportJSONData() else {
                alert = .failure("无法将听歌记录转换为 JSON，请稍后重试。")
                return
            }
            do { try data.write(to: url, options: .atomic) }
            catch { alert = .failure("导出失败，\(error.localizedDescription)") }
        }
    }
}

// The same unscrolled detail view is used for the settings page and offline previews.
struct ListeningStatsDashboard: View {
    @Binding var selection: ListeningStatsState
    let summary: ListeningStatsSummary
    let hasRecords: Bool
    var warning: String?
    let share: () -> Void
    let export: () -> Void
    let clear: () -> Void
    var syncEnabled = false

    private var empty: Bool { selection.isEmpty(summary) }

    var body: some View {
        VStack(spacing: 14) {
            header
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
            }
            if empty {
                emptyCard
            } else {
                metrics
                DailyListeningChart(summary: summary)
                    .id(selection.range)
                    .statsCard()
                HStack(alignment: .top, spacing: 12) {
                    sourceCard
                    hoursCard
                }
                HStack(alignment: .top, spacing: 12) {
                    StatsRanking(title: "最爱歌手", icon: "person.2.fill", tint: .indigo,
                                 entries: summary.artistRanking)
                    StatsRanking(title: "最爱单曲", icon: "music.note", tint: .pink,
                                 entries: summary.trackRanking)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .monospacedDigit()
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 22)
    }

    private var header: some View {
        VStack(spacing: 13) {
            HStack(spacing: 8) {
                Text("听歌统计").font(.system(size: 23, weight: .bold))
                Spacer(minLength: 0)
                Button {
                    selection.isPreview.toggle()
                } label: {
                    Label(selection.isPreview ? "退出示例" : "示例预览", systemImage: "sparkles")
                }
                .buttonStyle(StatsButtonStyle(tinted: selection.isPreview))
                Button(action: share) {
                    Label("分享报告", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(StatsButtonStyle(primary: true))
                .disabled(empty)
                Menu {
                    Button("导出 JSON…", systemImage: "square.and.arrow.down", action: export)
                    Divider()
                    Button("清空记录…", systemImage: "trash", role: .destructive, action: clear)
                        .disabled(!hasRecords)
                } label: {
                    Image(systemName: "ellipsis").frame(width: 12, height: 12)
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(StatsButtonStyle())
                .disabled(!selection.canManageRecords)
                .help(selection.isPreview ? "退出示例后可管理真实记录" : "导出 JSON 或清空记录")
                .accessibilityLabel("管理听歌记录")
            }

            HStack(spacing: 8) {
                StatsSegments(values: StatsRange.allCases, selection: $selection.range) { $0.rawValue }
                Spacer(minLength: 0)
                if selection.isPreview {
                    StatsPill(title: "示例预览 · 不影响真实记录", icon: "sparkles")
                } else if !empty {
                    Text(StatsText.dates(summary))
                        .font(LL.Typography.caption).foregroundStyle(.secondary)
                }
            }
        }
        .lineLimit(1)
    }

    private var emptyCard: some View {
        VStack(spacing: 0) {
            Image(systemName: "waveform")
                .font(.system(size: 37, weight: .medium))
                .foregroundStyle(.linearGradient(colors: [.indigo, .purple], startPoint: .leading, endPoint: .trailing))
                .frame(width: 80, height: 80)
                .background(.indigo.opacity(0.09), in: Circle())
            Text("这段时间还没有听歌记录")
                .font(.system(size: 17, weight: .semibold))
                .padding(.top, 18)
            Text(syncEnabled ? "播放歌曲后自动记录，切歌或停止时同步有效播放。"
                             : "播放任意歌曲即可自动按天记录听歌时长\n数据 100% 仅保存在本地")
                .font(.system(size: 13)).lineSpacing(5)
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
                .padding(.top, 9)
            Button("查看示例预览") { selection.isPreview = true }
                .buttonStyle(StatsButtonStyle(tinted: true))
                .padding(.top, 21)
        }
        .frame(maxWidth: .infinity, minHeight: 270)
        .background(RadialGradient(colors: [.indigo.opacity(0.07), .clear],
                                   center: UnitPoint(x: 0.5, y: 0.25), startRadius: 5, endRadius: 90))
        .statsCard()
    }

    private var metrics: some View {
        HStack(spacing: 10) {
            Metric(title: "今日听歌", icon: "headphones", tint: .indigo,
                   value: StatsText.duration(summary.todaySeconds),
                   detail: StatsText.comparison(today: summary.todaySeconds, yesterday: summary.yesterdaySeconds),
                   highlighted: true)
            Metric(title: "区间累计", icon: "clock.fill", tint: .blue,
                   value: StatsText.duration(summary.rangeTotalSeconds),
                   detail: StatsText.average(summary, chart: false))
            Metric(title: "连续听歌", icon: "flame.fill", tint: summary.currentStreakDays > 0 ? .orange : .secondary,
                   value: "\(summary.currentStreakDays) 天", detail: "最长 \(summary.longestStreakDays) 天")
                .help("单日听歌满 1 分钟计入连续天数")
            Metric(title: "播放次数", icon: "music.note.list", tint: .pink,
                   value: StatsText.playCount(summary.rangeTrackCount),
                   detail: "今日 " + StatsText.playCount(summary.todayTrackCount))
                .help("统计有效播放次数，重复播放也会计入。")
        }
    }

    private var sourceCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            StatsHeading(title: "播放器来源", icon: "play.circle.fill", tint: .indigo)
            SourceStrip(items: summary.sourceBreakdown)
                .frame(height: 10).padding(.vertical, 15)
            ForEach(summary.sourceBreakdown) { item in
                HStack(spacing: 6) {
                    Circle().fill(item.source.statsColor).frame(width: 7, height: 7)
                    Text(item.source.displayName)
                    Spacer(minLength: 0)
                    Text(StatsText.duration(item.seconds)).foregroundStyle(.secondary)
                    Text(StatsText.percentage(item, in: summary.sourceBreakdown))
                        .fontWeight(.semibold).frame(minWidth: 32, alignment: .trailing)
                }
                .font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.75)
                .frame(height: 24)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .statsCard()
    }

    private var hoursCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            StatsHeading(title: "听歌时段", icon: "clock.fill", tint: .indigo)
            HourlyBars(hours: summary.hourlyDistribution)
                .frame(height: 64).padding(.vertical, 12)
            StatsPill(title: summary.peakHourRangeLabel, icon: "waveform")
        }
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .statsCard()
    }
}

struct StatsSegments<Value: Hashable>: View {
    let values: [Value]
    @Binding var selection: Value
    let label: (Value) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(values, id: \.self) { value in
                let selected = value == selection
                Button { selection = value } label: {
                    Text(label(value))
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? .primary : .secondary)
                        .frame(width: 68, height: 24)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                                    .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(.primary.opacity(0.065), in: .rect(cornerRadius: 8))
    }
}

struct Metric: View {
    let title: String
    let icon: String
    let tint: Color
    let value: String
    let detail: String
    var highlighted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: icon).foregroundStyle(tint)
                Text(title).foregroundStyle(.secondary)
            }
            .font(.system(size: 12, weight: .medium))
            Text(StatsText.metric(value, numberSize: 27, unitSize: 13))
                .foregroundStyle(highlighted ? Color.statsInk : .primary)
                .minimumScaleFactor(0.44)
                .frame(height: 34)
                .padding(.top, 5)
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(height: 15)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.55)
        .frame(maxWidth: .infinity, alignment: .leading)
        .statsCard(padding: 12)
    }
}

struct StatsHeading: View {
    let title: String
    let icon: String
    let tint: Color

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(title)
        }
        .font(.system(size: 14, weight: .semibold)).lineLimit(1)
        .frame(height: 20)
    }
}

struct StatsPill: View {
    let title: String
    let icon: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
            Text(title)
        }
        .font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
        .foregroundStyle(Color.statsInk).padding(.horizontal, 9).frame(height: 24)
        .background(.indigo.opacity(0.095), in: Capsule())
    }
}

struct StatsButtonStyle: ButtonStyle {
    var primary = false
    var tinted = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(primary ? .white : tinted ? Color.statsInk : .primary)
            .padding(.horizontal, 11).frame(height: 29)
            .background(primary ? .indigo : tinted ? Color.indigo.opacity(0.12) : .primary.opacity(0.065),
                        in: .rect(cornerRadius: 8))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
            .contentShape(Rectangle())
    }
}

private struct StatsCard: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let padding: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        content
            .padding(padding)
            .background {
                shape.fill(scheme == .dark ? .white.opacity(0.055) : Color.white)
                    .shadow(color: .black.opacity(0.045), radius: 4, y: 1)
            }
            .overlay(shape.strokeBorder(.primary.opacity(0.075), lineWidth: LL.hairline))
    }
}

extension View {
    func statsCard(padding: CGFloat = 16) -> some View {
        modifier(StatsCard(padding: padding))
    }
}

struct SourceStrip: View {
    let items: [SourceBreakdownItem]

    var body: some View {
        GeometryReader { proxy in
            let width = max(0, proxy.size.width - CGFloat(max(0, items.count - 1)) * 2)
            HStack(spacing: 2) {
                ForEach(items) { item in
                    Rectangle().fill(item.source.statsColor).frame(width: width * item.ratio)
                }
            }
            .clipShape(Capsule())
        }
        .accessibilityHidden(true)
    }
}

struct RankedListeningItem: Identifiable {
    let id: String
    let name: String
    let seconds: Double
    var plays: Int?
}

extension ListeningStatsSummary {
    var artistRanking: [RankedListeningItem] {
        topArtists.prefix(5).map { .init(id: $0.id, name: $0.artist, seconds: $0.seconds) }
    }

    var trackRanking: [RankedListeningItem] {
        topTracks.prefix(5).map {
            .init(id: $0.id, name: $0.title.isEmpty ? "未知曲目" : $0.title,
                  seconds: $0.seconds, plays: $0.playCount)
        }
    }
}

struct StatsRanking: View {
    let title: String
    let icon: String
    let tint: Color
    let entries: [RankedListeningItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                StatsHeading(title: title, icon: icon, tint: tint)
                Spacer(minLength: 0)
                Text("前 5 名").font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            if entries.isEmpty {
                Text("暂无排行").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                HStack(spacing: 8) {
                    Text("\(index + 1)")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(index == 0 ? tint : .secondary)
                        .frame(width: 15)
                    VStack(spacing: 5) {
                        HStack(spacing: 5) {
                            Text(entry.name).font(.system(size: 12.5, weight: .medium))
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let plays = entry.plays {
                                Text("\(plays) 次").foregroundStyle(.secondary).fixedSize()
                            }
                            Text(StatsText.duration(entry.seconds)).foregroundStyle(.secondary).fixedSize()
                        }
                        .font(.system(size: 11)).lineLimit(1)
                        GeometryReader { proxy in
                            let longest = entries.first?.seconds ?? 0
                            Capsule().fill(tint.opacity(0.1))
                                .overlay(alignment: .leading) {
                                    Capsule().fill(tint.opacity(index == 0 ? 0.8 : 0.48))
                                        .frame(width: longest > 0 ? proxy.size.width * entry.seconds / longest : 0)
                                }
                        }
                        .frame(height: 4)
                    }
                }
                .frame(height: 26)
                .help(entry.name)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .statsCard()
    }
}
