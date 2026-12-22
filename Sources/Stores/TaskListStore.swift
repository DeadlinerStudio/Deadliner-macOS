import Foundation
import Observation
import Shared

/// 任务列表的订阅层：持有 Core 的 `IosTaskListStateBridge`（appleMain），
/// 把 `TaskListUiState` 转成界面使用的 `TaskItem`。
///
/// 主列表可见性来自 Core 的 `TaskStateMachine.isVisibleInMainList`；
/// 排序见 `sorted`，只有「没有截止时间的排最后」与 Core `TaskListViewModel.getFilteredTasks` 不同。
@MainActor
@Observable
final class TaskListStore {
    enum SortOrder: String, CaseIterable, Identifiable {
        case dueDate, createdAt, title
        var id: String { rawValue }
        var label: String {
            switch self {
            case .dueDate: String(localized: "截止时间")
            case .createdAt: String(localized: "创建时间")
            case .title: String(localized: "标题")
            }
        }
    }

    private(set) var tasks: [TaskItem] = []
    private(set) var categories: [String: CategoryItem] = [:]
    private(set) var isLoading = true
    private(set) var errorMessage: String?
    var searchText = ""
    var sortOrder: SortOrder = .dueDate
    /// 分类筛选，与习惯页各自记住。
    var categoryFilter: CategoryFilter {
        didSet { if categoryFilter != oldValue { categoryFilter.save(to: defaults, key: Self.filterKey) } }
    }
    static let filterKey = "tasks.categoryFilter"
    static let uncategorized = CategoryFilter.uncategorized
    /// 完成时机筛选（超前 / 提前 / 按时 / 逾期完成）；nil 为不筛选。
    var timingFilter: CompletionTiming?
    /// 只看标星（置顶）的任务（与 iOS 搜索页「星标」相同）。
    var starredOnly = false
    /// 是否有任何筛选条件（分类、完成时机、星标）。
    var isFiltered: Bool { categoryFilter.isActive || timingFilter != nil || starredOnly }
    func clearFilters() {
        categoryFilter = CategoryFilter()
        timingFilter = nil
        starredOnly = false
    }
    /// 设置中的「任务页不显示已完成和已放弃的任务」。
    var hideFinished = UserDefaults.standard.bool(forKey: TaskDisplaySettings.hideFinishedKey)
    /// 卡片进度动画的轮次（见 `CardSweep`）。
    var sweep = CardSweep()
    /// 正在打开的编辑器（新建或编辑）。
    var editor: EditorRequest?

    /// 正在查看详情的任务。
    var detail: DetailRequest?
    /// 卡片操作的界面状态（任务页与「今天」页共用，见 `TaskInteractions.swift`）：
    /// 等待确认删除的任务、操作失败的提示、底部的简短提示。
    var pendingDelete: TaskItem?
    var actionError: String?
    var notice: String?
    /// 正在选「自定义…」延期的任务、正在确认加入系统日历的任务。
    var postponing: DetailRequest?
    var addingToCalendar: EditorRequest?
    /// 任务页打开的「分类详情…」。
    var browsingCategories = false
    /// 每次重新读取加 1；直接读数据库的界面（分类详情、已归档任务的详情）据此更新。
    private(set) var revision = 0
    @ObservationIgnored var shareWork: _Concurrency.Task<Void, Never>?

    struct DetailRequest: Identifiable {
        let id: String
    }

    struct EditorRequest: Identifiable {
        let id = UUID()
        let draft: TaskDraft
    }

    @ObservationIgnored private let database: DeadlinerDatabase
    @ObservationIgnored private var bridge: IosTaskListStateBridge?
    @ObservationIgnored private let defaults: UserDefaults?

    init(database: DeadlinerDatabase, defaults: UserDefaults? = .pageChoices) {
        self.database = database
        self.defaults = defaults
        categoryFilter = CategoryFilter(defaults, key: Self.filterKey)
    }

    /// 开始接收状态，并做第一次读取。
    func start() {
        guard bridge == nil else { return refresh() }
        let bridge = IosTaskListStateBridge(taskRepository: database.tasks, notificationOrchestrator: nil)
        self.bridge = bridge
        loadCategories()
        // Core 在主线程回调（Dispatchers.Main）。
        bridge.start { [weak self, weak bridge] state in
            MainActor.assumeIsolated {
                guard let self, let bridge, self.bridge === bridge else { return }
                self.apply(state)
            }
        }
    }

    /// 在别处写入（例如同步完成）之后重新读取。
    func refresh() {
        revision &+= 1
        loadCategories()
        bridge?.refresh()
    }

    func stop() {
        shareWork?.cancel()
        shareWork = nil
        let old = bridge
        bridge = nil
        old?.close()
    }

    /// 经过搜索、分类筛选和排序后用于显示的任务。
    var visibleTasks: [TaskItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        var filtered = query.isEmpty ? tasks : tasks.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.note.localizedCaseInsensitiveContains(query)
        }
        if categoryFilter.isActive {
            let known = Set(categories.keys)
            filtered = filtered.filter { categoryFilter.matches($0.categoryId, known: known) }
        }
        if starredOnly {
            filtered = filtered.filter(\.isStarred)
        }
        if let timingFilter {
            filtered = filtered.filter { CompletionTiming.of($0) == timingFilter }
        } else if hideFinished {
            // 按完成时机筛选时仍显示已完成的任务，否则筛选结果总是空的。
            filtered = filtered.filter { !$0.isCompleted && !$0.isAbandoned }
        }
        return Self.sorted(filtered, by: sortOrder)
    }

    private func apply(_ state: TaskListUiState) {
        isLoading = state.isLoading
        errorMessage = state.error
        tasks = state.tasks
            .filter { !$0.isDeleted && TaskStateMachine.shared.isVisibleInMainList(state: $0.state) }
            .map(TaskItem.init(core:))
    }

    private func loadCategories() {
        let list = database.categories.list().filter { !$0.isDeleted }.map(CategoryItem.init(core:))
        categories = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        categoryFilter = categoryFilter.pruned(known: Set(categories.keys))
    }

    /// 进行中在前，标星在前，再按所选字段，最后按创建时间。
    /// 按截止时间排序时，没有截止时间的排在最后（与「今天」页、iPhone 相同），免得挡住快到期的任务。
    static func sorted(_ items: [TaskItem], by order: SortOrder) -> [TaskItem] {
        items.sorted { a, b in
            if (a.state == .active) != (b.state == .active) { return a.state == .active }
            if a.isStarred != b.isStarred { return a.isStarred }
            switch order {
            case .dueDate:
                let da = a.dueAt ?? .distantFuture, db = b.dueAt ?? .distantFuture
                if da != db { return da < db }
            case .createdAt:
                let ca = a.createdAt ?? .distantPast, cb = b.createdAt ?? .distantPast
                if ca != cb { return ca > cb }
            case .title:
                let result = a.title.localizedCaseInsensitiveCompare(b.title)
                if result != .orderedSame { return result == .orderedAscending }
            }
            return (a.createdAt ?? .distantPast) < (b.createdAt ?? .distantPast)
        }
    }
}
