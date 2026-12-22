import Foundation
import Observation
import Shared

/// 习惯页的订阅层：持有 Core 的 `IosHabitListStateBridge`（appleMain）。
///
/// 分组、当日状态、一周概览都由 Core 的 HabitListViewModel 计算；
/// 打卡调用 Core 的主操作（勾选型打卡 / 计量型累加，完成后再点清零），Mac 端不自行判断。
@MainActor
@Observable
final class HabitListStore {
    /// 习惯页看某一天要打卡的习惯，还是所有进行中的习惯。
    enum Scope: String, CaseIterable, Identifiable {
        case day, all
        var id: String { rawValue }
        var title: String {
            switch self {
            case .day: String(localized: "按日期")
            case .all: String(localized: "全部习惯")
            }
        }
    }

    private(set) var dailyHabits: [HabitItem] = []
    private(set) var periodGoals: [HabitItem] = []
    private(set) var upcomingReviews: [HabitItem] = []
    private(set) var week: [HabitDay] = []
    private(set) var selectedDate = ""
    /// 所有进行中的习惯和它们今天的状态，包括今天不用打卡、还没开始和已经结束的。
    private(set) var allHabits: [HabitItem] = []
    private(set) var isLoading = true
    private(set) var errorMessage: String?
    var searchText = ""
    var scope: Scope = .day
    /// 从别处跳来时要滚动到的习惯。
    var reveal: String?
    /// 分类筛选只影响习惯页的列表和完成度；「今天」页、侧栏角标和菜单栏仍按全部习惯计算。
    var categoryFilter: CategoryFilter {
        didSet {
            guard categoryFilter != oldValue else { return }
            categoryFilter.save(to: defaults, key: Self.filterKey)
            project()
        }
    }
    static let filterKey = "habits.categoryFilter"
    /// 正在打开的习惯编辑器（新建或编辑）。
    var editor: EditorRequest?
    /// 等待确认删除的习惯与操作失败的提示（习惯页与「今天」页共用，见 `HabitSheets`）。
    var pendingDelete: HabitItem?
    var actionError: String?
    /// 批量操作后的简短提示。
    var notice: String?

    struct EditorRequest: Identifiable {
        let id = UUID()
        let draft: HabitDraft
    }

    @ObservationIgnored private let database: DeadlinerDatabase
    @ObservationIgnored private var bridge: IosHabitListStateBridge?
    @ObservationIgnored private let didChange: () -> Void
    /// 最后一次要求查看的日期。Core 第一次读取总是落在今天，正在进行的读取也可能把日期写回旧的，收到状态时按它校正。
    @ObservationIgnored private var requestedDate: String?
    /// 上一次认定的「今天」：跨天后，如果还停在旧的今天，就跟到新的今天。
    @ObservationIgnored private var followedToday = HabitDates.string(Date())
    @ObservationIgnored private let defaults: UserDefaults?
    private var categoryIds: Set<String> = []
    private var filteredWeek: [HabitDay]?
    /// 最近一次的 Core 数据，以及据此计算的次数和日期（见 `project`）。
    @ObservationIgnored private var latest: HabitListUiState?
    @ObservationIgnored private var projection = 0
    @ObservationIgnored private var projectedToday = ""

    init(database: DeadlinerDatabase, defaults: UserDefaults? = .pageChoices, didChange: @escaping () -> Void = {}) {
        self.database = database
        self.defaults = defaults
        self.didChange = didChange
        categoryFilter = CategoryFilter(defaults, key: Self.filterKey)
    }

    func start() {
        guard bridge == nil else { return refresh() }
        loadCategories()
        let bridge = IosHabitListStateBridge(habitRepository: database.habits, notificationOrchestrator: nil)
        self.bridge = bridge
        bridge.start { [weak self, weak bridge] state in
            MainActor.assumeIsolated {
                guard let self, let bridge, self.bridge === bridge else { return }
                self.apply(state)
            }
        }
    }

    func refresh() {
        loadCategories()
        // 数据没变时 Core 不会再发一次状态；跨天后「今天」的状态要自己重算。
        if projectedToday != HabitDates.string(Date()) { project() }
        bridge?.refresh()
    }

    private func loadCategories() {
        let known = Set(database.categories.list().filter { !$0.isDeleted }.map(\.uid))
        let changed = known != categoryIds
        categoryIds = known
        categoryFilter = categoryFilter.pruned(known: known)
        // 习惯没变时 Core 不会再发一次状态；「未分类」里多了或少了习惯，要自己重算。
        if changed, categoryFilter.isActive { project() }
    }

    func stop() {
        latest = nil
        projection += 1
        let old = bridge
        bridge = nil
        old?.close()
    }

    /// 切换查看的日期（`yyyy-MM-dd`）。
    func select(date: String) {
        guard HabitDates.date(date) != nil else { return }
        requestedDate = date
        bridge?.selectDate(rawDate: date)
    }

    /// 跨天处理：Core 记住的是上次选中的日期，应用一直开着时不会自己换到新的一天，
    /// 日期条也只显示所选日期那一周。所以停在旧的「今天」时跟到新的今天；用户特意查看的其他日期不动。
    func rollOverIfNeeded(now: Date = Date()) {
        let today = HabitDates.string(now)
        guard bridge != nil, today != followedToday else { return }
        let previous = followedToday
        followedToday = today
        if selectedDate.isEmpty || selectedDate == previous { select(date: today) }
    }

    func goToToday(now: Date = Date()) {
        followedToday = HabitDates.string(now)
        select(date: followedToday)
    }

    /// 前后翻周（保持星期几不变）。
    func shiftWeek(by weeks: Int) {
        guard let date = HabitDates.date(selectedDate),
              let target = Calendar.current.date(byAdding: .day, value: 7 * weeks, to: date) else { return }
        select(date: HabitDates.string(target))
    }

    /// 对所选日期执行 Core 的主操作。
    func applyPrimaryAction(_ habit: HabitItem) {
        guard habit.canApplyPrimaryAction else { return }
        bridge?.applyPrimaryAction(habitUid: habit.id)
        didChange()
    }

    /// 习惯页显示的一周；按分类筛选时只统计筛选出来的习惯。
    var shownWeek: [HabitDay] {
        // 换到另一周后，新的统计算好之前先显示未筛选的。
        guard categoryFilter.isActive, let filteredWeek, filteredWeek.first?.date == week.first?.date else { return week }
        return filteredWeek
    }
    /// 所选日期的完成度。
    var selectedDay: HabitDay? { shownWeek.first { $0.date == selectedDate } }

    func filtered(_ items: [HabitItem]) -> [HabitItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter {
            categoryFilter.matches($0.categoryId, known: categoryIds) &&
                (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.note.localizedCaseInsensitiveContains(query))
        }
    }

    /// 打开「全部习惯」并滚动到这个习惯；挡住它的搜索和筛选会清除。
    func show(_ habit: HabitItem) {
        scope = .all
        uncover(habit.categoryId)
        reveal = habit.id
    }

    /// 打开某一天的习惯（点习惯提醒时），打卡也记到那一天；同样清除挡住这个习惯的搜索和筛选。
    func show(_ id: String, on date: String) {
        scope = .day
        if let habit = database.habits.find(uid: id) { uncover(habit.categoryUid) }
        select(date: date)
    }

    private func uncover(_ categoryId: String?) {
        searchText = ""
        if !categoryFilter.matches(categoryId, known: categoryIds) { categoryFilter = CategoryFilter() }
    }

    func show(notice text: String) {
        notice = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.notice == text { self?.notice = nil }
        }
    }

    private func apply(_ state: HabitListUiState) {
        isLoading = state.isLoading
        errorMessage = state.error
        selectedDate = state.selectedDate
        dailyHabits = state.dailyHabits.map(HabitItem.init(core:))
        periodGoals = state.periodGoals.map(HabitItem.init(core:))
        upcomingReviews = state.upcomingReviews.map(HabitItem.init(core:))
        week = state.weekOverview.map(HabitDay.init(core:))
        if let requestedDate, !selectedDate.isEmpty, selectedDate != requestedDate { bridge?.selectDate(rawDate: requestedDate) }
        latest = state
        project()
    }

    /// 「全部习惯」要的是今天的状态，与正在看哪一天无关；习惯和打卡记录多时计算较慢，放在后台，只采用最后一次的结果。
    private func project() {
        guard let latest else { return }
        projection += 1
        projectedToday = HabitDates.string(Date())
        // Core 的状态对象不可变，可以在任意线程读取。
        nonisolated(unsafe) let state = latest
        let (generation, today, filter, known) = (projection, projectedToday, categoryFilter, categoryIds)
        _Concurrency.Task.detached(priority: .userInitiated) { [weak self] in
            let result = HabitProjection.make(habits: state.habits, records: state.records, today: today,
                                              week: state.weekOverview.map(\.date), filter: filter, known: known)
            await MainActor.run { [weak self] in
                guard let self, self.projection == generation else { return }
                self.allHabits = result.today
                self.filteredWeek = result.week
            }
        }
    }
}
