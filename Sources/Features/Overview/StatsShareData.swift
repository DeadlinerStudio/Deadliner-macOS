import Foundation

/// 「任务统计」分享卡片的数据：由当前的时间范围生成，只有数字，不含任务标题。
struct StatsShareData: Equatable, Identifiable {
    /// 完成活动：按天（所选月、近 30 天、本年、自定义），或按月（全部时间：近 12 个月）。
    enum Activity: Equatable {
        case days([OverviewStore.DayCount])
        case months([OverviewStore.MonthCount])
    }

    /// 完成活动的画法，随范围长短变化。
    enum ActivityShape: Equatable {
        /// 不超过 6 周：日历格（每行一周）。
        case calendar
        /// 不超过 400 天（例如本年）：每行一个月、每格一天。
        case monthRows
        /// 更长：每行一年、每格一个月。
        case yearRows
        /// 全部时间：近 12 个月的柱状图。
        case monthBars
    }

    var title: String
    var span: String
    /// 这段时间完成的任务（按完成日期，与完成活动一致；全部时间为所有已完成的任务）。
    var completed: Int
    /// 截止在这段时间内的任务（全部时间为所有任务）。
    var total: Int
    /// 百分数（0～100），与 Core 一致。
    var completionRate: Double
    var overdue: Int
    var pending: Int
    var abandoned: Int
    var averageCompletionMinutes: Int?
    var mostActivePeriod: OverviewStore.Period?
    /// 与前一个等长时段的比较（全部时间没有）。
    var comparisonLabel: String?
    var previousCompletionRate: Double?
    var previousOverdue: Int?
    var activity: Activity
    var periods: [OverviewStore.PeriodCount]
    var timing: [CompletionTiming: Int]
    var focusSeconds = 0
    var focusSessions = 0
    /// 专注按分类的时长，从多到少（最多 12 类，再多合并成「其他」）。
    var focusSlices: [FocusSlice] = []
    var isAllTime = false
    /// 今天（`yyyy-MM-dd`）：之后的日子不计入天数统计。
    var today: String
    /// 「生成于 2026年12月7日」。
    var generated: String

    var id: String { "\(title)|\(span)|\(generated)" }

    /// 一个分类的专注时长；`isOther` 为合并后的「其他」。
    struct FocusSlice: Equatable, Identifiable {
        let title: String
        let seconds: Int
        var isOther = false
        var id: String { isOther ? "\u{1}other" : title }
    }

    // MARK: 生成

    /// 有起止日期的范围（所选月、近 30 天、本年、自定义）。`end` 为最后一天（包含）。
    static func range(scope: OverviewScope, start: Date, end: Date, review: OverviewStore.MonthReview,
                      distribution: OverviewStore.History, periods: [OverviewStore.PeriodCount],
                      timing: [CompletionTiming: Int], focus: OverviewStore.FocusRange?, now: Date = Date()) -> StatsShareData {
        let today = OverviewPeriod.key(now)
        let comparison = scope == .last30Days ? String(localized: "较前 30 天") : String(localized: "较前一时段")
        let days = review.daily
        return StatsShareData(
            title: title(scope: scope, start: start, end: end, now: now),
            span: scope == .custom ? String(localized: "共 \(days.count) 天") : span(start, end),
            completed: days.filter { $0.date <= today }.reduce(0) { $0 + $1.completed },
            total: review.totalTasks,
            completionRate: review.completionRate,
            overdue: review.overdueTasks,
            pending: distribution.onTime,
            abandoned: distribution.abandoned,
            averageCompletionMinutes: review.averageCompletionMinutes,
            mostActivePeriod: review.mostActivePeriod,
            comparisonLabel: comparison,
            // 前一时段没有任务时完成率无从比较（否则会写成「+81%」）。
            previousCompletionRate: review.previousTotalTasks > 0 ? review.previousCompletionRate : nil,
            previousOverdue: review.previousOverdueTasks,
            activity: .days(days),
            periods: periods,
            timing: timing,
            focusSeconds: focus?.totalSeconds ?? 0,
            focusSessions: focus?.sessions ?? 0,
            focusSlices: (focus?.shownCategories ?? []).map { FocusSlice(title: $0.title, seconds: $0.seconds, isOther: $0.isOther) },
            today: today,
            generated: generatedText(now)
        )
    }

    /// 全部时间：历史统计、完成时间分布与近 12 个月。
    static func allTime(history: OverviewStore.History, periods: [OverviewStore.PeriodCount],
                        monthly: [OverviewStore.MonthCount], timing: [CompletionTiming: Int], now: Date = Date()) -> StatsShareData {
        let busiest = periods.filter { $0.count > 0 }.max { $0.count < $1.count }
        return StatsShareData(
            title: String(localized: "全部时间"),
            span: String(localized: "截至 \(OverviewDates.label(OverviewPeriod.key(now), String(localized: "yyyy年M月d日")))"),
            completed: history.completed,
            total: history.total,
            completionRate: history.total > 0 ? Double(history.completed) / Double(history.total) * 100 : 0,
            overdue: history.overdue,
            pending: history.onTime,
            abandoned: history.abandoned,
            mostActivePeriod: busiest?.period,
            activity: .months(monthly),
            periods: periods,
            timing: timing,
            isAllTime: true,
            today: OverviewPeriod.key(now),
            generated: generatedText(now)
        )
    }

    /// 卡片的大标题：「2026年11月」「近 30 天」「2026年」「5月1日 – 6月2日」。
    static func title(scope: OverviewScope, start: Date, end: Date, now: Date) -> String {
        let key = OverviewPeriod.key(start)
        switch scope {
        case .selectedMonth: return OverviewDates.label(key, String(localized: "yyyy年M月"))
        case .last30Days: return String(localized: "近 30 天")
        case .thisYear: return OverviewDates.label(key, String(localized: "yyyy年"))
        case .allTime: return String(localized: "全部时间")
        case .custom:
            let calendar = OverviewPeriod.calendar
            let year = calendar.component(.year, from: now)
            let thisYear = calendar.component(.year, from: start) == year && calendar.component(.year, from: end) == year
            let format = thisYear ? String(localized: "M月d日") : String(localized: "yyyy年M月d日")
            return "\(OverviewDates.label(key, format)) – \(OverviewDates.label(OverviewPeriod.key(end), format))"
        }
    }

    /// 「2026年11月1日 – 11月30日」；跨年时两边都带年份。
    static func span(_ start: Date, _ end: Date) -> String {
        let calendar = OverviewPeriod.calendar
        let sameYear = calendar.component(.year, from: start) == calendar.component(.year, from: end)
        let from = OverviewDates.label(OverviewPeriod.key(start), String(localized: "yyyy年M月d日"))
        let to = OverviewDates.label(OverviewPeriod.key(end), sameYear ? String(localized: "M月d日") : String(localized: "yyyy年M月d日"))
        return "\(from) – \(to)"
    }

    private static func generatedText(_ now: Date) -> String {
        String(localized: "生成于 \(OverviewDates.label(OverviewPeriod.key(now), String(localized: "yyyy年M月d日")))")
    }

    // MARK: 推算

    /// 到今天为止的每一天（不含未来的空白日）。
    var elapsedDays: [OverviewStore.DayCount] {
        guard case .days(let days) = activity else { return [] }
        return days.filter { $0.date <= today }
    }

    /// 有完成任务的天数。
    var activeDays: Int { elapsedDays.filter { $0.completed > 0 }.count }

    /// 最长连续有完成任务的天数。
    var longestStreak: Int {
        var best = 0, run = 0
        for day in elapsedDays {
            run = day.completed > 0 ? run + 1 : 0
            best = max(best, run)
        }
        return best
    }

    /// 平均每天完成（到今天为止）。
    var dailyAverage: Double {
        let days = elapsedDays
        return days.isEmpty ? 0 : Double(days.reduce(0) { $0 + $1.completed }) / Double(days.count)
    }

    /// 完成最多的一天。
    var bestDay: OverviewStore.DayCount? {
        elapsedDays.filter { $0.completed > 0 }.max { $0.completed < $1.completed }
    }

    /// 完成最多的一个月（全部时间）。
    var bestMonth: OverviewStore.MonthCount? {
        guard case .months(let months) = activity else { return nil }
        return months.filter { $0.completed > 0 }.max { $0.completed < $1.completed }
    }

    /// 近 12 个月平均每月完成（全部时间）。
    var monthlyAverage: Double {
        guard case .months(let months) = activity, !months.isEmpty else { return 0 }
        return Double(months.reduce(0) { $0 + $1.completed }) / Double(months.count)
    }

    var activityShape: ActivityShape {
        switch activity {
        case .months: .monthBars
        case .days(let days): days.count <= 42 ? .calendar : days.count <= 400 ? .monthRows : .yearRows
        }
    }

    /// 完成率与前一时段的差（百分点），例如「+8%」；没有变化或没有比较时为 nil。
    var completionRateDelta: String? {
        previousCompletionRate.flatMap { OverviewMetricsCard.pointDelta(completionRate - $0) }
    }

    /// 逾期与前一时段的差，例如「-2」；没有变化或没有比较时为 nil。
    var overdueDelta: String? {
        guard let previousOverdue, overdue != previousOverdue else { return nil }
        let delta = overdue - previousOverdue
        return delta > 0 ? "+\(delta)" : "\(delta)"
    }

    /// 完成时机里有数据的总数。
    var timingTotal: Int { CompletionTiming.allCases.reduce(0) { $0 + (timing[$1] ?? 0) } }

    /// 颜色深浅：0 为没有完成，其余按最多那天（月）分四档（0.25、0.5、0.75、1）。
    static func level(_ count: Int, peak: Int) -> Double {
        guard count > 0, peak > 0 else { return 0 }
        return (4 * Double(count) / Double(peak)).rounded(.up) / 4
    }
}
