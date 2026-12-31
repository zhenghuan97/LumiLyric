import SwiftUI

struct MeloSyncStatsHeader: View {
    @ObservedObject var model: MeloSyncStatsModel
    let refresh: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            StatsSegments(values: MeloSyncStatsModel.Scope.allCases, selection: $model.scope) { $0.rawValue }
            Spacer(minLength: 2)
            if model.scope == .all {
                if model.loading {
                    ProgressView().controlSize(.small)
                    Text("正在更新…").font(.caption).foregroundStyle(.secondary)
                } else if let snapshot = model.snapshot {
                    Text("更新于 \(snapshot.date.formatted(.dateTime.month().day().hour().minute()))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button(action: refresh) { Label("刷新", systemImage: "arrow.clockwise") }
                    .buttonStyle(StatsButtonStyle(tinted: true))
                    .disabled(model.loading)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 20).padding(.top, 16)
    }
}

struct MeloSyncDashboard: View {
    @ObservedObject var model: MeloSyncStatsModel
    private let periods: [ListeningStatsPeriod] = [.today, .range(.week7), .range(.days30), .range(.all)]

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("听歌统计").font(.system(size: 23, weight: .bold))
                Spacer(minLength: 4)
                StatsSegments(values: periods, selection: $model.period) { $0 == .today ? "今天" : $0.title }
            }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let data = model.snapshot?.summary {
                if data.rangeTotalSeconds > 0 || data.rangeTrackCount > 0 {
                    metrics(data)
                    DailyListeningChart(summary: data.chartSummary)
                        .id(model.period)
                        .statsCard()
                    distributions(data)
                    rankings(data)
                    Text(StatsText.dates(data.chartSummary) + " · 按北京时间统计")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    placeholder("这段时间还没有同步的听歌记录", icon: "headphones")
                }
            } else if model.error == nil {
                placeholder("正在汇总各设备的听歌记录…", icon: "icloud")
            } else {
                placeholder("暂时无法获取汇总，请刷新或切回本机", icon: "icloud.slash")
            }
        }
        .monospacedDigit()
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 22)
    }

    private func placeholder(_ text: String, icon: String) -> some View {
        VStack(spacing: 15) {
            Image(systemName: icon).font(.system(size: 36)).foregroundStyle(Color.statsInk)
            Text(text).font(.headline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 220).statsCard()
    }

    private func metrics(_ data: MeloSyncSummary) -> some View {
        HStack(spacing: 10) {
            Metric(title: "累计听歌", icon: "headphones", tint: .indigo,
                   value: StatsText.duration(data.rangeTotalSeconds),
                   detail: StatsText.average(data.chartSummary, chart: false), highlighted: true)
            Metric(title: "播放次数", icon: "play.fill", tint: .pink,
                   value: StatsText.playCount(data.rangeTrackCount),
                   detail: "今日 " + StatsText.playCount(data.todayTrackCount))
            Metric(title: "不同曲目", icon: "music.note.list", tint: .blue,
                   value: "\(data.distinctTrackCount) 首", detail: "相同曲目只计一次")
            Metric(title: "连续听歌", icon: "flame.fill", tint: .orange,
                   value: "\(data.currentStreakDays) 天", detail: "最长 \(data.longestStreakDays) 天")
        }
    }

    private func distributions(_ data: MeloSyncSummary) -> some View {
        HStack(alignment: .top, spacing: 12) {
            breakdown("播放器来源", icon: "play.circle.fill", rows: data.sourceBreakdown.map {
                let source = MusicPlayerSource(rawValue: $0.source)
                return Share(name: source?.displayName ?? "其他", color: source?.statsColor ?? .orange,
                             seconds: $0.seconds, ratio: $0.ratio)
            })
            breakdown("设备分布", icon: "laptopcomputer.and.iphone", rows: data.deviceBreakdown.enumerated().map {
                let colors: [Color] = [.indigo, .teal, .orange, .purple, .blue, .pink]
                return Share(name: $1.name, color: colors[$0 % colors.count], seconds: $1.seconds, ratio: $1.ratio)
            })
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private struct Share {
        let name: String
        let color: Color
        let seconds: Double
        let ratio: Double
        var fraction: CGFloat { min(1, max(0, ratio)) }
    }

    private func breakdown(_ title: String, icon: String, rows: [Share]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            StatsHeading(title: title, icon: icon, tint: .indigo)
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach(rows.indices, id: \.self) { index in
                        Rectangle().fill(rows[index].color)
                            .frame(width: max(0, proxy.size.width - CGFloat(rows.count - 1) * 2) * rows[index].fraction)
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 10).padding(.vertical, 15)
            ForEach(rows.indices, id: \.self) { index in
                let item = rows[index]
                let share = Text(item.fraction > 0 && item.fraction < 0.01 ? "<1%" : "\(Int((item.fraction * 100).rounded()))%")
                    .fontWeight(.semibold).frame(minWidth: 32, alignment: .trailing)
                let duration = Text(StatsText.duration(item.seconds)).foregroundStyle(.secondary)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        Circle().fill(item.color).frame(width: 7, height: 7)
                        Text(item.name).fixedSize()
                        Spacer(minLength: 0)
                        duration.fixedSize()
                        share
                    }
                    HStack(spacing: 6) {
                        Circle().fill(item.color).frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).lineLimit(2).help(item.name)
                            duration.font(.caption)
                        }
                        Spacer(minLength: 0)
                        share
                    }
                    .padding(.vertical, 3)
                }
                .font(.system(size: 12)).frame(minHeight: 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .statsCard()
    }

    private func rankings(_ data: MeloSyncSummary) -> some View {
        HStack(alignment: .top, spacing: 12) {
            StatsRanking(title: "最爱歌手", icon: "person.2.fill", tint: .indigo,
                         entries: data.topArtists.prefix(5).map {
                RankedListeningItem(id: $0.artist, name: $0.artist, seconds: $0.seconds)
            })
            StatsRanking(title: "最爱单曲", icon: "music.note", tint: .pink,
                         entries: data.topTracks.prefix(5).map {
                RankedListeningItem(id: $0.trackKey, name: $0.title, seconds: $0.seconds, plays: $0.playCount)
            })
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
