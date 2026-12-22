import SwiftUI

/// 专注页：今天 / 本周 / 本月 / 累计 四个汇总块与任务、习惯的比例，近 7 天每天的时长，时间投入排行，下面按日期列出全部专注记录。
/// 点一条记录查看详情，在详情或右键菜单里可以调整时长（只能改短）或删除，与手机的专注管理一致。
struct FocusView: View {
    let store: FocusStore
    @State private var allocation: FocusStore.Allocation?
    @State private var history: FocusStore.History?
    @State private var limit = FocusStore.pageSize
    @State private var route: FocusRoute?
    @Environment(\.focusTimer) private var timer

    var body: some View {
        FocusContent(
            today: store.today, thisWeek: store.thisWeek, thisMonth: store.thisMonth, allTime: store.allTime,
            recentDays: store.recentDays, allocation: allocation, history: history, loadError: store.loadError,
            onRetry: store.retry, onLoadMore: { limit = $0 },
            onOpen: { route = $0 }
        )
        .topAtmosphere(Color(hex: 0x10B981))
        .navigationTitle("专注")
        .navigationSubtitle("点一条记录可以查看详情、调整时长或删除")
        .toolbar { if let timer { ToolbarItem { FocusStartButton(timer: timer) } } }
        .task(id: store.version) {
            if let latest = await store.allocation(), !_Concurrency.Task.isCancelled { allocation = latest }
        }
        .task(id: FocusHistoryRequest(version: store.version, limit: limit)) {
            if let latest = await store.history(limit: limit), !_Concurrency.Task.isCancelled { history = latest }
        }
        .focusSheets($route)
    }
}

/// 不依赖 Core 的页面主体，便于截图测试。
/// 系统的分组表单会一次建好所有行，几百条记录就会卡住界面，所以用惰性列表加同样外观的分组块。
struct FocusContent: View {
    let today: FocusStore.Summary
    let thisWeek: FocusStore.Summary
    let thisMonth: FocusStore.Summary
    let allTime: FocusStore.Summary
    var recentDays: [OverviewStore.FocusPoint] = []
    let allocation: FocusStore.Allocation?
    let history: FocusStore.History?
    var loadError: String?
    var onRetry: () -> Void = {}
    var onLoadMore: (Int) -> Void = { _ in }
    var onOpen: (FocusRoute) -> Void = { _ in }
    @Environment(\.palette) private var t

    var body: some View {
        ScrollView {
            // 只有记录列表是惰性的：上面几块很高，放在一起会让系统把没建好的行也估得很高，滚动条不准。
            VStack(alignment: .leading, spacing: 0) {
                FocusBlock {
                    VStack(spacing: 12) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 10)], spacing: 10) {
                            tile(String(localized: "今天"), today, tint: t.primary)
                            tile(String(localized: "本周"), thisWeek, tint: Color(hex: 0x10B981), days: FocusTexts.elapsedDays(in: .weekOfYear))
                            tile(String(localized: "本月"), thisMonth, tint: Color(hex: 0xF59E0B), days: FocusTexts.elapsedDays(in: .month))
                            tile(String(localized: "累计"), allTime, tint: Color(hex: 0x8B5CF6))
                        }
                        if allTime.totalSeconds > 0 { FocusSplitRow(summary: allTime) }
                    }
                    .padding(.horizontal, FocusBlockLayout.inset)
                    .padding(.vertical, 12)
                }
                .padding(.bottom, FocusBlockLayout.spacing)
                if recentDays.contains(where: { $0.seconds > 0 }) {
                    recentChart.padding(.bottom, FocusBlockLayout.spacing)
                }
                if let allocation, allocation.totalSeconds > 0 {
                    FocusAllocationBlock(allocation: allocation, onOpen: onOpen)
                        .padding(.bottom, FocusBlockLayout.spacing)
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    FocusHistoryList(history: history, loadError: loadError, onRetry: onRetry, onLoadMore: onLoadMore, onOpen: onOpen)
                }
            }
            .readableWidth(720)
            .padding(.horizontal, 20)
            .padding(.vertical, 20)
        }
    }

    /// 近 7 天每天的专注时长；悬停某一天能看到任务和习惯各多少。
    private var recentChart: some View {
        let total = recentDays.reduce(0) { $0 + $1.seconds }
        return FocusBlock(title: OverviewFocusSpan.days.title) {
            Text("\(OverviewFocusSpan.days.subtitle) · 合计 \(FocusTexts.duration(total)) · 日均 \(FocusTexts.duration(OverviewFocusSpan.days.dailyAverage(recentDays)))")
                .font(.callout).foregroundStyle(t.onSurfaceVariant)
                .multilineTextAlignment(.trailing)
        } content: {
            OverviewFocusTrendChart(points: recentDays, span: .days)
                .frame(height: 150)
                .padding(.horizontal, FocusBlockLayout.inset + 4)
                .padding(.vertical, 14)
        }
    }

    /// 四块的行数固定，高度一致：标题、总时长、专注次数一行、平均一行。
    /// `days` 不为 nil 时第二行是日均（按这段时间到今天为止的天数）；今天与累计没有日均，显示平均每次的时长。
    private func tile(_ title: String, _ summary: FocusStore.Summary, tint: Color, days: Int? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(tint)
            Text(FocusTexts.duration(summary.totalSeconds))
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(t.onSurface)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(summary.sessionCount) 次专注")
                Text(FocusTexts.tileAverage(summary, days: days))
            }
            .font(.system(size: 12))
            .foregroundStyle(t.onSurfaceVariant)
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 18)
        .background(t.groupBg, in: RoundedRectangle(cornerRadius: MiuixRadius.group, style: .continuous))
    }
}

enum FocusTexts {
    /// 本周（周一开始）或本月到今天为止的天数，含今天。
    static func elapsedDays(in component: Calendar.Component, now: Date = Date()) -> Int {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        guard let start = calendar.dateInterval(of: component, for: now)?.start else { return 1 }
        return (calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: now)).day ?? 0) + 1
    }

    /// 专注汇总块的第二行：有天数时为日均，否则为平均每次（没有专注时为「—」）。
    static func tileAverage(_ summary: FocusStore.Summary, days: Int?) -> String {
        if let days { return String(localized: "日均 \(duration(summary.totalSeconds / max(1, days)))") }
        guard summary.sessionCount > 0 else { return String(localized: "平均每次 —") }
        return String(localized: "平均每次 \(duration(summary.totalSeconds / summary.sessionCount))")
    }

    /// 每日平均专注：总时长除以范围内到今天为止的天数（未来的日子不计入）。
    /// `byMonth` 时每个点是一个月，按该月到今天为止的天数计算。
    static func dailyAverage(_ points: [OverviewStore.FocusPoint], byMonth: Bool = false, now: Date = Date()) -> Int {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        var days = 0
        var total = 0
        for point in points {
            guard let start = OverviewDates.date(point.start), start <= today else { continue }
            total += point.seconds
            if byMonth {
                let end = min(calendar.date(byAdding: .month, value: 1, to: start) ?? start,
                              calendar.date(byAdding: .day, value: 1, to: today) ?? today)
                days += max(1, calendar.dateComponents([.day], from: start, to: end).day ?? 1)
            } else {
                days += 1
            }
        }
        return days > 0 ? total / days : 0
    }

    /// 菜单栏用的短格式，例如「1h20」「45m」。
    static func compact(_ seconds: Int) -> String {
        let minutes = seconds / 60
        if minutes >= 60 { return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h\(minutes % 60)" }
        return "\(minutes)m"
    }

    /// 纵轴刻度（分钟），从 0 开始，最后一个不小于最大值。
    static func axisMinutes(max seconds: Int) -> [Double] {
        let top = Double(seconds) / 60
        let step = [1, 5, 10, 15, 30, 60, 120, 240, 360, 720].first { top <= $0 * 4 } ?? (top / 4 / 1440).rounded(.up) * 1440
        return Array(stride(from: 0, through: Swift.max(1, (top / step).rounded(.up)) * step, by: step))
    }

    static func duration(_ seconds: Int) -> String {
        let minutes = seconds / 60
        if minutes >= 60 { return minutes % 60 == 0 ? String(localized: "\(minutes / 60)小时") : String(localized: "\(minutes / 60)小时\(minutes % 60)分") }
        if minutes > 0 { return String(localized: "\(minutes)分钟") }
        return String(localized: "\(seconds)秒")
    }

    /// 精确到秒，例如「1小时5分9秒」。
    static func exact(_ seconds: Int) -> String {
        let (h, m, s) = (seconds / 3600, seconds % 3600 / 60, seconds % 60)
        if h > 0 { return String(localized: "\(h)小时\(m)分\(s)秒") }
        return m > 0 ? String(localized: "\(m)分\(s)秒") : duration(s)
    }

    /// 占比；有投入但不到 1% 时不写成 0%。
    static func share(_ seconds: Int, of total: Int) -> String {
        let percent = total > 0 ? Int((Double(seconds) / Double(total) * 100).rounded()) : 0
        return percent == 0 && seconds > 0 ? "<1%" : "\(percent)%"
    }

    /// 时长或占比后面加上专注次数，例如「1小时25分 · 3 次」。
    static func counted(_ text: String, _ count: Int) -> String {
        count == 1 ? String(localized: "\(text) · 1 次") : String(localized: "\(text) · \(count) 次")
    }

    static func timeRange(_ session: FocusStore.Session) -> String? {
        guard let start = session.startedAt else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        guard let end = session.endedAt else { return formatter.string(from: start) }
        return "\(formatter.string(from: start))–\(formatter.string(from: end))"
    }

    /// 记录的日期标题；`raw` 是 Core 给出的本地日期（`yyyy-MM-dd`）。
    static func dayTitle(_ raw: String) -> String { HabitDates.date(raw).map(dayTitle) ?? raw }

    static func dayTitle(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return String(localized: "今天") }
        if calendar.isDateInYesterday(date) { return String(localized: "昨天") }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: Date())
        let formatter = DateFormatter()
        formatter.locale = AppLanguage.locale
        formatter.dateFormat = sameYear ? String(localized: "M月d日") : String(localized: "yyyy年M月d日")
        return formatter.string(from: date)
    }

    static func completion(_ kind: String) -> String? {
        switch kind {
        case "FOCUS_AND_TASK_COMPLETED": String(localized: "完成了任务")
        case "FOCUS_AND_HABIT_RECORDED": String(localized: "记录了习惯")
        case "COUNTDOWN_ELAPSED": String(localized: "倒计时结束")
        default: nil
        }
    }

    /// 详情里的结束原因。
    static func endReason(_ session: FocusStore.Session) -> String {
        switch session.completionKind {
        case "FOCUS_AND_TASK_COMPLETED": String(localized: "结束时完成了任务")
        case "FOCUS_AND_HABIT_RECORDED": String(localized: "结束时打了卡")
        case "COUNTDOWN_ELAPSED": String(localized: "倒计时结束")
        case "FOCUS_AND_TASK_CHANGED", "TASK_BECAME_INACTIVE": String(localized: "任务状态改变，计时随之结束")
        case "HABIT_BECAME_INACTIVE": String(localized: "习惯状态改变，计时随之结束")
        default: String(localized: "手动结束")
        }
    }
}

extension FocusStore.Session {
    var displayTitle: String { title.isEmpty ? String(localized: "（未命名）") : title }
}

extension FocusStore.TargetStatus {
    var title: String {
        switch self {
        case .active: String(localized: "进行中")
        case .completed: String(localized: "已完成")
        case .archived: String(localized: "已归档")
        case .abandoned: String(localized: "已放弃")
        case .deleted: String(localized: "已删除")
        }
    }

    func color(_ t: DeadlinerPalette) -> Color {
        switch self {
        case .active: IndicatorStatus.undergo.solid(t)
        case .completed: IndicatorStatus.completed.solid(t)
        case .abandoned: IndicatorStatus.abandoned.solid(t)
        case .archived, .deleted: t.onSurfaceVariant
        }
    }
}
