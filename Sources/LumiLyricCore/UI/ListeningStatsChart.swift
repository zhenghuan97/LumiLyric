import SwiftUI

/// Four grid intervals, using whole minutes or hours for longer sessions.
struct ListeningChartScale {
    let step: Double
    var maximum: Double { step * 4 }

    init(peak: Double) {
        let steps: [Double] = [15, 30, 60, 120, 300, 600, 900, 1800, 2700, 3600, 7200, 10800, 21600]
        step = steps.first { $0 * 4 >= peak } ?? ceil(peak / 14400) * 3600
    }

    func fraction(_ seconds: Double) -> Double {
        min(1, max(0, seconds / maximum))
    }

    func label(_ tick: Int) -> String {
        let seconds = step * Double(tick)
        if tick == 0 { return "0" }
        if seconds < 60 { return "\(Int(seconds)) 秒" }
        if seconds.truncatingRemainder(dividingBy: 3600) == 0 { return "\(Int(seconds / 3600)) 小时" }
        return "\(Int(seconds / 60)) 分"
    }

    /// The entire day slot is selectable, even on a day with no playback.
    static func index(at x: CGFloat, width: CGFloat, count: Int) -> Int? {
        guard count > 0, width > 0, x >= 0, x <= width else { return nil }
        return min(count - 1, Int(x / width * CGFloat(count)))
    }

    static func labelIndices(count: Int) -> [Int] {
        guard count > 7 else { return Array(0..<max(count, 0)) }
        return (0...5).map { Int((Double(count - 1) * Double($0) / 5).rounded()) }
    }
}

struct DailyListeningChart: View {
    private let points: [DailyBarPoint]
    private let scale: ListeningChartScale
    private let average: Double
    private let cropped: Bool
    @State private var selected: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(series: [DailyBarPoint], selected: Int? = nil) {
        cropped = series.count > 30
        points = Array(series.suffix(30))
        _selected = State(initialValue: selected)
        let seconds = points.map(\.totalSeconds)
        scale = ListeningChartScale(peak: seconds.max() ?? 0)
        average = seconds.reduce(0, +) / Double(max(1, points.count))
    }

    private var weekly: Bool { points.count <= 7 }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let selected, points.indices.contains(selected) {
                    tooltip(points[selected])
                        .transition(.opacity)
                } else {
                    HStack(spacing: 6) {
                        StatsHeading(title: "每日听歌时长", icon: "chart.bar.fill", tint: .indigo)
                        if cropped {
                            Text("最近 30 天").foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        DashedLine().stroke(.indigo, style: StrokeStyle(lineWidth: 1.3, dash: [4, 3]))
                            .frame(width: 18, height: 1)
                        Text("日均 \(StatsText.duration(average))")
                            .foregroundStyle(Color.statsInk).fontWeight(.medium)
                    }
                    .font(.system(size: 11))
                }
            }
            .frame(height: 42)
            .padding(.top, -8)
            .padding(.bottom, 11)

            GeometryReader { proxy in
                let width = max(0, proxy.size.width - 48)
                let height = proxy.size.height - (weekly ? 39 : 24)
                let slot = width / CGFloat(max(1, points.count))
                ZStack(alignment: .topLeading) {
                    grid(width: width, height: height)
                    if let selected, points.indices.contains(selected) {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Color.statsInk.opacity(0.09))
                            .frame(width: min(60, slot * 0.92), height: height)
                            .position(x: slot * (CGFloat(selected) + 0.5), y: height / 2)
                            .accessibilityHidden(true)
                    }
                    ForEach(Array(points.enumerated()), id: \.element.id) { index, point in
                        let x = slot * (CGFloat(index) + 0.5)
                        let h = height * scale.fraction(point.totalSeconds)
                        RoundedRectangle(cornerRadius: min(6, slot / 3), style: .continuous)
                            .fill(gradient(selected == index))
                            .opacity(selected == nil || selected == index ? 1 : 0.56)
                            .frame(width: min(weekly ? 42 : 19, slot * (weekly ? 0.48 : 0.68)),
                                   height: point.totalSeconds > 0 ? max(1, h) : 0)
                            .position(x: x, y: height - h / 2)
                            .accessibilityLabel(description(point))
                    }
                    if average > 0 {
                        DashedLine().stroke(.indigo.opacity(0.85), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .frame(width: width, height: 1)
                            .offset(y: height * (1 - scale.fraction(average)))
                    }
                    ForEach(ListeningChartScale.labelIndices(count: points.count), id: \.self) { index in
                        let point = points[index]
                        let x = slot * (CGFloat(index) + 0.5)
                        VStack(spacing: 2) {
                            if weekly {
                                Text(point.weekdayLabel)
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            Text(point.shortDateLabel).font(.system(size: 10.5))
                        }
                        .foregroundStyle(index == (selected ?? points.count - 1) ? Color.statsInk : .secondary)
                        .position(x: min(max(17, x), width - 17), y: height + (weekly ? 24 : 16))
                        .accessibilityHidden(true)
                    }
                }
                .frame(width: width, height: proxy.size.height, alignment: .topLeading)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    let next: Int?
                    switch phase {
                    case .active(let location):
                        next = ListeningChartScale.index(at: location.x, width: width, count: points.count)
                    case .ended: next = nil
                    }
                    if next != selected {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { selected = next }
                    }
                }
            }
            .frame(height: 163)
        }
        .onDisappear { selected = nil }
    }

    private func gradient(_ highlighted: Bool) -> LinearGradient {
        let colors: [Color] = highlighted
            ? [Color(red: 0.4, green: 0.78, blue: 1), .indigo]
            : [Color(red: 0.61, green: 0.59, blue: 1), Color(red: 0.32, green: 0.3, blue: 0.87)]
        return LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
    }

    private func grid(width: CGFloat, height: CGFloat) -> some View {
        ForEach(0...4, id: \.self) { tick in
            let y = height * CGFloat(4 - tick) / 4
            DashedLine().stroke(.primary.opacity(0.12),
                                style: StrokeStyle(lineWidth: 0.7, dash: tick == 0 ? [] : [2, 3]))
                .frame(width: width, height: 1)
                .offset(y: y)
            Text(scale.label(tick)).font(.system(size: 10.5)).foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
                .position(x: width + 24, y: y)
        }
    }

    private func description(_ point: DailyBarPoint) -> String {
        let date = point.shortDateLabel.replacingOccurrences(of: "/", with: "月") + "日"
        return "\(date) \(point.weekdayLabel) · \(StatsText.duration(point.totalSeconds)) · \(point.trackPlayCount) 首"
    }

    private func tooltip(_ point: DailyBarPoint) -> some View {
        VStack(spacing: 3) {
            Text(description(point)).font(.system(size: 12.5, weight: .semibold))
            HStack(spacing: 12) {
                ForEach(MusicPlayerSource.allCases, id: \.self) { source in
                    if let seconds = point.secondsBySource[source.rawValue], seconds > 0 {
                        HStack(spacing: 4) {
                            Circle().fill(source.statsColor).frame(width: 6, height: 6)
                            Text(source.displayName + " " + StatsText.duration(seconds))
                        }
                    }
                }
            }
            .font(.system(size: 10.5)).foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .padding(.horizontal, 12).frame(height: 42)
        .background(.indigo.opacity(0.075), in: .rect(cornerRadius: 9))
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
    }
}

private struct DashedLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

struct HourlyBars: View {
    let hours: [Double]

    var body: some View {
        let peak = hours.max() ?? 0
        VStack(spacing: 6) {
            GeometryReader { proxy in
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(hours.indices, id: \.self) { hour in
                        let ratio = peak > 0 ? hours[hour] / peak : 0
                        Capsule().fill(Color.indigo.opacity(ratio > 0 ? 0.42 + 0.58 * ratio : 0.15))
                            .frame(height: max(3, proxy.size.height * ratio))
                            .accessibilityLabel("\(hour) 时，\(StatsText.duration(hours[hour]))")
                    }
                }
                .frame(height: proxy.size.height, alignment: .bottom)
            }
            HStack(spacing: 0) {
                ForEach([0, 6, 12, 18, 24], id: \.self) { hour in
                    if hour != 0 { Spacer(minLength: 0) }
                    Text(String(format: "%02d", hour))
                }
            }
            .font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}
