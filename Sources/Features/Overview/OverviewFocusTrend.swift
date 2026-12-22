import Charts
import SwiftUI

// 与任务图成对的专注图：近 7 天、近 4 周、近 12 个月，横轴与旁边的任务图一致。

/// 专注图的范围。
enum OverviewFocusSpan {
    case days, weeks, months

    var title: String {
        switch self {
        case .days: String(localized: "每日专注")
        case .weeks: String(localized: "每周专注")
        case .months: String(localized: "每月专注")
        }
    }

    var subtitle: String {
        switch self {
        case .days: String(localized: "近 7 天")
        case .weeks: String(localized: "近 4 周")
        case .months: String(localized: "近 12 个月")
        }
    }

    /// 横轴文字，与对应的任务图相同。
    func axisLabel(_ start: String) -> String {
        switch self {
        case .days: OverviewDates.label(start, "EEE")
        case .weeks: OverviewDates.label(start, "M/d")
        case .months: OverviewDates.label(start, String(localized: "M月"))
        }
    }

    /// 悬停气泡的标题：哪一天、哪七天或哪个月。
    func hoverTitle(_ start: String) -> String {
        switch self {
        case .days: return OverviewDates.label(start, String(localized: "M月d日 EEE"))
        case .weeks:
            let format = String(localized: "M月d日")
            guard let first = OverviewDates.date(start), let last = Calendar.current.date(byAdding: .day, value: 6, to: first) else { return start }
            return "\(OverviewDates.label(start, format))–\(OverviewDates.label(OverviewPeriod.key(last), format))"
        case .months: return OverviewDates.label(start, String(localized: "yyyy年M月"))
        }
    }

    /// 日均：总时长除以这段时间到今天为止的天数。
    func dailyAverage(_ points: [OverviewStore.FocusPoint]) -> Int {
        switch self {
        case .days: FocusTexts.dailyAverage(points)
        // 每个点是到今天为止连续的 7 天。
        case .weeks: points.isEmpty ? 0 : points.reduce(0) { $0 + $1.seconds } / (points.count * 7)
        case .months: FocusTexts.dailyAverage(points, byMonth: true)
        }
    }
}

struct OverviewFocusTrendCard: View {
    let points: [OverviewStore.FocusPoint]
    let span: OverviewFocusSpan

    var body: some View {
        let total = points.reduce(0) { $0 + $1.seconds }
        OverviewCard(title: span.title, subtitle: total > 0
                     ? String(localized: "\(span.subtitle) · 合计 \(FocusTexts.duration(total)) · 日均 \(FocusTexts.duration(span.dailyAverage(points)))")
                     : span.subtitle) {
            if total == 0 {
                OverviewEmptyChart(text: String(localized: "这段时间没有专注"))
            } else {
                OverviewFocusTrendChart(points: points, span: span).frame(height: span == .weeks ? 160 : 200)
            }
        }
    }
}

extension View {
    /// 专注图的纵轴：按最长的一根柱子取整分钟、整小时的间隔，最多四格。图里的数值以分钟为单位。
    func focusYAxis(_ points: [OverviewStore.FocusPoint]) -> some View {
        let values = FocusTexts.axisMinutes(max: points.map(\.seconds).max() ?? 0)
        return chartYScale(domain: 0...(values.last ?? 1))
            .chartYAxis {
                AxisMarks(values: values) { value in
                    AxisGridLine()
                    AxisValueLabel { if let minutes = value.as(Double.self) { Text(FocusTexts.compact(Int(minutes * 60))) } }
                }
            }
    }
}

struct OverviewFocusTrendChart: View {
    let points: [OverviewStore.FocusPoint]
    let span: OverviewFocusSpan
    /// 截图测试用：直接显示某个柱子的悬停提示。
    @State var hovered: String?
    @Environment(\.palette) private var t

    var body: some View {
        Chart {
            ForEach(points) { point in
                BarMark(x: .value("日期", span.axisLabel(point.start)), y: .value("分钟", Double(point.seconds) / 60),
                        width: span == .weeks ? .ratio(0.38) : .automatic)
                    .foregroundStyle(OverviewColors(t: t).focus.gradient)
                    .opacity(hovered == nil || hovered == span.axisLabel(point.start) ? 1 : 0.45)
                    .cornerRadius(4)
            }
            // 鼠标悬停的柱子：上方显示总时长和任务、习惯各多少（与专注时长图相同）。
            if let hovered, let point = points.first(where: { span.axisLabel($0.start) == hovered }) {
                RuleMark(x: .value("日期", hovered))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        OverviewHoverBubble(title: span.hoverTitle(point.start), lines: point.hoverLines)
                    }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case .active(let location) = phase, let frame = proxy.plotFrame else {
                            hovered = nil
                            return
                        }
                        hovered = proxy.value(atX: location.x - geometry[frame].origin.x)
                    }
            }
        }
        .focusYAxis(points)
    }
}

/// 总览「近期趋势」里的专注：近 7 天的合计和每天的时长。
struct OverviewRecentFocus: View {
    let points: [OverviewStore.FocusPoint]
    @Environment(\.palette) private var t

    var body: some View {
        let total = points.reduce(0) { $0 + $1.seconds }
        HStack(alignment: .firstTextBaseline) {
            Text("专注").font(.subheadline.weight(.semibold))
            Spacer()
            Text(total > 0 ? "合计 \(FocusTexts.duration(total))" : "这段时间没有专注")
                .font(.caption).foregroundStyle(t.onSurfaceVariant)
        }
        if total > 0 { OverviewFocusTrendChart(points: points, span: .days).frame(height: 100) }
    }
}
