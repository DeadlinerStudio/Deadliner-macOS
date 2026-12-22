import XCTest
import Shared
@testable import DeadlinerTestHost

/// 统一搜索、归档范围、分类多选、全部习惯与习惯批量操作。
@MainActor
final class BrowseTests: XCTestCase {
    private var directory: URL!
    private var container: MacCoreContainer!
    private var commands: HabitCommands!
    private var changes = 0

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("browse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        container = MacCoreContainer(databaseURL: directory.appendingPathComponent(MacCoreContainer.databaseFileName), deviceId: "browse")
        changes = 0
        commands = HabitCommands(database: container.database) { [unowned self] in changes += 1 }
    }

    override func tearDown() async throws {
        container?.close()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private var today: String { HabitDates.string(Date()) }
    private func day(_ offset: Int) -> Date { Calendar.current.date(byAdding: .day, value: offset, to: Calendar.current.startOfDay(for: Date()))! }
    /// 只包含「今天 + offset」那一天的星期（周一为第 0 位）。
    private func weekday(_ offset: Int) -> Int { 1 << ((Calendar.current.component(.weekday, from: day(offset)) + 5) % 7) }

    @discardableResult
    private func habit(_ name: String, _ change: (inout HabitDraft) -> Void = { _ in }) throws -> String {
        var draft = HabitDraft()
        draft.name = name
        change(&draft)
        return try commands.save(draft)
    }

    private func todayItems() -> [HabitItem] {
        HabitProjection.make(habits: container.database.habits.list(), records: container.database.habits.allRecords(), today: today).today
    }

    private func item(_ id: String) throws -> HabitItem { try XCTUnwrap(todayItems().first { $0.id == id }) }

    private func waitUntil(_ condition: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else { return XCTFail("等待超时", file: file, line: line) }
            try await _Concurrency.Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func defaults() -> UserDefaults {
        let name = "browse-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    // MARK: - 分类多选

    func testCategoryFilterMatchesSeveralAndTreatsDeletedAsUncategorized() {
        var filter = CategoryFilter()
        XCTAssertTrue(filter.matches(nil, known: []))
        filter.set("a", true)
        filter.set("b", true)
        XCTAssertTrue(filter.matches("a", known: ["a", "b", "c"]))
        XCTAssertFalse(filter.matches("c", known: ["a", "b", "c"]))
        XCTAssertFalse(filter.matches(nil, known: ["a", "b", "c"]))
        filter.set(CategoryFilter.uncategorized, true)
        XCTAssertTrue(filter.matches(nil, known: ["a"]))
        XCTAssertTrue(filter.matches("deleted", known: ["a"]), "分类已删除的内容算未分类")
        XCTAssertEqual(filter.pruned(known: ["a"]).selected, ["a", CategoryFilter.uncategorized])
    }

    func testPagesRememberTheirOwnCategories() throws {
        let store = defaults()
        let category = try CategoryCommands(database: container.database) {}.create(name: "示例分类", iconKey: "folder", colorHex: "#4A90E2")
        TaskListStore(database: container.database, defaults: store).categoryFilter = CategoryFilter(selected: [category])
        HabitListStore(database: container.database, defaults: store).categoryFilter = CategoryFilter(selected: [CategoryFilter.uncategorized])
        XCTAssertEqual(TaskListStore(database: container.database, defaults: store).categoryFilter.selected, [category])
        let habits = HabitListStore(database: container.database, defaults: store)
        XCTAssertEqual(habits.categoryFilter.selected, [CategoryFilter.uncategorized])
        habits.categoryFilter = CategoryFilter(selected: [category])
        try CategoryCommands(database: container.database) {}.delete(id: category)
        habits.refresh()
        XCTAssertFalse(habits.categoryFilter.isActive, "分类删除后不留下看不见的筛选")
    }

    // MARK: - 全部习惯

    func testAllHabitsAreGroupedWithReasons() throws {
        let due = try habit("今天")
        let tomorrow = try habit("明天") { $0.weekdaysMask = self.weekday(1) }
        let later = try habit("后天") { $0.weekdaysMask = self.weekday(2) }
        let future = try habit("未来") { $0.startOn = self.day(3) }
        let ended = try habit("过去") { $0.startOn = self.day(-9); $0.endOn = self.day(-2) }
        let missed = try habit("一次") { $0.scheduleKind = .once; $0.startOn = self.day(-1) }
        let review = try habit("复习") { $0.scheduleKind = .algorithm; $0.startOn = self.day(-30) }
        let archived = try habit("归档")
        try commands.archive(archived)

        XCTAssertFalse(todayItems().contains { $0.id == archived })
        let expected: [(String, HabitTodayGroup, String?)] = [
            (due, .due, nil),
            (tomorrow, .notToday, localizedExpectation("今天不用打卡，下次是明天", "Not due today, next is tomorrow")),
            (later, .notToday, localizedExpectation("今天不用打卡，下次在 2 天后", "Not due today, next in 2 days")),
            (future, .notStarted, localizedExpectation("还没开始，3 天后第一次打卡", "Not started, first check-in in 3 days")),
            (ended, .ended, localizedExpectation("已结束", "Ended")),
            (missed, .ended, localizedExpectation("打卡日期已过", "The check-in date has passed")),
        ]
        for (id, group, reason) in expected {
            let value = try item(id)
            XCTAssertEqual(HabitTodayGroup.of(value), group, value.name)
            XCTAssertEqual(HabitTexts.reason(value), reason, value.name)
        }
        let value = try item(review)
        XCTAssertEqual(HabitTexts.reason(value) == nil, value.isDue)
    }

    func testAllHabitsFollowTodayAndFilterAlsoNarrowsTheWeek() async throws {
        let category = try CategoryCommands(database: container.database) {}.create(name: "示例分类", iconKey: "folder", colorHex: "#4A90E2")
        let first = try habit("甲") { $0.categoryId = category; $0.startOn = self.day(-20) }
        let second = try habit("乙") { $0.weekdaysMask = self.weekday(1); $0.startOn = self.day(-20) }
        let store = HabitListStore(database: container.database)
        store.start()
        defer { store.stop() }
        try await waitUntil { store.allHabits.count == 2 }
        XCTAssertFalse(store.dailyHabits.contains { $0.id == second })

        // 看别的日期时，「全部习惯」仍是今天的状态。
        store.select(date: HabitDates.string(day(-7)))
        try await waitUntil { store.selectedDate != self.today && store.allHabits.count == 2 }
        XCTAssertEqual(store.allHabits.first { $0.id == first }?.isDue, true)
        store.goToToday()
        try await waitUntil { store.selectedDate == self.today }

        store.categoryFilter = CategoryFilter(selected: [CategoryFilter.uncategorized])
        try await waitUntil { store.selectedDay?.total == 0 }
        XCTAssertEqual(store.week.first { $0.date == self.today }?.total, 1, "侧栏角标用的一周概览不受筛选影响")
        XCTAssertEqual(store.filtered(store.allHabits).map(\.id), [second])

        store.searchText = "乙"
        store.show(try item(first))
        XCTAssertEqual(store.scope, .all)
        XCTAssertEqual(store.searchText, "")
        XCTAssertFalse(store.categoryFilter.isActive, "筛选挡住要看的习惯时清除")
        XCTAssertEqual(store.reveal, first)
    }

    /// 只看「未分类」时删除一个分类，它的习惯归到未分类：列表、圆环和日期条要一起变。
    func testDeletingACategoryRecountsTheFilteredWeek() async throws {
        let categories = CategoryCommands(database: container.database) {}
        let category = try categories.create(name: "示例分类", iconKey: "folder", colorHex: "#4A90E2")
        try habit("甲") { $0.categoryId = category }
        try habit("乙")
        let store = HabitListStore(database: container.database)
        store.start()
        defer { store.stop() }
        store.categoryFilter = CategoryFilter(selected: [CategoryFilter.uncategorized])
        try await waitUntil { store.allHabits.count == 2 && store.selectedDay?.total == 1 }
        try categories.delete(id: category)
        store.refresh()
        XCTAssertEqual(store.filtered(store.dailyHabits).count, 2)
        try await waitUntil { store.selectedDay?.total == 2 }
    }

    func testCreatingAHabitNotDueTodayIsAnnouncedOnce() throws {
        var announced: [String] = []
        commands.onCreatedNotDueToday = { announced.append($0.name) }
        try habit("今天")
        let id = try habit("明天") { $0.weekdaysMask = self.weekday(1) }
        XCTAssertEqual(announced, ["明天"])
        var draft = try XCTUnwrap(commands.draft(for: id))
        draft.note = "改备注"
        try commands.save(draft)
        XCTAssertEqual(announced, ["明天"], "编辑已有的习惯不提示")
    }

    func testCreatedHabitHintOpensAllHabits() throws {
        let model = AppModel(container: container)
        defer { model.stop() }
        var draft = HabitDraft()
        draft.name = "明天"
        draft.weekdaysMask = weekday(1)
        let id = try model.habitCommands.save(draft)
        XCTAssertEqual(model.createdHabit?.id, id)
        model.showCreatedHabit()
        XCTAssertNil(model.createdHabit)
        XCTAssertEqual(model.page, .habits)
        XCTAssertEqual(model.habitList.scope, .all)
        XCTAssertEqual(model.habitList.reveal, id)

        // 已经在看全部习惯时不再提示，直接滚动过去。
        draft.name = "又一个"
        let next = try model.habitCommands.save(draft)
        XCTAssertNil(model.createdHabit)
        XCTAssertEqual(model.habitList.reveal, next)
    }

    func testCheckInFromAllHabitsExplainsWhyItIsRefused() throws {
        let id = try habit("今天")
        try commands.applyPrimaryAction(id)
        XCTAssertTrue(try item(id).isCompleted)
        try commands.applyPrimaryAction(id)
        XCTAssertFalse(try item(id).isCompleted, "再点一次撤销，与习惯页相同")
        let other = try habit("明天") { $0.weekdaysMask = self.weekday(1) }
        XCTAssertThrowsError(try commands.applyPrimaryAction(other)) {
            XCTAssertEqual($0.localizedDescription, localizedExpectation("这一天不用打卡", "No check-in needed on this day"))
        }
        commands.delete(id)
        XCTAssertThrowsError(try commands.applyPrimaryAction(id))
    }

    // MARK: - 批量

    func testBatchCheckInNeverClearsExistingRecords() throws {
        let done = try habit("已完成")
        try commands.applyPrimaryAction(done)
        let weekly = try habit("每周三次") { $0.goalWindow = .week; $0.targetCount = 3 }
        try commands.applyPrimaryAction(weekly)
        let quantity = try habit("喝水") { $0.trackingMode = .quantity; $0.targetCount = 100; $0.defaultIncrement = 30 }
        try commands.applyPrimaryAction(quantity)
        let fresh = try habit("未打卡")
        let off = try habit("明天") { $0.weekdaysMask = self.weekday(1) }
        let items = try [done, weekly, quantity, fresh, off].map(item)
        changes = 0
        let result = commands.batch(.checkIn(date: today), items)
        XCTAssertEqual(result.done, 2)
        XCTAssertEqual(result.skipped, 2)
        XCTAssertEqual(result.failures, [localizedExpectation("「明天」：这一天不用打卡", "“明天”: No check-in needed on this day")])
        XCTAssertEqual(changes, 1, "全部写完才刷新一次")
        XCTAssertTrue(try item(done).isCompleted)
        XCTAssertEqual(try item(weekly).doneCount, 1)
        XCTAssertEqual(try item(quantity).doneCount, 60)
        XCTAssertTrue(try item(fresh).isCompleted)
    }

    func testBatchContinuesAfterFailuresAndLeavesTheTimedHabitForConfirmation() throws {
        let first = try habit("甲"), gone = try habit("乙"), timed = try habit("丙"), last = try habit("丁")
        let items = try [first, gone, timed, last].map(item)
        commands.delete(gone)
        var conflicts: [TimerConflict] = []
        commands.isTiming = { $0 == timed }
        commands.onTimerConflict = { conflicts.append($0) }
        changes = 0
        let result = commands.batch(.archive, items)
        XCTAssertEqual(result.done, 2)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(todayItems().map(\.id), [timed])
        XCTAssertEqual(conflicts.map(\.targetId), [timed])
        XCTAssertEqual(conflicts.first?.delete, false)

        let deleted = commands.batch(.delete, [try item(timed)])
        XCTAssertEqual(deleted, HabitCommands.BatchResult())
        XCTAssertEqual(conflicts.last?.delete, true)
        XCTAssertEqual(todayItems().map(\.id), [timed], "等用户确认，先不删除")
    }

    func testBatchReportNamesFailures() {
        let store = HabitListStore(database: container.database)
        store.report(.init(done: 2, skipped: 1, failures: ["甲：原因"]), of: .checkIn(date: today))
        XCTAssertEqual(store.notice, localizedExpectation("已为 2 个习惯打卡，另有 1 个已经打过", "Checked in: 2, already done: 1"))
        XCTAssertTrue(store.actionError?.contains("甲：原因") == true)
        store.actionError = nil
        store.report(.init(done: 3), of: .delete)
        XCTAssertEqual(store.notice, localizedExpectation("已删除 3 个习惯", "Habits deleted: 3"))
        XCTAssertNil(store.actionError)
    }

    // MARK: - 归档范围

    /// 归档一个任务，并把归档时间改到若干天前。
    private func archivedTask(_ title: String, daysAgo: Int) throws {
        let tasks = TaskCommands(database: container.database) {}
        let id = try tasks.save(TaskDraft(title: title))
        try tasks.toggleComplete(id)
        try tasks.archive(id)
        let task = try XCTUnwrap(container.database.tasks.find(uid: id))
        let time = ISO8601DateFormatter().string(from: day(-daysAgo))
        container.database.tasks.update(task: task.doCopy(
            uid: task.uid, title: task.title, note: task.note, startAt: task.startAt, dueAt: task.dueAt, state: task.state,
            completedAt: task.completedAt, categoryUid: task.categoryUid, isStarred: task.isStarred, calendarEventId: task.calendarEventId,
            createdAt: task.createdAt, updatedAt: time, isDeleted: task.isDeleted, subtasks: task.subtasks))
    }

    func testArchiveRangeIsRememberedAndOlderMatchesOpenDirectly() throws {
        try archivedTask("示例 新", daysAgo: 1)
        try archivedTask("示例 旧", daysAgo: 60)
        try archivedTask("更早", daysAgo: 90)
        let choices = defaults()
        let store = ArchiveStore(database: container.database, defaults: choices)
        store.refresh()
        XCTAssertEqual(store.range, .recent)
        XCTAssertEqual(store.tasks.map(\.title), ["示例 新"])
        XCTAssertEqual(store.olderCount, 2)
        XCTAssertEqual(store.taskMatchCount("示例"), 2, "任务页的提示按全部归档计算")

        store.showMatches("更早")
        XCTAssertEqual(store.visibleTasks.map(\.title), ["更早"], "只有更早的匹配时也能直接看到")
        store.endVisit()
        XCTAssertEqual(store.range, .recent, "从任务页跳来不改变记住的选择")
        store.showMatches("新")
        XCTAssertEqual(store.range, .recent)

        store.select(.all)
        store.searchText = ""
        XCTAssertEqual(store.visibleTasks.map(\.title), ["示例 新", "示例 旧", "更早"])
        XCTAssertEqual(ArchiveStore(database: container.database, defaults: choices).range, .all)
    }

    /// 归档后标星会改动最后修改时间，搜索结果里的日期不能跟着变成今天。
    func testArchivedResultsKeepTheirCompletionDate() throws {
        let commands = TaskCommands(database: container.database) {}
        let done = try commands.save(TaskDraft(title: "完成的")), abandoned = try commands.save(TaskDraft(title: "放弃的"))
        let completed = day(-400)
        _ = container.database.tasks.applyAction(uid: done, action: TaskAction.markComplete, occurredAt: CoreClock.instant(completed))
        try commands.toggleGiveUp(abandoned)
        for id in [done, abandoned] {
            try commands.archive(id)
            try commands.setStarred(id, true)
        }
        let date = completed.formatted(date: .abbreviated, time: .omitted)
        XCTAssertEqual(SearchContent.status(ofArchived: try XCTUnwrap(commands.item(done))), localizedExpectation("完成于 \(date)", "Completed \(date)"))
        XCTAssertEqual(SearchContent.status(ofArchived: try XCTUnwrap(commands.item(abandoned))), localizedExpectation("已放弃", "Abandoned"))
    }

    // MARK: - 搜索

    private func task(_ id: Int, _ title: String, note: String = "") -> TaskItem {
        TaskItem(id: "\(id)", title: title, note: note, startAt: nil, dueAt: nil, state: .active, isStarred: false, categoryId: nil,
                 subtaskDone: 0, subtaskTotal: 0, createdAt: nil, updatedAt: nil)
    }

    func testSearchNeedsEveryWordAndRanksTitlesFirst() throws {
        let tasks = [task(1, "周报", note: "给团队的 Report"), task(2, "写 report 和周报"), task(3, "周报")]
        let ideas = [CaptureStore.Idea(id: "i", text: "周报可以用 REPORT 模板")]
        let archivedHabits = [ArchiveStore.ArchivedHabit(id: "h", name: "周报习惯", colorHex: nil, categoryId: nil, note: "report")]
        func find(_ query: String) -> SearchResults {
            SearchResults.find(query, ideas: ideas, tasks: tasks, habits: [], archivedTasks: [task(9, "旧周报 report")], archivedHabits: archivedHabits)
        }
        let results = find(" 周报\u{3000}Report ")
        XCTAssertEqual(results.tasks.map(\.id), ["2", "1"])
        XCTAssertEqual(results.count, 5)
        XCTAssertEqual(results.limited(to: .active).count, 3)
        XCTAssertEqual(results.limited(to: .archive).count, 2)
        XCTAssertEqual(find("  ").count, 0)
        XCTAssertEqual(find("周报 没有").count, 0)
    }

    /// 输入时在主线程查找，数据很多时也要够快（Debug 构建）。
    func testSearchIsFastEnoughToRunWhileTyping() {
        let tasks = (0..<5000).map { task($0, "示例任务标题 \($0) review", note: "备注内容第 \($0) 条，写一些比较长的文字用来查找") }
        let start = Date()
        let results = SearchResults.find("备注 4999", ideas: [], tasks: TaskListStore.sorted(tasks, by: .dueDate), habits: [], archivedTasks: tasks, archivedHabits: [])
        let elapsed = Date().timeIntervalSince(start)
        print("SEARCH 10000 items: \(Int(elapsed * 1000)) ms")
        XCTAssertEqual(results.count, 2)
        XCTAssertLessThan(elapsed, 0.5)
    }

    func testSearchPageOpensFromAnywhereWithCurrentArchive() throws {
        let model = AppModel(container: container)
        defer { model.stop() }
        model.start()
        let id = try model.taskCommands.save(TaskDraft(title: "示例"))
        try model.taskCommands.toggleComplete(id)
        try model.taskCommands.archive(id)
        XCTAssertTrue(model.archive.allTasks.isEmpty)
        let request = model.searchFocusRequest
        model.openSearch()
        XCTAssertEqual(model.page, .search)
        XCTAssertEqual(model.searchFocusRequest, request + 1)
        XCTAssertEqual(model.archive.allTasks.map(\.id), [id])
        try model.taskCommands.unarchive(id)
        XCTAssertTrue(model.archive.allTasks.isEmpty, "在搜索页恢复后，归档结果随之更新")
        XCTAssertEqual(AppModel.Page.allCases.last, .search, "⌘1～⌘8 不变")
    }
}
