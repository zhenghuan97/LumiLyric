import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Freeze the selected data at share time so new samples cannot change the preview.
struct ListeningReport: Identifiable {
    let id = UUID()
    let initialPeriod: ListeningStatsPeriod
    let isPreview: Bool
    private let document: ListeningStatsDocument
    private let calendar: Calendar
    private let now: Date

    @MainActor
    init(store: ListeningStatsStore, selection: ListeningStatsState, now: Date = Date()) {
        initialPeriod = .range(selection.range)
        isPreview = selection.isPreview
        calendar = store.calendar
        self.now = now
        document = selection.isPreview
            ? ListeningStatsCalculator.demoDocument(now: now, calendar: store.calendar)
            : store.document
    }

    func summary(for period: ListeningStatsPeriod) -> ListeningStatsSummary {
        ListeningStatsCalculator.summary(from: document, calendar: calendar, period: period, now: now)
    }

    var previewNotice: String? { isPreview ? "示例数据 · 不会写入真实统计" : nil }

    func filename(for period: ListeningStatsPeriod) -> String {
        "LumiLyric \(isPreview ? "示例-" : "")\(period.title)听歌报告.png"
    }
}

struct ListeningReportImage {
    let png: Data
    let image: NSImage

    init?(png: Data) {
        guard let image = NSImage(data: png) else { return nil }
        self.png = png
        self.image = image
    }
}

@MainActor
enum ListeningStatsPosterExporter {
    static func png(summary: ListeningStatsSummary, period: ListeningStatsPeriod, isPreview: Bool) -> Data? {
        LyricShareCardExporter.opaquePNG(ListeningStatsPoster(
            summary: summary, period: period, isPreview: isPreview
        ))
    }

    static func writePNG(_ data: Data, to board: NSPasteboard) -> Bool {
        LyricShareCardExporter.writePNG(data, to: board)
    }
}

struct ListeningReportPreview: View {
    let report: ListeningReport
    @Environment(\.dismiss) private var dismiss
    @State private var period: ListeningStatsPeriod
    @State private var rendered: ListeningReportImage?
    @State private var feedback: String?

    init(report: ListeningReport) {
        self.report = report
        _period = State(initialValue: report.initialPeriod)
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("分享听歌报告").font(.headline)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("报告周期", selection: $period) {
                Text("今日").tag(ListeningStatsPeriod.today)
                ForEach(StatsRange.allCases, id: \.self) { range in
                    Text(range.rawValue).tag(ListeningStatsPeriod.range(range))
                }
            }
            .labelsHidden().pickerStyle(.segmented)
            if let notice = report.previewNotice {
                StatsPill(title: notice, icon: "sparkles")
            }
            Group {
                if let rendered {
                    Image(nsImage: rendered.image).resizable().interpolation(.high)
                        .clipShape(.rect(cornerRadius: 12))
                        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
                } else {
                    ContentUnavailableView("暂无报告", systemImage: "waveform")
                }
            }
            .frame(width: 285, height: 380)
            Text(feedback ?? "1080 × 1440 · PNG").font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("保存为 PNG…", action: save)
                Button("复制到剪贴板") {
                    guard let rendered else { return }
                    feedback = ListeningStatsPosterExporter.writePNG(rendered.png, to: .general)
                        ? "已复制到剪贴板" : "复制失败，请重试。"
                }
                .buttonStyle(.borderedProminent)
            }
            .disabled(rendered == nil)
        }
        .padding(20)
        .frame(width: 365)
        .onChange(of: period, initial: true) {
            let summary = report.summary(for: period)
            guard summary.rangeTotalSeconds > 0 || summary.rangeTrackCount > 0 else {
                rendered = nil
                feedback = "这段时间还没有听歌记录，请切换报告周期。"
                return
            }
            rendered = ListeningStatsPosterExporter.png(summary: summary, period: period, isPreview: report.isPreview)
                .flatMap(ListeningReportImage.init(png:))
            feedback = rendered == nil ? "报告生成失败，请重试。" : nil
        }
    }

    private func save() {
        guard let png = rendered?.png else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = report.filename(for: period)
        panel.title = "保存听歌报告"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try png.write(to: url, options: .atomic)
                feedback = "已保存为 PNG"
            } catch {
                feedback = "保存失败，\(error.localizedDescription)"
            }
        }
    }
}

private struct ListeningStatsPoster: View {
    let summary: ListeningStatsSummary
    let period: ListeningStatsPeriod
    let isPreview: Bool

    private let lavender = Color(red: 0.78, green: 0.75, blue: 1)
    private let mint = Color(red: 0.48, green: 0.97, blue: 0.91)

    var body: some View {
        VStack(spacing: 0) {
            heading
            Spacer()
            hero
            Spacer()
            chart
            Spacer()
            rankings
            Spacer()
            sources
        }
        .padding(.horizontal, 36).padding(.vertical, 32)
        .frame(width: 540, height: 720)
        .fontDesign(.rounded)
        .monospacedDigit()
        .foregroundStyle(.white)
        .background { PosterAurora() }
        .clipped()
        .environment(\.colorScheme, .dark)
    }

    private var heading: some View {
        HStack(spacing: 10) {
            Image(systemName: "waveform")
                .font(.system(size: 19, weight: .bold))
                .frame(width: 35, height: 35)
                .background(.linearGradient(colors: [.cyan, .indigo, .purple],
                                            startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: .rect(cornerRadius: 10))
            Text("LumiLyric").font(.system(size: 20, weight: .bold))
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("\(period.title)听歌报告" + (isPreview ? " · 示例" : ""))
                    .font(.system(size: 16, weight: .semibold))
                Text(StatsText.dates(summary))
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.72))
            }
        }
    }

    private var hero: some View {
        VStack(spacing: 6) {
            Text("累计听歌").font(.system(size: 15, weight: .medium))
                .tracking(2).foregroundStyle(.white.opacity(0.8))
            Text(StatsText.metric(StatsText.duration(summary.rangeTotalSeconds), numberSize: 78, unitSize: 23))
                .lineLimit(1).minimumScaleFactor(0.45)
                .frame(height: 82)
                .foregroundStyle(.linearGradient(colors: [.white, mint],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
            HStack(spacing: 14) {
                Label("连续 \(summary.currentStreakDays) 天", systemImage: "flame.fill")
                Capsule().fill(.white.opacity(0.4)).frame(width: 1, height: 14)
                Label("播放 " + StatsText.playCount(summary.rangeTrackCount), systemImage: "music.note")
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white.opacity(0.88))
        }
    }

    private var chart: some View {
        let today = period == .today
        let days = summary.dailySeries
        let values = today ? summary.hourlyDistribution : days.map(\.totalSeconds)
        let peak = values.max() ?? 0
        let title = today ? "分时听歌时长" : summary.hasEarlierHistory ? "最近 30 天" : "每日听歌时长"
        return VStack(spacing: 12) {
            HStack {
                Text(title).font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(summary.peakHourRangeLabel).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(mint).padding(.horizontal, 10).frame(height: 24)
                    .background(mint.opacity(0.10), in: Capsule())
            }
            GeometryReader { proxy in
                let slot = proxy.size.width / CGFloat(max(1, values.count))
                let ticks = today ? [0, 6, 12, 18, 23] : ListeningChartScale.labelIndices(count: values.count)
                ZStack(alignment: .topLeading) {
                    ForEach(values.indices, id: \.self) { i in
                        let h = peak > 0 ? max(3, values[i] / peak * 78) : 3
                        let x = (CGFloat(i) + 0.5) * slot
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(.linearGradient(colors: [mint, lavender, .indigo],
                                                  startPoint: .top, endPoint: .bottom))
                            .frame(width: min(32, slot * 0.64), height: h)
                            .opacity(values[i] == 0 ? 0.3 : 1)
                            .position(x: x, y: 78 - h / 2)
                    }
                    ForEach(ticks, id: \.self) { i in
                        let x = (CGFloat(i) + 0.5) * slot
                        Text(today ? String(format: "%02d", i) : days[i].shortDateLabel)
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                            .position(x: min(max(16, x), proxy.size.width - 16), y: 94)
                    }
                }
            }
            .frame(height: 102)
        }
    }

    private var rankings: some View {
        HStack(alignment: .top, spacing: 16) {
            ranking("最爱歌手", entries: summary.artistRanking, tint: mint)
            Rectangle().fill(.white.opacity(0.12)).frame(width: 1, height: 110)
            ranking("最爱单曲", entries: summary.trackRanking, tint: lavender)
        }
        .padding(.horizontal, 17).padding(.vertical, 18)
        .background(.white.opacity(0.065), in: .rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.12), lineWidth: 0.8))
    }

    private func ranking(_ title: String, entries: [RankedListeningItem], tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title + "   TOP 3").font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
                .padding(.bottom, 3)
            ForEach(Array(entries.prefix(3).enumerated()), id: \.element.id) { index, item in
                HStack(spacing: 7) {
                    Text("\(index + 1)").fontWeight(.bold).foregroundStyle(tint)
                        .frame(width: 10)
                    Text(item.name)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(item.plays.map { "\($0) 次" } ?? StatsText.duration(item.seconds))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7)).fixedSize()
                }
                .frame(height: 19)
            }
        }
        .font(.system(size: 13, weight: .medium)).lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sources: some View {
        VStack(spacing: 12) {
            SourceStrip(items: summary.sourceBreakdown).frame(height: 7)
            HStack(spacing: 6) {
                ForEach(summary.sourceBreakdown) { item in
                    if item.id != summary.sourceBreakdown.first?.id { Spacer(minLength: 0) }
                    Circle().fill(item.source.statsColor).frame(width: 7, height: 7)
                    Text(item.source.displayName).foregroundStyle(.white.opacity(0.76))
                    Text(StatsText.percentage(item, in: summary.sourceBreakdown)).fontWeight(.bold)
                }
            }
            .font(.system(size: 13, weight: .medium))
        }
    }
}

private struct PosterAurora: View {
    var body: some View {
        ZStack {
            Color(red: 0.045, green: 0.047, blue: 0.12)
            RadialGradient(colors: [.indigo.opacity(0.86), .clear],
                           center: UnitPoint(x: 0.03, y: 0.14), startRadius: 0, endRadius: 355)
            RadialGradient(colors: [.teal.opacity(0.48), .clear],
                           center: UnitPoint(x: 1, y: 0.32), startRadius: 0, endRadius: 282)
            RadialGradient(colors: [.purple.opacity(0.28), .clear],
                           center: UnitPoint(x: 0.12, y: 0.88), startRadius: 0, endRadius: 335)
            Canvas { context, size in
                for index in 0..<36 {
                    let t = CGFloat(index) / 35
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: 145 + t * 123))
                    path.addCurve(to: CGPoint(x: size.width, y: 86 + t * 126),
                                  control1: CGPoint(x: 140, y: 342 - t * 59),
                                  control2: CGPoint(x: 375, y: 92 + t * 256))
                    context.stroke(path, with: .color(.white.opacity(0.11 - t * 0.065)), lineWidth: 0.65)
                }
            }
        }
    }
}
