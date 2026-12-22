import SwiftUI
import XCTest
import Shared
@testable import DeadlinerTestHost

/// 分类详情：各分类的内容，以及直接处理其中的任务和习惯。
@MainActor
final class CategoryBrowserTests: XCTestCase {
    private var directory: URL!
    private var model: AppModel!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        model = AppModel(container: MacCoreContainer(databaseURL: directory.appendingPathComponent("qa.db"), deviceId: "browser"))
    }

    override func tearDown() async throws {
        model?.stop()
        try await _Concurrency.Task.sleep(for: .milliseconds(100))
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private var tasks: TaskCommands { model.taskCommands }
    private var habits: HabitCommands { model.habitCommands }
    private func contents(_ id: String?) -> CategoryCommands.Contents { model.categoryCommands.contents(of: id) }

    func testGroupsTasksAndHabitsByCategoryAndState() throws {
        let work = try model.categoryCommands.create(name: "示例工作", iconKey: "briefcase", colorHex: "#3B82F6")
        for (title, due, starred) in [("无截止", nil, false), ("晚", 5.0, false), ("早", 1.0, false), ("标星", 9.0, true)] as [(String, Double?, Bool)] {
            try tasks.save(TaskDraft(title: title, note: "", dueAt: due.map { Date().addingTimeInterval($0 * 86400) }, categoryId: work, isStarred: starred))
        }
        let archived = try tasks.save(TaskDraft(title: "归档", note: "", categoryId: work))
        try tasks.toggleComplete(archived)
        try tasks.archive(archived)
        let kept = try habits.save(HabitDraft(name: "习惯", categoryId: work))
        let old = try habits.save(HabitDraft(name: "旧习惯", categoryId: work))
        try habits.archive(old)
        try habits.save(HabitDraft(name: "未分类习惯"))

        XCTAssertEqual(contents(work).tasks.map(\.title), ["标星", "早", "晚", "无截止", "归档"])
        XCTAssertEqual(contents(work).habits.map(\.name), ["习惯"])
        XCTAssertEqual(contents(work).archivedHabits.map(\.name), ["旧习惯"])
        XCTAssertEqual(contents(nil).habits.map(\.name), ["未分类习惯"])
        XCTAssertTrue(contents("missing").isEmpty)

        // 打卡后显示完成，再点清零；归档的习惯恢复后回到习惯里。
        XCTAssertEqual(contents(work).habits.first?.isCompleted, false)
        try habits.applyPrimaryAction(kept)
        XCTAssertEqual(contents(work).habits.first?.isCompleted, true)
        try habits.applyPrimaryAction(kept)
        XCTAssertEqual(contents(work).habits.first?.isCompleted, false)
        XCTAssertThrowsError(try habits.applyPrimaryAction("missing"))
        try model.archive.restoreHabit(old)
        XCTAssertEqual(Set(contents(work).habits.map(\.name)), ["习惯", "旧习惯"])

        // 分类删除后，里面的内容归到「未分类」。
        try model.categoryCommands.delete(id: work)
        XCTAssertEqual(contents(nil).tasks.count, 5)
        XCTAssertEqual(contents(nil).habits.count, 3)
    }

    /// 分类详情开着时，任务详情、习惯编辑和计时冲突都要出现在它上面。
    func testOpensDetailsAndPromptsAboveTheBrowser() async throws {
        func waitUntil(line: UInt = #line, _ condition: () -> Bool) async throws {
            for _ in 0..<250 where !condition() { try await _Concurrency.Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(condition(), line: line)
        }
        let task = try tasks.save(TaskDraft(title: "示例任务", note: ""))
        let habit = try habits.save(HabitDraft(name: "示例习惯"))
        let store: TaskListStore = model.taskList
        // 关闭后的弹窗内容可能还会刷新一次；任务在列表里就不会去读已关闭的数据库。
        store.start()
        try await waitUntil { store.tasks.contains { $0.id == task } }
        let window = NSWindow.offscreen(TaskListView(store: store, commands: tasks, categoryCommands: model.categoryCommands)
            .environment(\.appModel, model).environment(\.focusTimer, model.focusTimer))
        defer { window.closeOffscreen() }
        store.browsingCategories = true
        try await waitUntil { window.attachedSheet != nil }
        let browser = try XCTUnwrap(window.attachedSheet)

        store.detail = .init(id: task)
        try await waitUntil { browser.attachedSheet != nil }
        store.pendingDelete = tasks.item(task)
        try await waitUntil { browser.attachedSheet?.attachedSheet != nil }
        store.pendingDelete = nil
        store.detail = nil
        try await waitUntil { browser.attachedSheet == nil }

        model.habitList.editor = .init(draft: try XCTUnwrap(habits.draft(for: habit)))
        try await waitUntil { browser.attachedSheet != nil }
        model.habitList.editor = nil
        try await waitUntil { browser.attachedSheet == nil }

        // 正在专注的习惯归档时，在分类详情上面询问。
        model.focusTimer.start()
        try await waitUntil { model.focusTimer.isLoaded && !model.focusTimer.isBusy }
        model.focusTimer.startHabit(habit, minutes: nil)
        try await waitUntil { model.focusTimer.running != nil && !model.focusTimer.isBusy }
        try habits.archive(habit)
        try await waitUntil { model.timerConflict != nil && browser.attachedSheet != nil }
        model.timerConflict = nil
        try await waitUntil { browser.attachedSheet == nil }
        model.focusTimer.discard()
        try await waitUntil { model.focusTimer.running == nil && !model.focusTimer.isBusy }
        store.browsingCategories = false
        try await waitUntil { window.attachedSheet == nil }
    }

    func testRenderCategoryContents() throws {
        let work = try model.categoryCommands.create(name: "示例工作", iconKey: "briefcase", colorHex: "#3B82F6")
        try tasks.save(TaskDraft(title: "准备季度汇报 Prepare the quarterly review", note: "先整理数据", dueAt: Date().addingTimeInterval(86400 * 2),
                                 categoryId: work, isStarred: true))
        try tasks.save(TaskDraft(title: "没有截止时间的任务 No deadline", note: "", categoryId: work))
        let done = try tasks.save(TaskDraft(title: "已完成的任务 Completed", note: "", dueAt: Date(), categoryId: work))
        try tasks.toggleComplete(done)
        let archived = try tasks.save(TaskDraft(title: "已归档的任务 Archived", note: "", categoryId: work))
        try tasks.toggleGiveUp(archived)
        try tasks.archive(archived)
        try habits.save(HabitDraft(name: "晨间阅读 Morning reading", categoryId: work))
        let old = try habits.save(HabitDraft(name: "已归档的习惯 Archived habit", categoryId: work))
        try habits.archive(old)
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .dark ? "dark" : "light"
            let background = scheme == .dark ? DeadlinerPalette.dark.pageBg : DeadlinerPalette.light.pageBg
            try Snapshot.captureSheet(CategoryBrowserSheet(model: model, onClose: {}, filterTasks: { _ in }), scheme: scheme,
                                      name: "category-browser-\(suffix)")
            try Snapshot.captureSheet(CategoryBrowserSheet(model: model, onClose: {}, filterTasks: { _ in }, path: [.init(id: work)]),
                                      scheme: scheme, name: "category-browser-opened-\(suffix)")
            try Snapshot.capture(CategoryContentsView(model: model, contents: contents(work)).background(background),
                                 size: NSSize(width: 520, height: 780), scheme: scheme, name: "category-contents-\(suffix)", settle: 1.2)
            try Snapshot.capture(CategoryContentsView(model: model, contents: .init()).background(background),
                                 size: NSSize(width: 520, height: 300), scheme: scheme, name: "category-contents-empty-\(suffix)")
        }
    }
}
