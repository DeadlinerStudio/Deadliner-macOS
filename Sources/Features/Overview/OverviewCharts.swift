import Charts
import SwiftUI

// 概览的图表卡片：活跃热力图、每日 / 每月 / 每周完成、专注时长、近期完成时机。

struct OverviewHeatmapCard: View {
    let days: [OverviewStore.DayCount]
    var title = String(localized: "活跃热力图")
    /// 每天的专注秒数（键为 `yyyy-MM-dd`），用于悬停提示。
    var focus: [String: Int] = [:]
    @State private var width: CGFloat = 400
    @State private var hovered: String?
    @Environment(\.palette) private var t

    /// 悬停气泡的内容：日期、完成数，有专注时加上专注时长。
    static func hoverLines(_ day: OverviewStore.DayCount, focusSeconds: Int) -> (title: String, lines: [String]) {
        var lines = [String(localized: "完成 \(day.completed) 项")]
        if focusSeconds > 0 { lines.append(String(localized: "专注 \(FocusTexts.duration(focusSeconds))")) }
        return (OverviewDates.label(day.date, String(localized: "M月d日 EEE")), lines)
    }

    /// 每月第一周的列上方显示月份。
    static func monthLabel(_ weeks: [[OverviewStore.DayCount?]], _ index: Int) -> String {
        guard let first = weeks[index].compactMap({ $0 }).first(where: { $0.date.hasSuffix("-01") })
                ?? (index == 0 ? weeks[index].compactMap({ $0 }).first : nil) else { return "" }
        return OverviewDates.label(first.date, String(localized: "M月"))
    }

    private static let labelWidth: CGFloat = 18

    /// 方格与间距：随卡片宽度铺满整行（8～22pt，间距 3）。窄窗口里放不下一整年时间距改为 2、方格再缩小，
    /// 最后几周不会画到卡片外面。
    static func cellSize(width: CGFloat, weeks: Int) -> (cell: CGFloat, gap: CGFloat) {
        let count = CGFloat(max(1, weeks))
        func cell(_ gap: CGFloat) -> CGFloat { (width - labelWidth) / count - gap }
        return cell(3) >= 8 ? (min(22, cell(3)), 3) : (max(4, cell(2)), 2)
    }

    var body: some View {
        OverviewCard(title: title, subtitle: days.isEmpty ? nil : String(localized: "\(days.count) 天内")) {
            if days.isEmpty {
                OverviewEmptyChart()
            } else {
                let weeks = Self.weeks(days)
                let peak = max(1, days.map(\.completed).max() ?? 1)
                let (cell, gap) = Self.cellSize(width: width, weeks: weeks.count)
                ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: gap) {
                    HStack(spacing: gap) {
                        Color.clear.frame(width: Self.labelWidth, height: 12)
                        ForEach(weeks.indices, id: \.self) { w in
                            Text(Self.monthLabel(weeks, w))
                                .font(.system(size: 9))
                                .foregroundStyle(t.onSurfaceVariant)
                                .fixedSize()
                                .frame(width: cell, height: 12, alignment: .leading)
                        }
                    }
                    ForEach(0..<7, id: \.self) { d in
                        HStack(spacing: gap) {
                            Text(d % 2 == 0 ? AppLanguage.weekdays()[d] : "")
                                .font(.system(size: 9))
                                .foregroundStyle(t.onSurfaceVariant)
                                .frame(width: Self.labelWidth, height: cell, alignment: .leading)
                            ForEach(weeks.indices, id: \.self) { w in
                                let day = weeks[w][d]
                                let isHovered = day != nil && day?.date == hovered
                                RoundedRectangle(cornerRadius: cell / 4, style: .continuous)
                                    .fill(color(day?.completed, peak: peak))
                                    .frame(width: cell, height: cell)
                                    .overlay {
                                        if isHovered {
                                            RoundedRectangle(cornerRadius: cell / 4, style: .continuous).stroke(t.onSurface.opacity(0.6), lineWidth: 1.2)
                                        }
                                    }
                                    // 悬停的格子上方显示当天的完成数与专注时长（与专注时长图相同的气泡）。
                                    .overlay(alignment: w < 3 ? .bottomLeading : w >= weeks.count - 3 ? .bottomTrailing : .bottom) {
                                        if isHovered, let day {
                                            let info = Self.hoverLines(day, focusSeconds: focus[day.date] ?? 0)
                                            OverviewHoverBubble(title: info.title, lines: info.lines)
                                                .offset(y: -(cell + 4))
                                        }
                                    }
                                    .zIndex(isHovered ? 1 : 0)
                                    .onHover { inside in
                                        guard let day else { return }
                                        if inside { hovered = day.date } else if hovered == day.date { hovered = nil }
                                    }
                                    .accessibilityLabel(day.map { OverviewDates.dayTooltip($0, focusSeconds: focus[$0.date] ?? 0) } ?? "")
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                }
                // 顶部两行的气泡会伸出网格上方，不要被滚动区域裁掉。
                .scrollClipDisabled()
                .background(GeometryReader { proxy in
                    Color.clear
                        .onAppear { width = proxy.size.width }
                        .onChange(of: proxy.size.width) { width = proxy.size.width }
                })
                HStack(spacing: 4) {
                    Spacer()
                    Text("少").font(.caption2).foregroundStyle(t.onSurfaceVariant)
                    ForEach([0, 1, 2, 3, 4], id: \.self) { level in
                        RoundedRectangle(cornerRadius: 2).fill(color(level, peak: 4)).frame(width: 10, height: 10)
                    }
                    Text("多").font(.caption2).foregroundStyle(t.onSurfaceVariant)
                }
            }
        }
    }

    private func color(_ count: Int?, peak: Int) -> Color {
        guard let count else { return .clear }
        if count == 0 { return t.onSurface.opacity(0.07) }
        return t.primary.opacity(0.25 + 0.75 * Double(count) / Double(peak))
    }

    /// 按周排列（每列一周，周一在上）；首周前面空出的日子为 nil。
    static func weeks(_ days: [OverviewStore.DayCount]) -> [[OverviewStore.DayCount?]] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        guard let first = days.first.flatMap({ OverviewDates.date($0.date) }) else { return [] }
        let offset = (calendar.component(.weekday, from: first) + 5) % 7
        let cells: [OverviewStore.DayCount?] = Array(repeating: nil, count: offset) + days.map { $0 }
        return stride(from: 0, to: cells.count, by: 7).map { start in
            let slice = Array(cells[start..<min(start + 7, cells.count)])
            return slice + Array(repeating: nil, count: 7 - slice.count)
        }
    }
}

struct OverviewDailyCard: View {
    let days: [OverviewStore.DayCount]
    @AppStorage("overview.showOverdue") private var showOverdue = true
    @State private var hovered: String?
    @Environment(\.palette) private var t

    var body: some View {
        let c = OverviewColors(t: t)
        OverviewCard(title: String(localized: "每日完成"), subtitle: String(localized: "近 7 天")) {
            if days.isEmpty {
                OverviewEmptyChart()
            } else {
                Toggle("显示逾期", isOn: $showOverdue)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Chart {
                    ForEach(days) { day in
                        BarMark(x: .value("日期", OverviewDates.label(day.date, "EEE")), y: .value("数量", day.completed))
                            .foregroundStyle(by: .value("类型", String(localized: "已完成")))
                            .cornerRadius(4)
                        if showOverdue {
                            BarMark(x: .value("日期", OverviewDates.label(day.date, "EEE")), y: .value("数量", day.overdue))
                                .foregroundStyle(by: .value("类型", String(localized: "逾期")))
                                .cornerRadius(4)
                        }
                    }
                    // 鼠标悬停的那一天：上方显示具体数量（与专注时长相同）。
                    if let hovered, let day = days.first(where: { OverviewDates.label($0.date, "EEE") == hovered }) {
                        RuleMark(x: .value("日期", hovered))
                            .foregroundStyle(.clear)
                            .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                                OverviewHoverBubble(
                                    title: OverviewDates.label(day.date, String(localized: "M月d日 EEE")),
                                    lines: [String(localized: "完成 \(day.completed) 项")]
                                        + (showOverdue ? [String(localized: "逾期 \(day.overdue) 项")] : []))
                            }
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                guard case .active(let location) = phase, let frame = proxy.plotFrame,
                                      let label: String = proxy.value(atX: location.x - geometry[frame].origin.x) else {
                                    hovered = nil
                                    return
                                }
                                hovered = label
                            }
                    }
                }
                .chartForegroundStyleScale([String(localized: "已完成"): c.completed, String(localized: "逾期"): c.overdue])
                // 坐标范围始终包含逾期，开关「显示逾期」时坐标系不缩放。
                .chartYScale(domain: 0...Double(max(1, days.map { $0.completed + $0.overdue }.max() ?? 1)))
                .chartLegend(.visible)
                .frame(height: 200)
            }
        }
    }
}

struct OverviewMonthlyCard: View {
    let months: [OverviewStore.MonthCount]
    /// 每月的超前、提前完成数（Mac 端推算，键为月初）。
    var timings: [String: [CompletionTiming: Int]] = [:]
    @State private var hovered: String?
    @Environment(\.palette) private var t

    /// 悬停气泡：这个月的各项数量。
    static func hoverLines(_ month: OverviewStore.MonthCount, timings: [CompletionTiming: Int]) -> [String] {
        [String(localized: "任务总数 \(month.total)"), String(localized: "已完成 \(month.completed)"),
         String(localized: "逾期完成 \(month.overdueCompleted)"), String(localized: "超前完成 \(timings[.ahead] ?? 0)"),
         String(localized: "提前完成 \(timings[.early] ?? 0)")]
    }

    var body: some View {
        let c = OverviewColors(t: t)
        OverviewCard(title: String(localized: "每月趋势"), subtitle: String(localized: "近 12 个月")) {
            if months.isEmpty {
                OverviewEmptyChart()
            } else {
                Chart {
                    ForEach(months) { month in
                        let label = OverviewDates.label(month.monthStart, String(localized: "M月"))
                        LineMark(x: .value("月份", label), y: .value("数量", month.total))
                            .foregroundStyle(by: .value("类型", String(localized: "任务总数")))
                            .symbol(.circle)
                        LineMark(x: .value("月份", label), y: .value("数量", month.completed))
                            .foregroundStyle(by: .value("类型", String(localized: "已完成")))
                            .symbol(.circle)
                        LineMark(x: .value("月份", label), y: .value("数量", month.overdueCompleted))
                            .foregroundStyle(by: .value("类型", String(localized: "逾期完成")))
                            .symbol(.circle)
                        LineMark(x: .value("月份", label), y: .value("数量", timings[month.monthStart]?[.ahead] ?? 0))
                            .foregroundStyle(by: .value("类型", String(localized: "超前完成")))
                            .symbol(.circle)
                        LineMark(x: .value("月份", label), y: .value("数量", timings[month.monthStart]?[.early] ?? 0))
                            .foregroundStyle(by: .value("类型", String(localized: "提前完成")))
                            .symbol(.circle)
                    }
                    // 鼠标悬停的月份：竖线标出，上方显示这个月的具体数量。
                    if let hovered, let month = months.first(where: { OverviewDates.label($0.monthStart, String(localized: "M月")) == hovered }) {
                        RuleMark(x: .value("月份", hovered))
                            .foregroundStyle(t.onSurfaceVariant.opacity(0.35))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .annotation(position: .trailing, alignment: .center, spacing: 6,
                                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                                OverviewHoverBubble(title: OverviewDates.label(month.monthStart, String(localized: "yyyy年M月")),
                                                    lines: Self.hoverLines(month, timings: timings[month.monthStart] ?? [:]))
                            }
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                guard case .active(let location) = phase, let frame = proxy.plotFrame,
                                      let label: String = proxy.value(atX: location.x - geometry[frame].origin.x) else {
                                    hovered = nil
                                    return
                                }
                                hovered = label
                            }
                    }
                }
                .chartForegroundStyleScale([String(localized: "任务总数"): c.pending, String(localized: "已完成"): c.completed, String(localized: "逾期完成"): c.overdue,
                                            String(localized: "超前完成"): IndicatorStatus.completedAhead.solid(t),
                                            String(localized: "提前完成"): IndicatorStatus.completedEarly.solid(t)])
                .frame(height: 200)
            }
        }
    }
}

struct OverviewWeeklyCard: View {
    let weeks: [OverviewStore.DayCount]
    @Environment(\.palette) private var t

    var body: some View {
        OverviewCard(title: String(localized: "近 4 周完成")) {
            if weeks.isEmpty {
                OverviewEmptyChart()
            } else {
                Chart(weeks.suffix(4)) { week in
                    BarMark(x: .value("周", OverviewDates.label(week.date, "M/d")), y: .value("完成", week.completed),
                            width: .ratio(0.38))
                        .foregroundStyle(t.primary.gradient)
                        .cornerRadius(6)
                        .annotation(position: .top) {
                            Text("\(week.completed)").font(.caption).foregroundStyle(t.onSurfaceVariant)
                        }
                }
                .frame(height: 160)
            }
        }
    }
}

// MARK: - 月度

/// 专注时长柱状图（每日或每月）。
struct OverviewFocusBarsCard: View {
    enum Unit { case day, month }
    let points: [OverviewStore.FocusPoint]
    var subtitle: String
    var unit: Unit = .day
    @State private var hovered: OverviewStore.FocusPoint?
    @Environment(\.palette) private var t

    var body: some View {
        let total = points.map(\.seconds).reduce(0, +)
        let average = FocusTexts.dailyAverage(points, byMonth: unit == .month)
        OverviewCard(title: String(localized: "专注时长"), subtitle: total > 0
                     ? String(localized: "\(subtitle) · 合计 \(FocusTexts.duration(total)) · 日均 \(FocusTexts.duration(average))") : subtitle) {
            if total == 0 {
                OverviewEmptyChart(text: String(localized: "这段时间没有专注"))
            } else {
                let stride = max(1, Int((Double(points.count) / 6).rounded(.up)))
                Chart {
                    ForEach(points) { point in
                        BarMark(x: .value("日期", OverviewDates.date(point.start) ?? Date(), unit: unit == .day ? .day : .month),
                                y: .value("分钟", Double(point.seconds) / 60))
                            .foregroundStyle(OverviewColors(t: t).focus.gradient)
                            .opacity(hovered == nil || hovered == point ? 1 : 0.45)
                            .cornerRadius(3)
                    }
                    // 鼠标悬停的柱子：上方显示具体时长。
                    if let hovered, let date = OverviewDates.date(hovered.start) {
                        RuleMark(x: .value("日期", date, unit: unit == .day ? .day : .month))
                            .foregroundStyle(.clear)
                            .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                                OverviewHoverBubble(
                                    title: OverviewDates.label(hovered.start, unit == .day ? String(localized: "M月d日") : String(localized: "yyyy年M月")),
                                    lines: hovered.hoverLines)
                            }
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                guard case .active(let location) = phase, let frame = proxy.plotFrame,
                                      let date: Date = proxy.value(atX: location.x - geometry[frame].origin.x) else {
                                    hovered = nil
                                    return
                                }
                                let calendar = Calendar.current
                                hovered = points.first { point in
                                    guard let start = OverviewDates.date(point.start) else { return false }
                                    return unit == .day ? calendar.isDate(start, inSameDayAs: date)
                                        : calendar.isDate(start, equalTo: date, toGranularity: .month)
                                }
                            }
                    }
                }
                .focusYAxis(points)
                .chartXAxis {
                    AxisMarks(values: .stride(by: unit == .day ? .day : .month, count: stride)) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let date = value.as(Date.self) {
                                let calendar = Calendar.current
                                Text(verbatim: unit == .day
                                     ? "\(calendar.component(.month, from: date))/\(calendar.component(.day, from: date))"
                                     : String(localized: "\(calendar.component(.month, from: date))月"))
                            }
                        }
                    }
                }
                .frame(height: 160)
            }
        }
    }
}

/// 总览「近期趋势」：最近 7 天每天完成数，超前、提前完成在柱内分段显示。
struct OverviewRecentTimingChart: View {
    let days: [OverviewStore.DayCount]
    var timings: [String: [CompletionTiming: Int]] = [:]
    @Environment(\.palette) private var t

    private struct Segment: Identifiable {
        let date: String
        let kind: String
        let count: Int
        var id: String { date + kind }
    }

    var body: some View {
        let segments = days.flatMap { day -> [Segment] in
            let ahead = min(day.completed, timings[day.date]?[.ahead] ?? 0)
            let early = min(day.completed - ahead, timings[day.date]?[.early] ?? 0)
            return [Segment(date: day.date, kind: String(localized: "已完成"), count: day.completed - ahead - early),
                    Segment(date: day.date, kind: String(localized: "提前完成"), count: early),
                    Segment(date: day.date, kind: String(localized: "超前完成"), count: ahead)]
        }
        Chart(segments) { segment in
            BarMark(x: .value("日期", OverviewDates.label(segment.date, "E")), y: .value("完成", segment.count))
                .foregroundStyle(by: .value("类型", segment.kind))
                .cornerRadius(3)
        }
        .chartForegroundStyleScale([String(localized: "已完成"): OverviewColors(t: t).completed,
                                    String(localized: "提前完成"): IndicatorStatus.completedEarly.solid(t),
                                    String(localized: "超前完成"): IndicatorStatus.completedAhead.solid(t)])
        .chartLegend(position: .bottom, spacing: 6)
        .frame(height: 120)
    }
}
