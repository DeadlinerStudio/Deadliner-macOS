import SwiftUI
import XCTest
@testable import DeadlinerTestHost

/// 搜索、归档范围、分类多选、全部习惯和习惯多选的截图（占位数据）。
@MainActor
final class BrowseSnapshotTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let categories: [String: CategoryItem] = Dictionary(uniqueKeysWithValues: [
        CategoryItem(id: "c1", name: "示例工作", iconKey: "work", colorHex: "#6366F1", sortOrder: 0),
        CategoryItem(id: "c2", name: "示例健康", iconKey: "health", colorHex: "#10B981", sortOrder: 1),
        CategoryItem(id: "c3", name: "一个名字特别长的示例分类用来检查截断效果", iconKey: "study", colorHex: "#F59E0B", sortOrder: 2),
    ].map { ($0.id, $0) })

    private func capture(_ name: String, size: NSSize = NSSize(width: 900, height: 760), _ view: some View) throws {
        for scheme in [ColorScheme.light, .dark] {
            let page = view.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(scheme == .dark ? DeadlinerPalette.dark.pageBg : DeadlinerPalette.light.pageBg)
            try Snapshot.capture(page, size: size, scheme: scheme, name: "\(name)-\(scheme == .dark ? "dark" : "light")")
        }
    }

    private func task(_ id: String, _ title: String, note: String = "", due: Double? = nil, state: TaskItem.State = .active, category: String? = nil) -> TaskItem {
        TaskItem(id: id, title: title, note: note, startAt: due.map { _ in now.addingTimeInterval(-86400) }, dueAt: due.map { now.addingTimeInterval($0 * 86400) },
                 state: state, isStarred: id == "t1", categoryId: category, subtaskDone: 0, subtaskTotal: 0,
                 createdAt: now.addingTimeInterval(-86400 * 9), updatedAt: now.addingTimeInterval(-86400 * 40),
                 completedAt: state == .completed || state == .archived ? now.addingTimeInterval(-86400 * 50) : nil)
    }

    private func habit(_ id: String, _ name: String, note: String = "", done: Int = 0, target: Int = 1, reason: String = "DUE", days: Int? = nil,
                       kind: HabitItem.ScheduleKind = .weeklyDays, mask: Int? = nil, category: String? = nil) -> HabitItem {
        HabitItem(id: id, name: name, note: note, colorHex: nil, categoryId: category, doneCount: done, targetCount: target,
                  isCompleted: done >= target, canApplyPrimaryAction: reason == "DUE", actionKind: target > 9 ? .addQuantity : .checkOff,
                  actionAmount: target > 9 ? 250 : 1, unit: target > 9 ? "ml" : nil, goalWindow: .scheduledDay, scheduleKind: kind,
                  weekdaysMask: mask, isDue: reason == "DUE", dueReason: reason, hintKind: nil, daysUntil: days)
    }

    private var allHabits: [HabitItem] {
        [habit("h1", "示例习惯 A", note: "示例备注", done: 1, category: "c2"),
         habit("h2", "示例习惯 B", done: 500, target: 2000),
         habit("h3", "示例习惯 C", note: "示例备注", reason: "WEEKDAY_NOT_SELECTED", days: 2, mask: 0b001_0101, category: "c1"),
         habit("h4", "一个名字特别长、特别长的示例习惯，用来检查标题和右侧周期会不会互相挤压到看不见的示例习惯",
               note: "一段很长的备注，用来检查原因和备注放在同一行时会不会超出卡片，应当从末尾截断而不是换行显示",
               reason: "ALGORITHM_NOT_DUE", days: 1, kind: .algorithm, category: "c3"),
         habit("h5", "示例习惯 D", reason: "BEFORE_START", days: 12),
         habit("h6", "示例习惯 E", reason: "ALGORITHM_NOT_DUE", kind: .once),
         habit("h7", "示例习惯 F", reason: "AFTER_END", mask: 0b110_0000)]
    }

    private var week: [HabitDay] {
        (0..<7).map { HabitDay(date: "2027-01-\($0 + 11)", completed: $0 % 3, total: 3, fraction: Double($0 % 3) / 3) }
    }

    // MARK: - 搜索

    private struct SearchHost: View {
        @State var query: String
        @State var scope: SearchStore.Scope = .all
        @FocusState private var focused: Bool
        var results = SearchResults()
        var total = 0
        let categories: [String: CategoryItem]
        let now: Date

        var body: some View {
            SearchContent(query: $query, scope: $scope, focused: $focused, results: results, totalCount: total, categories: categories, now: now)
        }
    }

    func testRenderSearch() throws {
        let results = SearchResults(
            ideas: [.init(id: "i", text: "示例灵感：也许可以开始每周复盘", createdAt: Date().addingTimeInterval(-7200))],
            tasks: [task("t1", "示例任务 A", note: "示例备注", due: 2, category: "c1"), task("t2", "示例任务 B", state: .completed)],
            habits: Array(allHabits.prefix(3)),
            archivedTasks: [task("t3", "示例归档任务", note: "第一行\n第二行", state: .archived),
                            task("t4", "一个名字特别长、特别长的示例归档任务，用来检查标题会不会挤掉右侧的恢复和删除按钮以及截断效果，再长一些", state: .abandonedArchived)],
            archivedHabits: [.init(id: "h", name: "示例归档习惯", colorHex: "#10B981", categoryId: nil, note: "", archivedAt: now)]
        )
        try capture("search-results", size: NSSize(width: 900, height: 980),
                    SearchHost(query: "示例", results: results, total: results.count, categories: categories, now: now))
        try capture("search-empty", size: NSSize(width: 900, height: 480), SearchHost(query: "", categories: categories, now: now))
        try capture("search-no-results", size: NSSize(width: 900, height: 480),
                    SearchHost(query: "没有的内容", scope: .archive, total: 4, categories: categories, now: now))
    }

    // MARK: - 归档

    func testRenderArchiveRange() throws {
        let archived = [task("t3", "示例归档任务 A", state: .archived), task("t4", "示例归档任务 B", state: .abandonedArchived)]
        try capture("archive-range-recent", size: NSSize(width: 900, height: 480), ArchiveContent(
            tasks: archived, habits: [.init(id: "h", name: "示例习惯", colorHex: "#10B981", categoryId: nil)], categories: categories,
            range: .constant(.recent), olderCount: 12, onShowOlder: {}))
        try capture("archive-range-older-matches", size: NSSize(width: 900, height: 400), ArchiveContent(
            tasks: [], habits: [], categories: categories, range: .constant(.recent), searchText: "示例", olderCount: 3, onShowOlder: {}))
        try capture("archive-range-all-empty", size: NSSize(width: 900, height: 400), ArchiveContent(
            tasks: [], habits: [.init(id: "h", name: "示例习惯", colorHex: nil, categoryId: nil)], categories: categories, range: .constant(.all)))
    }

    // MARK: - 分类筛选

    func testRenderCategoryFilter() throws {
        let filter = CategoryFilter(selected: ["c1", "c3", CategoryFilter.uncategorized])
        try capture("tasks-category-filter", size: NSSize(width: 900, height: 480), TaskListContent(
            tasks: [task("t1", "示例任务 A", due: 2, category: "c1"), task("t2", "示例任务 B", due: 5)], totalCount: 6, categories: categories,
            isLoading: false, errorMessage: nil, now: now, isFiltered: true, categoryFilter: .constant(filter), onClearFilters: {}))
        try capture("tasks-filter-empty", size: NSSize(width: 900, height: 400), TaskListContent(
            tasks: [], totalCount: 6, categories: categories, isLoading: false, errorMessage: nil, now: now, isFiltered: true,
            categoryFilter: .constant(CategoryFilter(selected: ["c2"])), onClearFilters: {}))
    }

    // MARK: - 习惯

    private func habits(scope: HabitListStore.Scope, all: [HabitItem] = [], daily: [HabitItem] = [], hidden: [HabitItem] = [], search: String = "",
                        filter: CategoryFilter = CategoryFilter(), selection: Set<String>? = nil) -> HabitsContent {
        HabitsContent(daily: daily, period: [], upcoming: [], week: week, selectedDate: week[3].date, categories: categories, isLoading: false,
                      errorMessage: nil, searchText: search, scope: .constant(scope), all: all, hidden: hidden, categoryFilter: .constant(filter),
                      selection: selection, onToggle: { _ in })
    }

    func testRenderHabitScopes() throws {
        try capture("habits-all", size: NSSize(width: 900, height: 980), habits(scope: .all, all: allHabits))
        try capture("habits-all-empty", size: NSSize(width: 900, height: 400), habits(scope: .all))
        try capture("habits-day-hidden", habits(scope: .day, daily: Array(allHabits.prefix(2)), hidden: Array(allHabits.dropFirst(2)),
                                                filter: CategoryFilter(selected: ["c2", CategoryFilter.uncategorized])))
        try capture("habits-day-search", habits(scope: .day, hidden: [allHabits[2], allHabits[4]], search: "示例"))
    }

    func testRenderHabitSelection() throws {
        let selected: Set<String> = ["h2", "h3"]
        try capture("habits-select", habits(scope: .all, all: allHabits, selection: selected)
            .overlay(alignment: .bottom) { HabitBatchBar(habits: allHabits, selection: selected) })
    }

    func testRenderCreatedHabitHint() throws {
        try capture("habit-created-hint", size: NSSize(width: 820, height: 220), VStack(spacing: 16) {
            CreatedHabitCapsule(name: "示例习惯", reason: HabitTexts.reason(allHabits[2]) ?? "")
            CreatedHabitCapsule(name: allHabits[3].name, reason: HabitTexts.reason(allHabits[4]) ?? "")
            NoticeCapsule(text: String(localized: "已归档 \(2) 个习惯"))
        })
    }

    func testRenderSidebarWithSearch() throws {
        try capture("sidebar-search", size: NSSize(width: 230, height: 520), Sidebar(page: .constant(.search)))
    }

    // MARK: - 真实页面

    /// 用临时数据库打开真正的搜索页和习惯页：结果来自各页面的数据，页面出现后输入框有焦点，⇧⌘F 再次聚焦。
    func testSearchAndHabitPagesWithRealStores() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("browse-page-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = MacCoreContainer(databaseURL: directory.appendingPathComponent(MacCoreContainer.databaseFileName), deviceId: "browse")
        let model = AppModel(container: container)
        defer { model.stop() }
        model.start()
        try model.taskCommands.save(TaskDraft(title: "示例任务"))
        let archived = try model.taskCommands.save(TaskDraft(title: "示例归档任务"))
        try model.taskCommands.toggleComplete(archived)
        try model.taskCommands.archive(archived)
        var draft = HabitDraft()
        draft.name = "示例习惯"
        try model.habitCommands.save(draft)
        draft.name = "示例未来习惯"
        draft.startOn = Calendar.current.date(byAdding: .day, value: 5, to: Date())!
        try model.habitCommands.save(draft)
        model.capture.create("示例灵感")
        let deadline = Date().addingTimeInterval(5)
        while model.taskList.tasks.isEmpty || model.habitList.allHabits.count < 2, Date() < deadline {
            try await _Concurrency.Task.sleep(for: .milliseconds(20))
        }
        model.openSearch()
        model.search.query = "示例"
        let size = NSSize(width: 1000, height: 820)
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .dark ? "dark" : "light"
            try Snapshot.capture(PageHost(model: model, page: .search), size: size, scheme: scheme, name: "search-page-\(suffix)", titled: true)
            model.habitList.scope = .day
            try Snapshot.capture(PageHost(model: model, page: .habits), size: size, scheme: scheme, name: "habits-page-day-\(suffix)", titled: true)
            model.habitList.scope = .all
            try Snapshot.capture(PageHost(model: model, page: .habits), size: size, scheme: scheme, name: "habits-page-all-\(suffix)", titled: true)
        }

        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = NSHostingView(rootView: PageHost(model: model, page: .search))
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        // 慢的机器上半秒不够；焦点要自己出现，最多等 5 秒。
        func waitForFocus() async throws {
            for _ in 0..<250 where !(window.firstResponder is NSTextView) { try await _Concurrency.Task.sleep(for: .milliseconds(20)) }
        }
        try await waitForFocus()
        XCTAssertTrue(window.firstResponder is NSTextView, "页面出现后输入框获得焦点")
        window.makeFirstResponder(nil)
        try await _Concurrency.Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(window.firstResponder is NSTextView)
        model.openSearch()
        try await waitForFocus()
        XCTAssertTrue(window.firstResponder is NSTextView, "已经在搜索页时再按 ⇧⌘F 重新聚焦")
    }

    private struct PageHost: View {
        let model: AppModel
        let page: AppModel.Page

        var body: some View {
            NavigationStack {
                if page == .search {
                    SearchView(store: model.search, tasks: model.taskList, habits: model.habitList, capture: model.capture, archive: model.archive,
                               taskCommands: model.taskCommands, categoryCommands: model.categoryCommands, habitCommands: model.habitCommands)
                } else {
                    HabitsView(store: model.habitList, commands: model.habitCommands, categories: model.taskList.categories)
                }
            }
            .environment(\.searchFocusRequest, model.searchFocusRequest)
        }
    }
}
