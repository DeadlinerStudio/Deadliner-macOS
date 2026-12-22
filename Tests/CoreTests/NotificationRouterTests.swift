import AppKit
import SwiftUI
import XCTest
@testable import DeadlinerTestHost

/// 点开提醒、菜单和菜单栏命令打开的页面和弹窗：真实的主窗口内容放在屏幕外的窗口里，数据库在临时目录。
@MainActor
final class NotificationRouterTests: XCTestCase {
    private var root: URL!
    private var model: AppModel!
    private var window: NSWindow?
    private var router: NotificationRouter!
    private var shown = 0
    private var onboarding: Any?

    override func setUp() async throws {
        onboarding = UserDefaults.standard.object(forKey: Onboarding.doneKey)
        UserDefaults.standard.set(true, forKey: Onboarding.doneKey)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-router-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        model = AppModel(container: MacCoreContainer(databaseURL: root.appendingPathComponent("db.sqlite"), deviceId: "router"))
        model.hasOpenSheet = { [weak self] in self?.window?.attachedSheet != nil }
        router = NotificationRouter(model: model, mainWindow: { [weak self] in self?.window }) { [weak self] in self?.shown += 1 }
    }

    override func tearDown() async throws {
        router.stop()
        if let sheet = window?.attachedSheet { window?.endSheet(sheet) }
        // 数据库关闭后界面不能再读取它，所以先拆掉窗口内容。
        window?.contentView = nil
        window?.orderOut(nil)
        window = nil
        model.stop()
        UserDefaults.standard.set(onboarding, forKey: Onboarding.doneKey)
        try? FileManager.default.removeItem(at: root)
    }

    private func openWindow() {
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 1000, height: 700), styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainView(model: model).deadlinerTheme())
        window.orderBack(nil)
        self.window = window
        model.start()
    }

    /// 弹窗释放后里面的 `onDisappear` 才会执行，所以检查时不能让自动释放池留住它。
    private func wait(_ what: String, seconds: TimeInterval = 8, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !autoreleasepool(invoking: done), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(autoreleasepool(invoking: done), what)
    }

    private func pause(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func task(_ title: String) throws -> String {
        try model.taskCommands.save(TaskDraft(title: title, dueAt: Date().addingTimeInterval(86400)))
    }

    private func reminder(_ uid: String, kind: String = "TASK_DUE", day: String? = nil) -> ReminderInfo {
        ReminderInfo(ownerUid: uid, kind: kind, day: day)
    }

    func testTaskReminderOpensItsDetailFromAnotherPage() throws {
        let uid = try task("示例任务")
        openWindow()
        XCTAssertEqual(model.page, .today)
        router.open(reminder(uid))
        XCTAssertEqual(shown, 1)
        XCTAssertEqual(model.page, .tasks)
        XCTAssertEqual(model.taskList.detail?.id, uid)
        wait("任务详情没有显示") { self.window?.attachedSheet != nil }
        pause(0.5)
        XCTAssertEqual(model.taskList.detail?.id, uid)
        XCTAssertNotNil(window?.attachedSheet)
    }

    func testReminderBeforeTheWindowIsReadyIsRemembered() throws {
        let uid = try task("示例任务")
        // 主窗口关着：先记下来。
        router.open(reminder(uid))
        XCTAssertEqual(router.pending?.ownerUid, uid)
        XCTAssertNil(model.taskList.detail)
        openWindow()
        router.flush()
        XCTAssertNil(router.pending)
        wait("窗口打开后没有显示任务") { self.window?.attachedSheet != nil }
        XCTAssertEqual(model.taskList.detail?.id, uid)
    }

    func testDeletedArchivedAndMergedRemindersOpenTheList() throws {
        let archived = try task("归档的"), deleted = try task("删除的"), done = try task("完成的")
        try model.taskCommands.toggleComplete(archived)
        try model.taskCommands.archive(archived)
        try model.taskCommands.delete(deleted)
        try model.taskCommands.toggleComplete(done)
        openWindow()
        for uid in [archived, deleted, "", "missing"] {
            model.page = .overview
            router.open(reminder(uid))
            XCTAssertEqual(model.page, .tasks)
            XCTAssertNil(model.taskList.detail)
            XCTAssertNil(model.taskList.actionError)
        }
        // 已完成但还在列表里的照常打开。
        router.open(reminder(done))
        XCTAssertEqual(model.taskList.detail?.id, done)
        model.taskList.detail = nil
        pause(0.5)
        router.open(ReminderInfo(kind: DailySummary.kind))
        XCTAssertEqual(model.page, .overview)
    }

    func testOpenEditorIsKeptAndTheTaskShowsAfterItCloses() throws {
        let uid = try task("示例任务")
        openWindow()
        // 在「今天」页打开编辑窗口。
        model.taskList.editor = .init(draft: TaskDraft(title: "没保存的"))
        wait("编辑窗口没有打开") { self.window?.attachedSheet != nil }
        router.open(reminder(uid))
        pause(0.8)
        XCTAssertNotNil(model.taskList.editor, "不能丢掉没保存的内容")
        XCTAssertEqual(model.page, .today)
        XCTAssertNil(model.taskList.detail)
        model.taskList.editor = nil
        wait("关掉编辑窗口后没有显示任务") { self.model.taskList.detail?.id == uid && self.window?.attachedSheet != nil }
        XCTAssertEqual(model.page, .tasks)
        XCTAssertNil(router.pending)
    }

    func testAnotherOpenDetailIsReplaced() throws {
        let first = try task("第一条"), second = try task("第二条")
        openWindow()
        router.open(reminder(first))
        wait("第一条没有显示") { self.window?.attachedSheet != nil }
        pause(0.5)
        // 同一条：不用重新打开。
        router.open(reminder(first))
        XCTAssertNil(router.pending)
        XCTAssertEqual(model.taskList.detail?.id, first)
        router.open(reminder(second))
        wait("没有换成第二条") { self.model.taskList.detail?.id == second && self.window?.attachedSheet != nil }
        // 习惯提醒：先收起任务详情，再切过去。
        router.open(reminder("h", kind: "HABIT_DUE"))
        wait("没有切到习惯页") { self.model.page == .habits }
        XCTAssertNil(model.taskList.detail)
    }

    /// 在弹窗的输入框里打字，不按回车。
    private func type(_ text: String, into placeholder: String) throws {
        func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
        let sheet = try XCTUnwrap(window?.attachedSheet)
        let field = try XCTUnwrap(fields(try XCTUnwrap(sheet.contentView)).first { $0.placeholderString == placeholder })
        sheet.makeFirstResponder(field)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText(text, replacementRange: editor.selectedRange())
        pause(0.1)
    }

    func testTypedSubtaskIsSavedWhenAnotherReminderReplacesTheDetail() throws {
        let first = try task("第一条"), second = try task("第二条")
        openWindow()
        router.open(reminder(first))
        wait("第一条没有显示") { self.window?.attachedSheet != nil }
        pause(0.5)
        try autoreleasepool { try type("输入到一半的子任务", into: localizedExpectation("添加子任务，回车确认", "Add a subtask, press Return to confirm")) }
        router.open(reminder(second))
        wait("没有换成第二条") { self.model.taskList.detail?.id == second && self.window?.attachedSheet != nil }
        wait("没有保存子任务") { self.model.taskCommands.draft(for: first)?.subtasks.map(\.content) == ["输入到一半的子任务"] }
        XCTAssertEqual(model.taskCommands.draft(for: second)?.subtasks, [])
    }

    func testDetailWithAnotherSheetOnTopIsKeptUntilThatSheetCloses() throws {
        let first = try task("第一条"), second = try task("第二条")
        openWindow()
        router.open(reminder(first))
        wait("第一条没有显示") { self.window?.attachedSheet != nil }
        model.taskList.postponing = .init(id: first)
        wait("延期窗口没有打开") { self.window?.attachedSheet?.attachedSheet != nil }
        router.open(reminder(second))
        pause(0.8)
        XCTAssertEqual(model.taskList.detail?.id, first)
        XCTAssertNotNil(window?.attachedSheet?.attachedSheet, "延期窗口里填的内容不能丢")
        model.taskList.postponing = nil
        wait("关掉延期窗口后没有换成第二条") { self.model.taskList.detail?.id == second && self.window?.attachedSheet != nil }
    }

    func testMenusDoNotReplaceAnOpenEditor() throws {
        openWindow()
        model.go(to: .habits)
        model.habitList.editor = .init(draft: HabitDraft())
        wait("习惯编辑窗口没有打开") { self.window?.attachedSheet != nil }
        let habitEditor = model.habitList.editor?.id
        // ⌘N、⌘1～⌘8、⇧⌘F，以及菜单栏、快捷指令里的同类命令。
        model.newTask()
        model.openSearch()
        model.openQuickAdd()
        model.openNewCategory()
        XCTAssertFalse(model.go(to: .overview))
        pause(0.5)
        XCTAssertFalse(model.showingQuickAdd || model.showingNewCategory)
        XCTAssertEqual(model.page, .habits)
        XCTAssertEqual(model.habitList.editor?.id, habitEditor)
        XCTAssertNil(model.taskList.editor)
        XCTAssertNotNil(window?.attachedSheet)
        model.habitList.editor = nil
        wait("习惯编辑窗口没有关闭") { self.window?.attachedSheet == nil }

        // 已经在任务页时，⌘N 也不能换掉正在编辑的任务。
        model.newTask()
        XCTAssertEqual(model.page, .tasks)
        wait("任务编辑窗口没有打开") { self.window?.attachedSheet != nil }
        let taskEditor = model.taskList.editor?.id
        model.newTask()
        XCTAssertEqual(model.taskList.editor?.id, taskEditor)
        model.taskList.editor = nil
        wait("任务编辑窗口没有关闭") { self.window?.attachedSheet == nil }
        XCTAssertTrue(model.go(to: .overview))

        // 快速添加里输入到一半时，⇧⌘N 不能换掉它。
        model.openQuickAdd()
        wait("快速添加没有打开") { self.window?.attachedSheet != nil }
        model.openNewCategory()
        XCTAssertFalse(model.showingNewCategory)
        XCTAssertTrue(model.showingQuickAdd)
        model.showingQuickAdd = false
        wait("快速添加没有关闭") { self.window?.attachedSheet == nil }
    }

    /// 从菜单栏面板或提醒完成正在计时的任务：没有主窗口时先打开它，确认框才看得见。
    func testTimerConflictWithoutAMainWindowOpensIt() throws {
        let uid = try task("示例任务")
        model.focusTimer.start()
        wait("计时没有就绪") { self.model.focusTimer.isLoaded && !self.model.focusTimer.isBusy }
        model.focusTimer.startTask(uid, minutes: nil)
        wait("计时没有开始") { self.model.focusTimer.running != nil && !self.model.focusTimer.isBusy }
        model.showTimerConflict = { [unowned self] in shown += 1; openWindow() }
        try model.taskCommands.toggleComplete(uid)
        XCTAssertEqual(shown, 1)
        XCTAssertEqual(model.timerConflict?.targetId, uid)
        wait("没有询问") { self.window?.attachedSheet != nil }
        XCTAssertEqual(model.taskCommands.item(uid)?.state, .active)
        model.timerConflict = nil
        wait("确认框没有关闭") { self.window?.attachedSheet == nil }
        model.focusTimer.discard()
        wait("计时没有停止") { self.model.focusTimer.running == nil && !self.model.focusTimer.isBusy }
    }

    /// 登录时自动打开的应用没有主窗口，打开窗口的入口不能由主窗口内容提供。测试宿主从不显示主窗口内容，情况相同。
    func testMainWindowOpensWithoutItsContentEverAppearing() throws {
        func visible() -> NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible } }
        let open = try XCTUnwrap(AppDelegate.current?.openWindow)
        visible()?.close()
        XCTAssertNil(visible())
        open(id: "main")
        wait("主窗口没有打开") { visible() != nil }
    }

    func testHabitReminderShowsItsDayEvenRightAfterLaunch() throws {
        var draft = HabitDraft()
        draft.name = "示例习惯"
        draft.startOn = Calendar.current.date(byAdding: .day, value: -10, to: Date())!
        let uid = try model.habitCommands.save(draft)
        let day = HabitDates.string(Calendar.current.date(byAdding: .day, value: -3, to: Date())!)
        openWindow()
        // 数据还没读完时就点开：Core 第一次读取总是落在今天，读完后仍要停在提醒的那一天。
        router.open(reminder(uid, kind: "HABIT_DUE", day: day))
        XCTAssertEqual(model.page, .habits)
        wait("没有切到提醒的日期") { self.model.habitList.selectedDate == day && !self.model.habitList.dailyHabits.isEmpty }
        for _ in 0..<5 { model.refreshAll() }
        pause(0.6)
        XCTAssertEqual(model.habitList.selectedDate, day)
        model.habitList.goToToday()
        pause(0.3)
        XCTAssertEqual(model.habitList.selectedDate, HabitDates.string(Date()))
    }

    /// 停在「全部习惯」（状态和打卡都是今天的），又留着搜索词和分类筛选时，点开昨天的提醒要能看到这个习惯并补到昨天。
    func testHabitReminderLeavesAllHabitsAndUncoversTheHabit() throws {
        let category = try model.categoryCommands.create(name: "示例分类", iconKey: "folder", colorHex: "#4A90E2")
        var draft = HabitDraft()
        draft.name = "示例习惯"
        draft.startOn = Calendar.current.date(byAdding: .day, value: -10, to: Date())!
        let uid = try model.habitCommands.save(draft)
        let yesterday = HabitDates.string(Calendar.current.date(byAdding: .day, value: -1, to: Date())!)
        openWindow()
        let habits: HabitListStore = model.habitList
        habits.scope = .all
        habits.searchText = "别的"
        habits.categoryFilter = CategoryFilter(selected: [category])

        router.open(reminder(uid, kind: "HABIT_DUE", day: yesterday))
        wait("没有切到昨天") { habits.selectedDate == yesterday && !habits.filtered(habits.dailyHabits).isEmpty }
        XCTAssertEqual(habits.scope, .day)
        habits.applyPrimaryAction(habits.dailyHabits[0])
        wait("没有打卡") { !self.model.container.database.habits.records(habitUid: uid).isEmpty }
        XCTAssertEqual(model.container.database.habits.records(habitUid: uid).map(\.occurredOn), [yesterday])

        // 没有挡住这个习惯的筛选保留。
        habits.categoryFilter = CategoryFilter(selected: [CategoryFilter.uncategorized])
        router.open(reminder(uid, kind: "HABIT_DUE", day: yesterday))
        XCTAssertTrue(habits.categoryFilter.isActive)
    }
}
