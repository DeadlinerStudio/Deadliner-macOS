import SwiftUI
import Charts

/// 概览的分区。原始值保存在设置里（`overview.desktop.tab`），与界面语言无关。
enum OverviewTab: String, CaseIterable, Identifiable {
    case dashboard, tasks, trends, review
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dashboard: String(localized: "总览")
        case .tasks: String(localized: "任务统计")
        case .trends: String(localized: "趋势分析")
        case .review: String(localized: "月度复盘")
        }
    }
}

/// 任务统计的时间范围。
enum OverviewScope: String, CaseIterable, Identifiable {
    case selectedMonth, last30Days, thisYear, custom, allTime
    var id: String { rawValue }
    var title: String {
        switch self {
        case .selectedMonth: String(localized: "所选月")
        case .last30Days: String(localized: "近30天")
        case .thisYear: String(localized: "本年")
        case .custom: String(localized: "自定义")
        case .allTime: String(localized: "全部时间")
        }
    }
}

/// 「全部时间」下可排序的卡片（顺序保存在 `overview.desktop.taskOrder`）。
enum OverviewTaskCard: String, CaseIterable, Identifiable {
    case today, timeOfDay, history
    var id: String { rawValue }
    var title: String {
        switch self {
        case .today: String(localized: "今日概况")
        case .timeOfDay: String(localized: "完成时间分布")
        case .history: String(localized: "历史统计")
        }
    }
}

/// 趋势分析中可排序的卡片（顺序保存在 `overview.desktop.trendOrder`）。
enum OverviewTrendCard: String, CaseIterable, Identifiable {
    case annual, daily, monthly, weekly, focus
    var id: String { rawValue }
    var title: String {
        switch self {
        case .annual: String(localized: "年度贡献")
        case .daily: String(localized: "每日完成")
        case .monthly: String(localized: "每月趋势")
        case .weekly: String(localized: "每周完成")
        case .focus: String(localized: "专注时长")
        }
    }
}

/// 概览设置的保存与读取。
enum OverviewStorage {
    static let tabKey = "overview.desktop.tab"
    static let taskOrderKey = "overview.desktop.taskOrder"
    static let trendOrderKey = "overview.desktop.trendOrder"

    /// 保存的顺序（逗号分隔）：去掉不认识的项，缺少的按默认顺序补在后面。
    static func order<Card: RawRepresentable & CaseIterable>(_ raw: String) -> [Card] where Card.RawValue == String {
        var saved: [Card] = []
        for card in raw.components(separatedBy: ",").compactMap(Card.init(rawValue:)) where !saved.contains(where: { $0.rawValue == card.rawValue }) {
            saved.append(card)
        }
        return saved + Card.allCases.filter { card in !saved.contains { $0.rawValue == card.rawValue } }
    }

    static func raw<Card: RawRepresentable>(_ order: [Card]) -> String where Card.RawValue == String {
        order.map(\.rawValue).joined(separator: ",")
    }

    /// 早期版本用中文名作标识；启动时换成英文标识，保留用户选过的分区与卡片顺序。
    static func migrate(_ defaults: UserDefaults = .standard) {
        let names: [String: String] = [
            "总览": OverviewTab.dashboard.rawValue, "任务统计": OverviewTab.tasks.rawValue,
            "趋势分析": OverviewTab.trends.rawValue, "月度复盘": OverviewTab.review.rawValue,
            "今日概况": OverviewTaskCard.today.rawValue, "完成时间分布": OverviewTaskCard.timeOfDay.rawValue,
            "历史统计": OverviewTaskCard.history.rawValue,
            "年度贡献": OverviewTrendCard.annual.rawValue, "每日完成": OverviewTrendCard.daily.rawValue,
            "每月趋势": OverviewTrendCard.monthly.rawValue, "每周完成": OverviewTrendCard.weekly.rawValue,
            "专注时长": OverviewTrendCard.focus.rawValue,
        ]
        if let tab = defaults.string(forKey: tabKey), let migrated = names[tab] { defaults.set(migrated, forKey: tabKey) }
        for key in [taskOrderKey, trendOrderKey] {
            guard let raw = defaults.string(forKey: key) else { continue }
            let items = raw.components(separatedBy: ",")
            guard items.contains(where: { names[$0] != nil }) else { continue }
            defaults.set(items.map { names[$0] ?? $0 }.joined(separator: ","), forKey: key)
        }
    }
}

struct OverviewWorkbench: View {
    let store: OverviewStore
    @AppStorage(OverviewStorage.tabKey) private var tab = OverviewTab.dashboard
    @State private var selectedMonth = OverviewPeriod.month()
    @State private var scope = OverviewScope.selectedMonth
    @AppStorage(OverviewStorage.taskOrderKey) private var taskOrderRaw = ""
    @State private var start = OverviewPeriod.month()
    @State private var end = Date()
    @State private var draftStart = OverviewPeriod.month()
    @State private var draftEnd = Date()
    @State private var rangeError: String?
    @State private var insight = MonthlyInsightStore.shared
    @State private var sharing: StatsShareData?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.palette) private var t

    var body: some View {
        GeometryReader { proxy in
            let columns = proxy.size.width >= 1200 ? 3 : proxy.size.width >= 850 ? 2 : 1
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch tab {
                        case .dashboard: dashboard(columns: columns)
                        case .tasks: tasks(columns: columns)
                        case .trends: OverviewTrendWorkspace(store: store, columns: columns)
                        case .review: OverviewReviewWorkspace(store: store, insight: insight, columns: columns,
                                                              month: selectedMonth) { monthControls }
                        }
                    }
                    .frame(maxWidth: 1800)
                    .padding(24)
                    .frame(maxWidth: .infinity)
                }.id(tab)
            }
        }
        .topAtmosphere(t.primary)
        .background(t.pageBg)
        .navigationTitle("概览")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("概览分区", selection: $tab) {
                    ForEach(OverviewTab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            ToolbarItem {
                if store.isLoading { ProgressView().controlSize(.small) }
            }
            ToolbarItem { Button { refresh() } label: { Label("刷新", systemImage: "arrow.clockwise") }.help("刷新所有概览数据") }
        }
        .onAppear {
            store.loadMonth(OverviewPeriod.key(selectedMonth))
            refresh()
        }
        .onChange(of: scenePhase) { if scenePhase == .active { refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in refresh() }
        .onChange(of: store.month) { loadInsight() }
        .onChange(of: store.lastMonth) { loadInsight() }
    }

    private var monthControls: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(OverviewDates.label(OverviewPeriod.key(selectedMonth), String(localized: "yyyy 年 M 月"))).font(.title2.bold())
                Text(selectedMonth == OverviewPeriod.month() ? "本月进行中" : "历史月份 · 按当前任务状态统计")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { changeMonth(-1) } label: { Image(systemName: "chevron.left") }.help("上个月（⌘←）")
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(OverviewPeriod.calendar.component(.year, from: selectedMonth) <= 1900)
            Button("本月") { selectedMonth = OverviewPeriod.month(); selectMonth() }
            Button { changeMonth(1) } label: { Image(systemName: "chevron.right") }.help("下个月（⌘→）")
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(selectedMonth >= OverviewPeriod.month())
        }
    }

    @ViewBuilder private func dashboard(columns: Int) -> some View {
        monthControls
        if let error = store.monthError {
            OverviewError(message: error) { store.loadMonth(OverviewPeriod.key(selectedMonth)) }
        } else if let detail = store.month, !store.monthLoading {
            // 同一行的卡片等高：较矮的卡片向下拉伸到最高的那张，边界对齐。
            if columns == 3 {
                OverviewRow(columns: 3) {
                    OverviewActivityCalendar(review: detail.review, focus: store.focusMonth?.secondsByDay ?? [:]).frame(maxWidth: .infinity)
                    VStack(spacing: MiuixCard.gap) { result(detail); preview }.frame(maxWidth: .infinity)
                    reviewPreview(detail.review).frame(maxWidth: .infinity)
                }
            } else {
                OverviewRow(columns: columns) {
                    OverviewActivityCalendar(review: detail.review, focus: store.focusMonth?.secondsByDay ?? [:]).frame(maxWidth: .infinity)
                    result(detail).frame(maxWidth: .infinity)
                }
                OverviewRow(columns: columns) {
                    preview.frame(maxWidth: .infinity)
                    reviewPreview(detail.review).frame(maxWidth: .infinity)
                }
            }
            if let focus = store.focusMonth { OverviewFocusInvestmentCard(focus: focus) }
            OverviewCompletionTimingCard(counts: store.monthTiming, subtitle: String(localized: "\(Self.monthPhrase(selectedMonth))内完成的任务"))
        } else { ProgressView("加载月份…").frame(maxWidth: .infinity, minHeight: 240) }
    }

    private func result(_ detail: OverviewStore.MonthDetail) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(detail.review.daily.reduce(0) { $0 + $1.completed }) 项").font(.largeTitle.bold()).monospacedDigit()
                    if let previous = store.previousMonth {
                        Text(OverviewPeriod.comparison(current: detail.review.daily.map(\.completed), previous: previous.daily.map(\.completed),
                            day: selectedMonth == OverviewPeriod.month() ? OverviewPeriod.calendar.component(.day, from: Date()) : detail.review.daily.count))
                            .font(.callout).foregroundStyle(comparisonColor(detail.review, previous))
                    } else if let error = store.comparisonError {
                        OverviewError(message: String(localized: "同期比较：") + error) { selectMonth() }
                    } else { ProgressView("加载同期数据…").controlSize(.small) }
                }
                Spacer()
                Button("任务统计") { tab = .tasks; scope = .selectedMonth; loadRange() }
            }
            OverviewHistoryCard(history: detail.distribution, title: String(localized: "所选月成果"), subtitle: String(localized: "完成活动与当前状态"),
                                completedTiming: store.monthTiming)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(OverviewCardBackground())
    }

    private func comparisonColor(_ current: OverviewStore.MonthReview, _ previous: OverviewStore.MonthReview) -> Color {
        let day = selectedMonth == OverviewPeriod.month() ? OverviewPeriod.calendar.component(.day, from: Date()) : current.daily.count
        let delta = current.daily.prefix(day).reduce(0) { $0 + $1.completed } - previous.daily.prefix(day).reduce(0) { $0 + $1.completed }
        return delta > 0 ? .green : delta < 0 ? .red : .secondary
    }

    private var preview: some View {
        OverviewCard(title: String(localized: "近期趋势"), subtitle: String(localized: "最近 7 天")) {
            if let error = store.errorMessage { OverviewError(message: error, retry: refresh) }
            else {
                OverviewRecentTimingChart(days: store.daily, timings: store.dayTimings)
            }
            OverviewRecentFocus(points: store.focus.daily)
            Button("展开趋势分析") { tab = .trends }
        }
    }

    /// 所选月份的复盘（随上方的月份切换）。
    private func reviewPreview(_ review: OverviewStore.MonthReview) -> some View {
        OverviewCard(title: String(localized: "月度复盘"), subtitle: review.monthStart.map { OverviewDates.label($0, String(localized: "yyyy 年 M 月")) }) {
            MonthlyInsightContent(store: insight, review: review)
            Button("查看完整复盘与分享") { tab = .review }
        }
    }

    @ViewBuilder private func tasks(columns: Int) -> some View {
        HStack {
            Text("任务统计").font(.title2.bold())
            Spacer()
            Button("分享", systemImage: "square.and.arrow.up") { sharing = shareData }
                .disabled(shareData == nil)
                .help("把当前范围的统计做成图片分享")
            Picker("范围", selection: $scope) {
                ForEach(OverviewScope.allCases) { Text($0.title).tag($0) }
            }.frame(width: 180).onChange(of: scope) { loadRange() }
        }
        .sheet(item: $sharing) { StatsShareSheet(data: $0) }
        if scope == .selectedMonth { monthControls }
        if scope == .custom {
            // 往年的日期带年份，窄窗口一行放不下时换行，日期不截断。
            FlowLayout(spacing: 8) {
                HStack {
                    Text("开始").foregroundStyle(.secondary)
                    DeadlinerDatePicker(selection: $draftStart, components: .date, in: .through(Date()))
                }
                HStack {
                    Text("结束（含）").foregroundStyle(.secondary)
                    DeadlinerDatePicker(selection: $draftEnd, components: .date, in: .through(Date()))
                }
                Button("应用范围", action: loadRange).buttonStyle(.borderedProminent).frame(minHeight: 26)
            }
        }
        if let rangeError { OverviewError(message: rangeError, retry: loadRange) }
        if scope == .allTime {
            if let error = store.errorMessage { OverviewError(message: error, retry: refresh) }
            else {
                Menu("卡片排序") {
                    ForEach(taskOrder) { card in
                        Button("将「\(card.title)」置顶") { taskOrderRaw = OverviewStorage.raw([card] + taskOrder.filter { $0 != card }) }
                    }
                }
                ForEach(taskOrder) { card in
                    switch card {
                    case .today: OverviewTodayCard(today: store.today, focusSeconds: store.focus.todaySeconds)
                    case .timeOfDay: OverviewPeriodCard(periods: store.periods)
                    case .history: OverviewHistoryCard(history: store.history, title: String(localized: "历史统计"), subtitle: String(localized: "全部时间"))
                    }
                }
            }
        } else if rangeError != nil {
            EmptyView()
        } else if store.intervalLoading {
            ProgressView("计算所选区间…").frame(maxWidth: .infinity, minHeight: 200)
        } else if let error = store.intervalError {
            OverviewError(message: error, retry: loadRange)
        } else if let review = store.interval {
            Text("\(OverviewPeriod.key(start)) — \(OverviewPeriod.key(end)) · 指标较前一个等长周期")
                .font(.callout).foregroundStyle(.secondary)
            OverviewMetricsCard(review: review, comparison: String(localized: "较上一等长周期"))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .top), count: min(columns, 2)), spacing: 18) {
                OverviewHistoryCard(history: store.intervalDistribution, title: String(localized: "状态分布"), subtitle: String(localized: "四种状态互斥"),
                                    completedTiming: store.intervalTiming)
                OverviewPeriodCard(periods: store.intervalPeriods)
            }
            OverviewActivityChart(days: review.daily, title: String(localized: "\(rangePhrase)完成活动"))
            if let focus = store.focusInterval { OverviewFocusInvestmentCard(focus: focus) }
            OverviewCompletionTimingCard(counts: store.intervalTiming, subtitle: String(localized: "\(rangePhrase)内完成的任务"))
            Text("完成活动按实际完成日期；待办、逾期、放弃及指标按截止日期。指标中的逾期沿用 Core 未完成口径，含放弃。")
                .font(.caption).foregroundStyle(.secondary)
            if !review.completedTitles.isEmpty { OverviewTitlesCard(review: review, title: String(localized: "\(rangePhrase)内完成的任务")) }
        }
    }

    /// 分享卡片的数据：当前范围的统计加载完成后才有。
    private var shareData: StatsShareData? {
        if scope == .allTime {
            guard store.errorMessage == nil else { return nil }
            let timing = store.monthTimings.values.reduce(into: [CompletionTiming: Int]()) { total, month in
                for (key, count) in month { total[key, default: 0] += count }
            }
            return .allTime(history: store.history, periods: store.periods, monthly: store.monthly, timing: timing)
        }
        guard rangeError == nil, !store.intervalLoading, store.intervalError == nil, let review = store.interval else { return nil }
        return .range(scope: scope, start: start, end: end, review: review, distribution: store.intervalDistribution,
                      periods: store.intervalPeriods, timing: store.intervalTiming, focus: store.focusInterval)
    }

    /// 当前范围的具体说法：「11月」「近30天」「2026年」「5月1日–6月2日」，用在卡片标题里代替「所选区间」。
    private var rangePhrase: String {
        let calendar = OverviewPeriod.calendar
        switch scope {
        case .selectedMonth: return Self.monthPhrase(selectedMonth)
        case .last30Days: return String(localized: "近30天")
        case .thisYear: return OverviewDates.label(OverviewPeriod.key(Date()), String(localized: "yyyy年"))
        case .custom:
            let thisYear = calendar.component(.year, from: Date())
            let sameYear = calendar.component(.year, from: start) == thisYear && calendar.component(.year, from: end) == thisYear
            let format = sameYear ? String(localized: "M月d日") : String(localized: "yyyy年M月d日")
            return "\(OverviewDates.label(OverviewPeriod.key(start), format))–\(OverviewDates.label(OverviewPeriod.key(end), format))"
        case .allTime: return String(localized: "全部时间")
        }
    }

    /// 「11月」；不是今年时带年份。
    static func monthPhrase(_ month: Date) -> String {
        let calendar = OverviewPeriod.calendar
        let format = calendar.component(.year, from: month) == calendar.component(.year, from: Date()) ? String(localized: "M月") : String(localized: "yyyy年M月")
        return OverviewDates.label(OverviewPeriod.key(month), format)
    }

    private var taskOrder: [OverviewTaskCard] { OverviewStorage.order(taskOrderRaw) }

    private func changeMonth(_ offset: Int) { selectedMonth = OverviewPeriod.shift(selectedMonth, months: offset); selectMonth() }
    private func selectMonth() {
        store.loadMonth(OverviewPeriod.key(selectedMonth))
        if scope == .selectedMonth { loadRange() }
    }
    private func refresh() { store.refresh(); loadRange(); loadInsight() }
    /// 读取所选月份已保存的洞察。只有最近一个完整月会自动生成（与之前相同）；
    /// 其他月份需要在卡片里点「生成洞察」，翻看月份不会自动发起 AI 请求。
    private func loadInsight() {
        guard let review = store.month?.review, review.monthStart != nil else { return }
        insight.resolve(review: review, generate: review.monthStart == store.lastMonth.monthStart)
    }
    private func loadRange() {
        let calendar = OverviewPeriod.calendar
        let today = calendar.startOfDay(for: Date())
        switch scope {
        case .selectedMonth: start = selectedMonth; end = calendar.date(byAdding: .day, value: -1, to: OverviewPeriod.shift(selectedMonth, months: 1))!
        case .last30Days: start = calendar.date(byAdding: .day, value: -29, to: today)!; end = today
        case .thisYear: start = calendar.date(from: calendar.dateComponents([.year], from: today))!; end = today
        case .allTime: return
        case .custom: start = draftStart; end = draftEnd
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: end)).day ?? -1
        guard days >= 0 && days < 3660 else { rangeError = String(localized: "请选择 1 至 3660 天的有效日期范围"); return }
        rangeError = nil
        store.loadInterval(start: OverviewPeriod.key(start), end: OverviewPeriod.key(calendar.date(byAdding: .day, value: 1, to: end)!))
    }
}

struct OverviewError: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            Button("重试", action: retry)
        }
    }
}

struct OverviewActivityCalendar: View {
    let review: OverviewStore.MonthReview
    /// 当月每天的专注秒数（键为 `yyyy-MM-dd`），用于悬停提示。
    let focus: [String: Int]
    @Environment(\.palette) private var t
    var body: some View {
        OverviewCard(title: String(localized: "月度活动"), subtitle: String(localized: "每日完成任务")) {
            let weeks = OverviewHeatmapCard.weeks(review.daily)
            HStack { ForEach(Array(AppLanguage.weekdays().enumerated()), id: \.offset) { Text($0.element).font(.caption).frame(maxWidth: .infinity) } }
            ForEach(weeks.indices, id: \.self) { index in
                HStack(spacing: 5) {
                    ForEach(0..<7, id: \.self) { weekday in
                        if let day = weeks[index][weekday] {
                            let future = day.date > OverviewPeriod.key(Date())
                            // 悬停显示当日完成任务数与专注时长（与活跃热力图相同）。
                            Text(OverviewDates.label(day.date, "d"))
                                .font(.callout.monospacedDigit()).foregroundStyle(t.onSurface).frame(maxWidth: .infinity).frame(height: 34)
                                .background(t.primary.opacity(day.completed == 0 ? 0.04 : min(0.8, 0.18 + Double(day.completed) * 0.09)), in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(day.date == OverviewPeriod.key(Date()) ? t.primary : .clear, lineWidth: 1.5))
                                .opacity(future ? 0.55 : 1)
                                .help(future ? "" : OverviewDates.dayTooltip(day, focusSeconds: focus[day.date] ?? 0))
                                .accessibilityLabel(OverviewDates.dayTooltip(day, focusSeconds: focus[day.date] ?? 0))
                        } else { Color.clear.frame(maxWidth: .infinity).frame(height: 34) }
                    }
                }
            }
        }
    }
}

struct OverviewActivityChart: View {
    let days: [OverviewStore.DayCount]
    var title = String(localized: "每日完成")
    @State private var selected: Date?
    @Environment(\.palette) private var t
    var body: some View {
        OverviewCard(title: title, subtitle: String(localized: "\(days.count) 天")) {
            Chart(days) { day in
                BarMark(x: .value("日期", OverviewDates.date(day.date) ?? Date(), unit: .day), y: .value("完成", day.completed))
                    .foregroundStyle(OverviewColors(t: t).completed).cornerRadius(3)
            }.chartXSelection(value: $selected).frame(height: 220)
            if let selected, let day = days.first(where: { $0.date == OverviewPeriod.key(selected) }) {
                Text("\(day.date)：完成 \(day.completed) 项").font(.caption)
            } else { Text("点击图表查看每日数量").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct OverviewTrendWorkspace: View {
    let store: OverviewStore
    let columns: Int
    @AppStorage(OverviewStorage.trendOrderKey) private var orderRaw = ""
    private var order: [OverviewTrendCard] { OverviewStorage.order(orderRaw) }
    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("趋势分析").font(.title2.bold())
                Text("以今天为锚点 · 不随总览选月改变").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Menu("卡片排序") {
                ForEach(order) { card in
                    Button("将「\(card.title)」置顶") { orderRaw = OverviewStorage.raw([card] + order.filter { $0 != card }) }
                }
            }
        }
        if let error = store.errorMessage { OverviewError(message: error) { store.refresh() } }
        ForEach(order) { card in
            switch card {
            case .annual:
                if store.annualLoading { ProgressView("加载年度贡献…") }
                else if let error = store.annualError { OverviewError(message: error) { store.refresh() } }
                else { OverviewHeatmapCard(days: store.annual, focus: store.annualFocus) }
            // 任务图旁边是同一范围的专注图，排序时一起移动。
            case .daily:
                OverviewRow(columns: columns) {
                    OverviewDailyCard(days: store.daily).frame(maxWidth: .infinity)
                    OverviewFocusTrendCard(points: store.focus.daily, span: .days).frame(maxWidth: .infinity)
                }
            case .monthly:
                OverviewRow(columns: columns) {
                    OverviewMonthlyCard(months: store.monthly, timings: store.monthTimings).frame(maxWidth: .infinity)
                    OverviewFocusTrendCard(points: store.focus.monthly, span: .months).frame(maxWidth: .infinity)
                }
            case .focus: OverviewFocusBarsCard(points: store.focusLast30?.daily ?? [], subtitle: String(localized: "近 30 天"), unit: .day)
            case .weekly:
                OverviewRow(columns: columns) {
                    OverviewWeeklyCard(weeks: store.weekly).frame(maxWidth: .infinity)
                    OverviewFocusTrendCard(points: store.focus.rollingWeekly, span: .weeks).frame(maxWidth: .infinity)
                }
            }
        }
    }
}
