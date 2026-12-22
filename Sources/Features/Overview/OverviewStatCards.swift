import Charts
import SwiftUI

// 概览的统计卡片：今日、时间段、状态分布、指标、时间投入、完成清单、完成时机。

struct OverviewTodayCard: View {
    let today: OverviewStore.Today
    let focusSeconds: Int
    @Environment(\.palette) private var t

    var body: some View {
        let c = OverviewColors(t: t)
        OverviewCard(title: String(localized: "今日概况")) {
            HStack {
                OverviewBigNumber(title: String(localized: "今日完成"), value: "\(today.completed)", tint: c.completed)
                OverviewBigNumber(title: String(localized: "待完成"), value: "\(today.pending)", tint: c.pending)
                OverviewBigNumber(title: String(localized: "今日逾期"), value: "\(today.overdue)", tint: c.overdue)
                OverviewBigNumber(title: String(localized: "已放弃"), value: "\(today.abandoned)", tint: c.abandoned)
                OverviewBigNumber(title: String(localized: "今日专注"), value: FocusTexts.compact(focusSeconds), tint: c.focus)
            }
        }
    }
}

struct OverviewPeriodCard: View {
    let periods: [OverviewStore.PeriodCount]
    @Environment(\.palette) private var t

    var body: some View {
        OverviewCard(title: String(localized: "完成时间分布")) {
            if periods.allSatisfy({ $0.count == 0 }) {
                OverviewEmptyChart(text: String(localized: "暂无已完成数据"))
            } else {
                let peak = max(1, periods.map(\.count).max() ?? 1)
                VStack(spacing: 12) {
                    ForEach(periods) { item in
                        HStack(spacing: 12) {
                            periodColumn.overlay(alignment: .leading) { Text(item.period.title).font(.callout).fixedSize() }
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(t.onSurface.opacity(0.06))
                                    Capsule().fill(t.primary.gradient)
                                        .frame(width: item.count == 0 ? 0 : max(10, proxy.size.width * Double(item.count) / Double(peak)))
                                }
                            }
                            .frame(height: 12)
                            Text("\(item.count)").font(.callout.monospacedDigit()).foregroundStyle(t.onSurfaceVariant)
                                .frame(minWidth: 24, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    /// 时段列：按最宽的时段名定宽（中文两个字，英文 Afternoon），各行的条才能对齐。
    private var periodColumn: some View {
        ZStack { ForEach(periods) { Text($0.period.title).font(.callout).fixedSize() } }
            .hidden()
            .frame(minWidth: 36)
    }
}

struct OverviewHistoryCard: View {
    let history: OverviewStore.History
    var title = String(localized: "历史统计")
    var subtitle: String?
    /// 已完成中超前、提前完成各多少（Mac 端推算）；有值时环图和图例里把它们从「已完成」中分出来。
    var completedTiming: [CompletionTiming: Int]?
    @Environment(\.palette) private var t

    private struct Slice: Identifiable {
        let id: String
        let count: Int
        let color: Color
        var indented = false
    }

    var body: some View {
        let c = OverviewColors(t: t)
        let ahead = min(history.completed, completedTiming?[.ahead] ?? 0)
        let early = min(history.completed - ahead, completedTiming?[.early] ?? 0)
        let splits = completedTiming != nil && ahead + early > 0
        // 环图：已完成拆成超前、提前与其余；图例：「已完成」下面缩进列出超前、提前。
        let sectors: [Slice] = (splits ? [
            Slice(id: String(localized: "超前完成"), count: ahead, color: IndicatorStatus.completedAhead.solid(t)),
            Slice(id: String(localized: "提前完成"), count: early, color: IndicatorStatus.completedEarly.solid(t)),
            Slice(id: String(localized: "已完成"), count: history.completed - ahead - early, color: c.completed),
        ] : [Slice(id: String(localized: "已完成"), count: history.completed, color: c.completed)]) + [
            Slice(id: String(localized: "未完成"), count: history.onTime, color: c.pending),
            Slice(id: String(localized: "逾期"), count: history.overdue, color: c.overdue),
            Slice(id: String(localized: "已放弃"), count: history.abandoned, color: c.abandoned),
        ]
        let legend: [Slice] = [Slice(id: String(localized: "已完成"), count: history.completed, color: c.completed)]
            + (splits ? [
                Slice(id: String(localized: "超前完成"), count: ahead, color: IndicatorStatus.completedAhead.solid(t), indented: true),
                Slice(id: String(localized: "提前完成"), count: early, color: IndicatorStatus.completedEarly.solid(t), indented: true),
            ] : [])
            + sectors.filter { ![String(localized: "已完成"), String(localized: "超前完成"), String(localized: "提前完成")].contains($0.id) }
        OverviewCard(title: title, subtitle: subtitle) {
            if history.total == 0 {
                OverviewEmptyChart()
            } else {
                HStack(spacing: 24) {
                    Chart(sectors) { slice in
                        SectorMark(angle: .value("数量", slice.count), innerRadius: .ratio(0.62), angularInset: 1.5)
                            .foregroundStyle(slice.color)
                            .cornerRadius(4)
                    }
                    .chartBackground { _ in
                        VStack(spacing: 0) {
                            Text("总计").font(.caption).foregroundStyle(t.onSurfaceVariant)
                            Text("\(history.total)").font(.title2.bold())
                        }
                    }
                    .frame(width: 150, height: 150)
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(legend) { slice in
                            HStack(spacing: 8) {
                                Circle().fill(slice.color).frame(width: slice.indented ? 7 : 9, height: slice.indented ? 7 : 9)
                                Text(slice.id).font(slice.indented ? .caption : .callout)
                                    .foregroundStyle(slice.indented ? t.onSurfaceVariant : t.onSurface)
                                Spacer(minLength: 12)
                                Text("\(slice.count)").font((slice.indented ? Font.caption : .callout).monospacedDigit())
                                    .foregroundStyle(t.onSurfaceVariant)
                            }
                            .padding(.leading, slice.indented ? 16 : 0)
                        }
                    }
                    .frame(maxWidth: 220)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

// MARK: - 趋势

struct OverviewMetricsCard: View {
    let review: OverviewStore.MonthReview
    /// 默认显示月份；自定义范围时显示范围。
    var subtitle: String?
    /// 对比的说法：某个月为「较前一月」，自定义范围为「较前一时段」（等长）。
    var comparison = String(localized: "较前一月")
    var emptyText = String(localized: "这个月没有任务")
    /// 卡片顶部的一行说明（例如「较上月同期」）。
    var headline: String?
    @Environment(\.palette) private var t

    var body: some View {
        let c = OverviewColors(t: t)
        let month = subtitle ?? review.monthStart.map { OverviewDates.label($0, String(localized: "yyyy 年 M 月")) }
        OverviewCard(title: String(localized: "数据汇总"), subtitle: month) {
            if let headline {
                Text(headline).font(.callout.weight(.medium)).foregroundStyle(c.completed)
            }
            if review.totalTasks == 0 && review.completedTasks == 0 {
                OverviewEmptyChart(text: emptyText)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                    metric(String(localized: "任务总数"), "\(review.totalTasks)", delta: review.totalTasks - review.previousTotalTasks, tint: c.pending)
                    metric(String(localized: "已完成"), "\(review.completedTasks)", delta: review.completedTasks - review.previousCompletedTasks, tint: c.completed)
                    metric(String(localized: "完成率"), Self.percent(review.completionRate),
                           deltaText: Self.pointDelta(review.completionRate - review.previousCompletionRate), tint: c.completed)
                    metric(String(localized: "逾期"), "\(review.overdueTasks)", delta: review.overdueTasks - review.previousOverdueTasks, tint: c.overdue, lowerIsBetter: true)
                    metric(String(localized: "最活跃时段"), review.mostActivePeriod?.title ?? "—", tint: t.tertiary)
                    metric(String(localized: "平均完成用时"), review.averageCompletionMinutes.map(Self.minutes) ?? "—", tint: t.tertiary)
                }
            }
        }
    }

    private func metric(_ title: String, _ value: String, delta: Int? = nil, deltaText: String? = nil,
                        tint: Color, lowerIsBetter: Bool = false) -> some View {
        let text = deltaText ?? delta.flatMap { $0 == 0 ? nil : ($0 > 0 ? "+\($0)" : "\($0)") }
        let improving = delta.map { lowerIsBetter ? $0 < 0 : $0 > 0 }
        return VStack(alignment: .leading, spacing: 4) {
            // 每行都只占一行，六格一样高；窄窗口里略长的缩小字号。
            Text(title).foregroundStyle(t.onSurfaceVariant)
                .modifier(ShrinkToLine(scale: 0.75)).font(.caption)
            Text(value).foregroundStyle(tint)
                .modifier(ShrinkToLine(scale: 0.75)).font(.system(size: 22, weight: .bold, design: .rounded))
            Text(text.map { "\(comparison) \($0)" } ?? "\u{00A0}")
                .foregroundStyle(improving == false ? t.error : t.onSurfaceVariant)
                // 实在放不下时省掉前面的说法，保留后面的数字。
                .truncationMode(.head)
                .modifier(ShrinkToLine(scale: 0.75)).font(.caption2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// Core 的完成率是百分数（0～100）。
    static func percent(_ rate: Double) -> String { "\(Int(rate.rounded()))%" }

    nonisolated static func pointDelta(_ diff: Double) -> String? {
        let points = Int(diff.rounded())
        return points == 0 ? nil : (points > 0 ? "+\(points)%" : "\(points)%")
    }

    static func minutes(_ value: Int) -> String {
        if value < 60 { return String(localized: "\(value) 分钟") }
        if value < 60 * 24 { return String(format: String(localized: "%.1f 小时"), Double(value) / 60) }
        return String(format: String(localized: "%.1f 天"), Double(value) / 1440)
    }
}

/// 时间投入：专注总时长、次数、活跃天数，以及按分类的分布（与 Android 月度复盘的「时间投入」一致）。
struct OverviewFocusInvestmentCard: View {
    let focus: OverviewStore.FocusRange
    @Environment(\.palette) private var t

    var body: some View {
        let c = OverviewColors(t: t)
        OverviewCard(title: String(localized: "时间投入"), subtitle: String(localized: "专注")) {
            if focus.totalSeconds == 0 {
                OverviewEmptyChart(text: String(localized: "这段时间没有专注"))
            } else {
                HStack {
                    OverviewBigNumber(title: String(localized: "专注时长"), value: FocusTexts.compact(focus.totalSeconds), tint: c.focus)
                    OverviewBigNumber(title: String(localized: "专注次数"), value: "\(focus.sessions)", tint: c.focus)
                    OverviewBigNumber(title: String(localized: "有专注的天数"), value: "\(focus.activeDays)", tint: c.focus)
                    OverviewBigNumber(title: String(localized: "日均专注"), value: FocusTexts.compact(FocusTexts.dailyAverage(focus.daily)), tint: c.focus)
                }
                let categories = focus.shownCategories
                let peak = max(1, categories.map(\.seconds).max() ?? 1)
                VStack(spacing: 10) {
                    ForEach(Array(categories.enumerated()), id: \.offset) { _, item in
                        HStack(spacing: 12) {
                            Text(verbatim: item.title).font(.callout).lineLimit(1).frame(width: 90, alignment: .leading)
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(t.onSurface.opacity(0.06))
                                    Capsule().fill(c.focus.gradient)
                                        .frame(width: max(8, proxy.size.width * Double(item.seconds) / Double(peak)))
                                }
                            }
                            .frame(height: 10)
                            Text(FocusTexts.compact(item.seconds)).font(.callout.monospacedDigit())
                                .foregroundStyle(t.onSurfaceVariant).frame(minWidth: 44, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }
}

struct OverviewTitlesCard: View {
    let review: OverviewStore.MonthReview
    var title: String?
    @Environment(\.palette) private var t

    var body: some View {
        let month = review.monthStart.map { OverviewDates.label($0, String(localized: "M月")) } ?? String(localized: "所选区间")
        OverviewCard(title: title ?? String(localized: "\(month)完成的任务"), subtitle: String(localized: "\(review.completedTitles.count) 个")) {
            FlowLayout(spacing: 6) {
                ForEach(Array(review.completedTitles.enumerated()), id: \.offset) { _, title in
                    Text(verbatim: title)
                        .font(.caption)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(OverviewColors(t: t).completed.opacity(0.14), in: Capsule())
                }
            }
        }
    }
}

/// 完成时机：所选月份 / 区间内完成的任务里，超前、提前、按时、逾期完成各多少。
/// 由开始时间、截止时间和完成时间在 Mac 上推算（手机上不显示），颜色与任务卡片相同，可在设置中自定义。
struct OverviewCompletionTimingCard: View {
    let counts: [CompletionTiming: Int]
    var subtitle: String?
    @Environment(\.palette) private var t

    var body: some View {
        let total = CompletionTiming.allCases.reduce(0) { $0 + (counts[$1] ?? 0) }
        OverviewCard(title: String(localized: "完成时机"), subtitle: subtitle ?? String(localized: "按开始、截止与完成时间推算")) {
            if total == 0 {
                OverviewEmptyChart(text: String(localized: "这段时间没有可比较的已完成任务"))
            } else {
                GeometryReader { proxy in
                    HStack(spacing: 2) {
                        ForEach(CompletionTiming.allCases) { timing in
                            let count = counts[timing] ?? 0
                            if count > 0 {
                                timing.status.solid(t)
                                    .frame(width: max(4, proxy.size.width * CGFloat(count) / CGFloat(total) - 2))
                            }
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 12)
                ForEach(CompletionTiming.allCases) { timing in
                    HStack {
                        Circle().fill(timing.status.solid(t)).frame(width: 9, height: 9)
                        Text(timing.title)
                        Spacer()
                        Text("\(counts[timing] ?? 0)").monospacedDigit().fontWeight(.semibold)
                        Text(Self.percent(counts[timing] ?? 0, of: total))
                            .monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                    }
                    .font(.callout)
                }
                Text("超前：开始前就完成；提前：比截止日早至少一天。没有截止时间的任务只计超前完成。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    static func percent(_ value: Int, of total: Int) -> String {
        total > 0 ? "\(Int((Double(value) / Double(total) * 100).rounded()))%" : "–"
    }
}
