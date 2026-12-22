import EventKit
import SwiftUI

/// 「今天」页的数据整理：进行中的任务按紧急程度分组，习惯只取今天要打卡的。
/// 只做展示层的筛选与排序，任务状态与习惯是否需要打卡都来自 Core。
enum TodayPlan {
    enum Group: String, CaseIterable, Identifiable {
        case overdue, dueToday, dueTomorrow, inProgress, notStarted, completedToday
        var id: String { rawValue }

        var title: String {
            switch self {
            case .overdue: String(localized: "已逾期")
            case .dueToday: String(localized: "今天到期")
            case .dueTomorrow: String(localized: "明天到期")
            case .inProgress: String(localized: "其他进行中")
            case .notStarted: String(localized: "尚未开始")
            case .completedToday: String(localized: "今天已完成")
            }
        }
    }

    struct TaskGroup: Identifiable, Equatable {
        let group: Group
        let tasks: [TaskItem]
        var id: Group { group }
    }

    /// 进行中（未完成、未放弃）的任务。今天之内到期的（包括今天晚些时候才开始的）算「今天到期」；
    /// 开始时间还没到、也不在今天到期的算「尚未开始」。组内标星在前，再按截止时间，没有截止时间的在后。
    /// `splitTomorrow` 时明天到期的单独成组（完整样式）；`includeCompleted` 时最后加上今天已完成的任务（标准、完整样式）。
    static func groups(_ tasks: [TaskItem], now: Date, calendar: Calendar = .current,
                       splitTomorrow: Bool = false, includeCompleted: Bool = false) -> [TaskGroup] {
        let startOfToday = calendar.startOfDay(for: now)
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        let endOfTomorrow = calendar.date(byAdding: .day, value: 2, to: startOfToday) ?? now
        var buckets: [Group: [TaskItem]] = [:]
        for task in tasks where task.state == .active {
            let group: Group
            if let due = task.dueAt, due < now {
                group = .overdue
            } else if let due = task.dueAt, due < endOfToday {
                group = .dueToday
            } else if splitTomorrow, let due = task.dueAt, due < endOfTomorrow {
                group = .dueTomorrow
            } else if let start = task.startAt, start > now {
                group = .notStarted
            } else {
                group = .inProgress
            }
            buckets[group, default: []].append(task)
        }
        if includeCompleted {
            buckets[.completedToday] = completedToday(tasks, now: now, calendar: calendar)
        }
        return Group.allCases.compactMap { group in
            guard let items = buckets[group], !items.isEmpty else { return nil }
            return TaskGroup(group: group, tasks: group == .completedToday ? items : items.sorted(by: order))
        }
    }

    /// 正在进行：未完成、未放弃且已经开始的任务（没有开始时间也算），逾期的排前面，再按截止时间。
    /// 开始时间还没到的不算，与任务卡片的「未开始」状态一致；「今天」页的「进行中的任务」和每日概览都按这个数。
    static func ongoing(_ tasks: [TaskItem], now: Date) -> [TaskItem] {
        tasks.filter { $0.state == .active && ($0.startAt.map { $0 <= now } ?? true) }
            .sorted { ($0.dueAt ?? .distantFuture) < ($1.dueAt ?? .distantFuture) }
    }

    private static func order(_ a: TaskItem, _ b: TaskItem) -> Bool {
        if a.isStarred != b.isStarred { return a.isStarred }
        let da = a.dueAt ?? .distantFuture, db = b.dueAt ?? .distantFuture
        if da != db { return da < db }
        return (a.createdAt ?? .distantPast) < (b.createdAt ?? .distantPast)
    }

    /// 今天要打卡的习惯。
    struct Habits: Equatable {
        var daily: [HabitItem]
        var period: [HabitItem]
        var done: Int { daily.filter(\.isCompleted).count }
        var total: Int { daily.count }
        var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }
        var isEmpty: Bool { daily.isEmpty && period.isEmpty }
    }

    /// 习惯列表显示的是今天时，取今天需要打卡的日常习惯与周期目标；否则为 nil（正在切回今天）。
    static func habits(selectedDate: String, daily: [HabitItem], period: [HabitItem], now: Date) -> Habits? {
        guard selectedDate == HabitDates.string(now) else { return nil }
        return Habits(daily: daily.filter(\.isDue), period: period.filter(\.isDue))
    }
}

/// 「今天」页：进行中的任务与今天要打卡的习惯放在同一页，打开应用时首先看到。
struct TodayView: View {
    @Bindable var tasks: TaskListStore
    @Bindable var habits: HabitListStore
    let taskCommands: TaskCommands
    let categoryCommands: CategoryCommands
    let habitCommands: HabitCommands
    /// 标准、完整样式用到的今天的专注与灵感。
    let focus: FocusStore
    let capture: CaptureStore
    /// 快速添加与 Lifi AI 的入口（没有时不显示按钮）。
    var onQuickAdd: (() -> Void)?
    var onLifi: (() -> Void)?
    /// 打开灵感页（完整样式的灵感卡片）。
    var onOpenIdeas: (() -> Void)?
    /// 完整样式的「Lifi 今日建议」：结果直接显示在卡片里（没有 Lifi 时为 nil）。
    var lifi: LifiAssistantStore?

    @AppStorage(TaskDisplaySettings.tapOpensDetailKey) private var tapOpensDetail = true
    /// 与任务页相同的单列 / 双列 / 三列设置。
    @AppStorage(CardLayout.storageKey) private var layoutRaw = CardLayout.single.rawValue
    /// 收起的任务分组（逗号分隔）；默认收起「尚未开始」。
    @AppStorage(TodayView.collapsedKey) private var collapsedRaw = TodayPlan.Group.notStarted.rawValue
    @AppStorage(TodayStyle.storageKey) private var styleRaw = TodayStyle.classic.rawValue
    @AppStorage(CalendarBridge.excludedKey) private var excludedCalendars = ""
    @State private var calendar = TodayCalendar.needsAccess
    @Environment(\.palette) private var t

    static let collapsedKey = "today.collapsedGroups"

    private var style: TodayStyle { TodayStyle(rawValue: styleRaw) ?? .classic }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            TodayContent(
                tasks: tasks.tasks,
                categories: tasks.categories,
                habits: TodayPlan.habits(selectedDate: habits.selectedDate, daily: habits.dailyHabits,
                                         period: habits.periodGoals, now: context.date),
                now: context.date,
                isLoading: tasks.isLoading,
                errorMessage: tasks.errorMessage ?? habits.errorMessage,
                taskActions: { tasks.cardActions(for: $0, commands: taskCommands, tapOpensDetail: tapOpensDetail) },
                onHabitPrimary: habits.applyPrimaryAction,
                onHabitOpen: { habits.open($0, commands: habitCommands) },
                onHabitArchive: { habits.archive($0, commands: habitCommands) },
                onHabitDelete: { habits.pendingDelete = $0 },
                onNewTask: newTask,
                collapsed: collapsed,
                layout: CardLayout(rawValue: layoutRaw) ?? .single,
                sweep: tasks.sweep,
                style: style,
                calendar: calendar,
                focusSeconds: focus.today.totalSeconds,
                ideas: style.showsIdeas ? capture.items : [],
                ideaDraft: Bindable(capture).draft,
                onAllowCalendar: allowCalendar,
                onOpenTask: { tasks.detail = .init(id: $0.id) },
                onAddIdea: { capture.create($0) },
                onOpenIdeas: onOpenIdeas,
                lifiBrief: lifi?.brief,
                lifiActions: lifiActions
            )
            .topAtmosphere(TaskListView.tone(for: tasks.tasks, now: context.date, palette: t))
            // 跨天时跟到新的一天。
            .onChange(of: HabitDates.string(context.date)) {
                followToday()
                reloadCalendar()
            }
        }
        .navigationTitle("今天")
        .navigationSubtitle(Date().formatted(.dateTime.month().day().weekday(.wide)))
        .toolbar {
            if let onLifi {
                ToolbarItem {
                    Button("Lifi AI", systemImage: "sparkles", action: onLifi)
                        .help("和 Lifi AI 对话（⌘L）")
                }
            }
            if let onQuickAdd {
                ToolbarItem {
                    Button("快速添加", systemImage: "bolt", action: onQuickAdd)
                        .help("一句话快速添加任务或习惯（⌥⌘N）")
                }
            }
            ToolbarItem {
                Menu {
                    Button("新建任务", systemImage: "checklist", action: newTask)
                    Button("新建习惯", systemImage: "leaf") { habits.editor = .init(draft: HabitDraft()) }
                } label: {
                    Label("新建", systemImage: "plus")
                } primaryAction: {
                    newTask()
                }
                .help("新建任务（⌘N）；点箭头新建习惯")
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = tasks.notice { NoticeCapsule(text: notice) }
        }
        // 习惯列表与习惯页共用：这里总是显示今天（习惯页翻到其他日期后切过来，也回到今天）。
        .onChange(of: habits.selectedDate, initial: true) { followToday() }
        // 与任务页相同：离开时进入新的一轮，切回来时卡片播放一次进度动画。
        .onDisappear { tasks.sweep.generation += 1 }
        // 日程：显示时、换样式、日历内容变化、回到应用（可能刚在系统设置中改了权限）时重新读取。
        .onAppear { reloadCalendar() }
        .onChange(of: styleRaw) { reloadCalendar() }
        .onChange(of: excludedCalendars) { reloadCalendar() }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in reloadCalendar() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reloadCalendar() }
        .taskSheets(store: tasks, commands: taskCommands, categoryCommands: categoryCommands)
        .habitSheets(store: habits, commands: habitCommands, categories: tasks.categories)
    }

    /// 只在显示日程的样式下读取，且只在已经允许读取日历时读取（还没问过时等用户点「允许读取日历」）。
    private func reloadCalendar() {
        guard style.showsAgenda, !AppDelegate.isRunningTests else {
            calendar = .needsAccess
            return
        }
        calendar = TodayCalendar.load()
    }

    private func allowCalendar() {
        _Concurrency.Task {
            try? await CalendarBridge.shared.requestAccess()
            reloadCalendar()
        }
    }

    private var collapsed: Binding<Set<TodayPlan.Group>> {
        Binding(
            get: { Set(collapsedRaw.split(separator: ",").compactMap { TodayPlan.Group(rawValue: String($0)) }) },
            set: { collapsedRaw = TodayPlan.Group.allCases.filter($0.contains).map(\.rawValue).joined(separator: ",") }
        )
    }

    private func newTask() { tasks.editor = .init(draft: TaskDraft()) }

    private var lifiActions: TodayLifiCard.Actions? {
        guard let lifi else { return nil }
        return TodayLifiCard.Actions(
            canStart: lifi.canSend,
            plan: {
                guard style.showsLifi, lifi.canSend else { return }
                lifi.sendBrief(TodayPlan.briefRequest(now: Date()) { now in
                    AppDelegate.isRunningTests ? .needsAccess : TodayCalendar.load(now: now)
                })
            },
            stop: { lifi.cancel() },
            resolve: { lifi.resolve($0, $1) },
            openLifi: onLifi
        )
    }

    private func followToday() {
        habits.rollOverIfNeeded()
        if !HabitDates.isToday(habits.selectedDate) { habits.goToToday() }
    }
}

/// 不依赖 Core 的页面主体，便于截图测试。窗口较宽时任务与习惯左右两栏，较窄时上下排列（习惯在上）。
struct TodayContent: View {
    let tasks: [TaskItem]
    let categories: [String: CategoryItem]
    let habits: TodayPlan.Habits?
    let now: Date
    var isLoading = false
    var errorMessage: String?
    var taskActions: ((TaskItem) -> TaskCard.Actions)?
    var onHabitPrimary: ((HabitItem) -> Void)?
    var onHabitOpen: ((HabitItem) -> Void)?
    var onHabitArchive: ((HabitItem) -> Void)?
    var onHabitDelete: ((HabitItem) -> Void)?
    var onNewTask: (() -> Void)?
    var collapsed: Binding<Set<TodayPlan.Group>> = .constant([])
    var layout: CardLayout = .single
    var sweep = CardSweep()
    /// 页面样式；下面的内容只在标准、完整样式中显示。
    var style: TodayStyle = .classic
    /// 日历中今天的日程。
    var calendar: TodayCalendar = .events([])
    /// 今天已专注的秒数。
    var focusSeconds = 0
    /// 未整理的灵感，新的在前。
    var ideas: [CaptureStore.Idea] = []
    var ideaDraft: Binding<String> = .constant("")
    var onAllowCalendar: (() -> Void)?
    /// 点按时间轴上的任务。
    var onOpenTask: ((TaskItem) -> Void)?
    var onAddIdea: ((String) -> Void)?
    var onOpenIdeas: (() -> Void)?
    /// 「安排今天」这一轮的结果，以及卡片的操作（没有 Lifi 时为 nil，不显示卡片）。
    var lifiBrief: TodayLifiBrief?
    var lifiActions: TodayLifiCard.Actions?
    /// 为传统样式滚动条预留的宽度（见 `ScrollerGutter`）。
    @State private var scrollerGutter = ScrollerGutter.width
    /// 两栏各自固定内容的高度、灵感与 Lifi 的高度、左栏总高度（用于平衡两栏与右栏跟随滚动）。
    @State private var mainHeight: CGFloat = 0
    @State private var sideHeight: CGFloat = 0
    @State private var extraHeights: [Extra: CGFloat] = [:]
    @State private var mainColumnHeight: CGFloat = 0
    /// 右栏明显更长时，右栏末尾有几个模块（Lifi，然后灵感）放在左栏底部（见 `TodayBalance`）。
    @State private var movedExtras = 0
    @Environment(\.palette) private var t

    /// 两栏的最小宽度、习惯栏宽度、内容最大宽度，以及任务卡片的最小宽度。
    static let twoColumnWidth: CGFloat = 860
    static let habitColumnWidth: CGFloat = 340
    static let maxWidth: CGFloat = 1400
    static let minCardWidth: CGFloat = 320

    /// 任务卡片的列数：按任务页的列数设置，放不下时减少。
    static func taskColumnCount(pageWidth: CGFloat, layout: CardLayout) -> Int {
        let content = min(pageWidth - 48, maxWidth)
        let width = pageWidth >= twoColumnWidth ? content - 28 - habitColumnWidth : content
        let fitting = Int((width + MiuixCard.gap) / (minCardWidth + MiuixCard.gap))
        return max(1, min(layout.columnCount, fitting))
    }

    var body: some View {
        let groups = TodayPlan.groups(tasks, now: now, splitTomorrow: style.splitsTomorrow, includeCompleted: style.showsCompleted)
        GeometryReader { proxy in
            // 先扣掉滚动条的宽度：展开「尚未开始」等让内容超过一屏时，滚动条出现，卡片的位置和宽度不变。
            let width = max(0, proxy.size.width - scrollerGutter)
            let columns = Array(repeating: GridItem(.flexible(), spacing: MiuixCard.gap),
                                count: Self.taskColumnCount(pageWidth: width, layout: layout))
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 22) {
                    summary(groups, width: width)
                    if style.showsFocus { TodayFocusBar() }
                    if let errorMessage {
                        Text("读取失败：\(errorMessage)")
                            .font(.callout)
                            .foregroundStyle(t.error)
                    }
                    // 宽窗口：任务在左，日程、习惯等在右，右栏随滚动保持可见；右栏明显更长时灵感与 Lifi 放到左栏底部。
                    // 窄窗口上下排列：日程与习惯在上，灵感与 Lifi 在最后。
                    if width >= Self.twoColumnWidth {
                        HStack(alignment: .top, spacing: 28) {
                            VStack(alignment: .leading, spacing: 22) {
                                mainColumn(groups, columns: columns).measuredHeight { mainHeight = $0 }
                                ForEach(extraKinds.suffix(movedExtras), id: \.self) { kind in
                                    extra(kind).measuredHeight { extraHeights[kind] = $0 }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .measuredHeight { mainColumnHeight = $0 }
                            TodayStickyColumn(viewportTop: proxy.safeAreaInsets.top, viewportHeight: proxy.size.height,
                                              containerHeight: mainColumnHeight) {
                                VStack(alignment: .leading, spacing: 22) {
                                    sideTop.measuredHeight { sideHeight = $0 }
                                    ForEach(extraKinds.dropLast(movedExtras), id: \.self) { kind in
                                        extra(kind).measuredHeight { extraHeights[kind] = $0 }
                                    }
                                }
                            }
                            .frame(width: Self.habitColumnWidth)
                        }
                        .onChange(of: [mainHeight, sideHeight] + extraKinds.map { extraHeights[$0] ?? 0 }, initial: true) {
                            movedExtras = TodayBalance.moved(current: movedExtras, main: mainHeight, side: sideHeight,
                                                             extras: extraKinds.map { extraHeights[$0] ?? 0 })
                        }
                    } else {
                        sideTop
                        mainColumn(groups, columns: columns)
                        ForEach(extraKinds, id: \.self) { extra($0) }
                    }
                }
                .readableWidth(Self.maxWidth)
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 100)
                .frame(width: width)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .coordinateSpace(name: TodayStickyColumn<EmptyView>.space)
        }
        .environment(\.cardSweep, sweep)
        .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
            scrollerGutter = ScrollerGutter.width
        }
    }

    // MARK: - 概要

    /// 简洁样式四格；标准、完整样式再加「今天完成」与「今天专注」，放不下一行时分两行。
    /// 「进行中的任务」只数已经开始的，不含「尚未开始」。
    private func summary(_ groups: [TodayPlan.TaskGroup], width: CGFloat) -> some View {
        func count(_ group: TodayPlan.Group) -> Int { groups.first { $0.group == group }?.tasks.count ?? 0 }
        let active = TodayPlan.ongoing(tasks, now: now).count
        var tiles = [
            TodayStat(title: String(localized: "已逾期"), value: "\(count(.overdue))",
                      tint: count(.overdue) > 0 ? t.error : t.onSurfaceVariant),
            TodayStat(title: String(localized: "今天到期"), value: "\(count(.dueToday))",
                      tint: count(.dueToday) > 0 ? t.tertiary : t.onSurfaceVariant),
            TodayStat(title: String(localized: "进行中的任务"), value: "\(active)", tint: t.primary),
        ]
        if style.showsCompleted {
            tiles.append(TodayStat(title: String(localized: "今天完成"), value: "\(count(.completedToday))",
                                   tint: count(.completedToday) > 0 ? t.completedCheck : t.onSurfaceVariant))
        }
        tiles.append(TodayStat(title: String(localized: "今日习惯"), value: habits.map { "\($0.done)/\($0.total)" } ?? "—",
                               tint: habits.map { $0.total > 0 && $0.done == $0.total } == true ? t.completedCheck : t.primary))
        if style.showsFocus {
            tiles.append(TodayStat(title: String(localized: "今天专注"), value: Self.focusText(focusSeconds),
                                   tint: focusSeconds > 0 ? t.primary : t.onSurfaceVariant))
        }
        let content = min(width - 48, Self.maxWidth)
        let perRow = tiles.count <= 4 || content >= CGFloat(tiles.count) * 150 ? tiles.count : (tiles.count + 1) / 2
        return VStack(spacing: MiuixCard.gap) {
            HStack(spacing: MiuixCard.gap) { ForEach(tiles.prefix(perRow), id: \.title) { $0 } }
            if tiles.count > perRow {
                HStack(spacing: MiuixCard.gap) { ForEach(tiles.dropFirst(perRow), id: \.title) { $0 } }
            }
        }
    }

    /// 「今天专注」：不到一分钟时显示「0分钟」。
    static func focusText(_ seconds: Int) -> String {
        seconds < 60 ? String(localized: "\(0)分钟") : FocusTexts.duration(seconds)
    }

    // MARK: - 两栏

    /// 任务一栏（完整样式在上方加接下来 7 天）。
    private func mainColumn(_ groups: [TodayPlan.TaskGroup], columns: [GridItem]) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            if style.showsWeek { TodayWeekStrip(days: TodayPlan.week(tasks, now: now)) }
            VStack(alignment: .leading, spacing: 16) {
                if !groups.contains(where: { $0.group != .completedToday }) && !isLoading {
                    emptyTasks
                }
                ForEach(groups) { entry in
                    taskSection(entry, columns: columns)
                }
            }
        }
    }

    /// 日程（或时间轴）与习惯。
    private var sideTop: some View {
        VStack(alignment: .leading, spacing: 22) {
            if style.showsAgenda {
                TodayAgendaView(calendar: calendar,
                                entries: TodayPlan.agenda(events: calendar.events, tasks: style.showsTimeline ? tasks : [], now: now),
                                now: now, timeline: style.showsTimeline,
                                onAllowCalendar: onAllowCalendar, onOpenTask: onOpenTask)
            }
            habitColumn
        }
    }

    /// 右栏末尾可以挪到左栏的模块：灵感与 Lifi 今日建议（完整样式）。
    enum Extra: Hashable { case ideas, lifi }

    private var extraKinds: [Extra] {
        var kinds: [Extra] = []
        if style.showsIdeas && onAddIdea != nil { kinds.append(.ideas) }
        if style.showsLifi && lifiActions != nil { kinds.append(.lifi) }
        return kinds
    }

    @ViewBuilder
    private func extra(_ kind: Extra) -> some View {
        switch kind {
        case .ideas:
            if let onAddIdea {
                TodayIdeasCard(ideas: ideas, now: now, text: ideaDraft, onAdd: onAddIdea, onOpen: onOpenIdeas)
            }
        case .lifi:
            if let lifiActions {
                TodayLifiCard(brief: lifiBrief.flatMap { brief in
                                  brief.date.map { Calendar.current.isDate($0, inSameDayAs: now) } == true ? brief : nil
                              },
                              actions: lifiActions)
            }
        }
    }

    // MARK: - 任务

    private func taskSection(_ entry: TodayPlan.TaskGroup, columns: [GridItem]) -> some View {
        let isCollapsed = collapsed.wrappedValue.contains(entry.group)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.2)) {
                    if isCollapsed { collapsed.wrappedValue.remove(entry.group) } else { collapsed.wrappedValue.insert(entry.group) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(entry.group.title)
                    Text("\(entry.tasks.count)")
                        .monospacedDigit()
                        .foregroundStyle(entry.group == .overdue ? t.error : t.onSurfaceVariant.opacity(0.8))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(t.onSurfaceVariant)
                .padding(.leading, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isCollapsed ? "展开" : "收起")
            if !isCollapsed {
                LazyVGrid(columns: columns, spacing: MiuixCard.gap) {
                    ForEach(entry.tasks) { task in
                        TaskCard(task: task, category: task.categoryId.flatMap { categories[$0] }, now: now,
                                 actions: taskActions?(task))
                    }
                }
            }
        }
    }

    private var emptyTasks: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.seal").font(.system(size: 32))
            Text("没有进行中的任务").font(.callout)
            if let onNewTask {
                Button("新建任务", action: onNewTask)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
            }
        }
        .foregroundStyle(t.onSurfaceVariant)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    // MARK: - 习惯

    private var habitColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let habits {
                habitHeader(habits)
                if habits.isEmpty {
                    Text("今天没有需要打卡的习惯")
                        .font(.callout)
                        .foregroundStyle(t.onSurfaceVariant)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                }
                habitRows(habits.daily)
                if !habits.period.isEmpty {
                    sectionTitle(String(localized: "周期目标")).padding(.top, 8)
                    habitRows(habits.period)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
        }
    }

    private func habitHeader(_ habits: TodayPlan.Habits) -> some View {
        HStack(spacing: 14) {
            ProgressRing(fraction: habits.fraction, size: 64)
            VStack(alignment: .leading, spacing: 3) {
                Text("今日习惯")
                    .font(.headline)
                    .foregroundStyle(t.onSurface)
                Text(habitStatus(habits))
                    .font(.callout)
                    .foregroundStyle(t.onSurfaceVariant)
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 6)
    }

    private func habitStatus(_ habits: TodayPlan.Habits) -> String {
        if habits.total == 0 { return String(localized: "今天没有日常习惯") }
        if habits.done == habits.total { return String(localized: "今天的习惯都完成了") }
        return String(localized: "还有 \(habits.total - habits.done) 个待打卡")
    }

    private func habitRows(_ items: [HabitItem]) -> some View {
        VStack(spacing: MiuixCard.gap) {
            ForEach(items) { habit in
                HabitCardRow(habit: habit, category: habit.categoryId.flatMap { categories[$0] },
                             onPrimaryAction: onHabitPrimary, onOpen: onHabitOpen,
                             onArchive: onHabitArchive, onDelete: onHabitDelete)
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(t.onSurfaceVariant)
            .padding(.leading, 4)
    }
}

/// 概要中的一格：数值与说明。
private struct TodayStat: View {
    let title: String
    let value: String
    let tint: Color
    @Environment(\.palette) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(title)
                .foregroundStyle(t.onSurfaceVariant)
                .modifier(ShrinkToLine(scale: 0.65))
                .font(.callout)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(t.onSurface.opacity(t.isDark ? 0.06 : 0.035), in: RoundedRectangle(cornerRadius: MiuixRadius.card, style: .continuous))
    }
}
