import SwiftUI
import XCTest
import Shared
@testable import DeadlinerTestHost

extension NSWindow {
    /// 在屏幕外打开一个窗口，用来检查弹窗。
    static func offscreen<V: View>(_ view: V, size: NSSize = NSSize(width: 700, height: 800)) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AnyView(view.frame(width: size.width, height: size.height)))
        window.orderBack(nil)
        return window
    }

    /// 先拆掉界面再关闭：弹窗里每分钟刷新的内容如果还在，会在测试关闭数据库之后再去读它而崩溃。
    func closeOffscreen() {
        (contentView as? NSHostingView<AnyView>)?.rootView = AnyView(EmptyView())
        for _ in 0..<150 where attachedSheet != nil { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        contentView = nil
        orderOut(nil)
    }
}

extension Snapshot {
    /// 作为真正的弹窗打开再截图：弹窗里工具栏按钮的位置与普通窗口不同。`scrollToEnd` 滚动到底部。
    @discardableResult
    static func captureSheet<V: View>(_ view: V, scheme: ColorScheme, name: String, scrollToEnd: Bool = false) throws -> NSSize {
        let window = NSWindow.offscreen(Color.clear.sheet(isPresented: .constant(true)) {
            view.environment(\.palette, scheme == .dark ? .dark : .light).environment(\.colorScheme, scheme)
        })
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        defer { window.closeOffscreen() }
        for _ in 0..<100 where window.attachedSheet == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let target = try XCTUnwrap(window.attachedSheet?.contentView?.superview)
        if scrollToEnd {
            func scrollViews(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews) }
            if let scroll = scrollViews(target).first, let document = scroll.documentView {
                document.scroll(NSPoint(x: 0, y: document.isFlipped ? document.bounds.height : 0))
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            }
        }
        let rep = try XCTUnwrap(target.bitmapImageRepForCachingDisplay(in: target.bounds))
        target.cacheDisplay(in: target.bounds, to: rep)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("\(name).png"))
        return target.bounds.size
    }
}

/// 任务详情里的延期、状态操作和子任务，以及它们的弹窗。
@MainActor
final class TaskDetailActionsTests: XCTestCase {
    private var directory: URL!
    private var container: MacCoreContainer!
    private var model: AppModel!
    private var commands: TaskCommands { model.taskCommands }
    private var store: TaskListStore { model.taskList }
    private let due = CoreDates.parseLocal("2026-12-25T18:00:00")!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        container = MacCoreContainer(databaseURL: directory.appendingPathComponent("qa.db"), deviceId: "detail")
        model = AppModel(container: container)
        model.taskList.start()
        try await waitUntil { !self.store.isLoading }
    }

    override func tearDown() async throws {
        if let model { try await waitUntil { !model.focusTimer.isBusy } }
        model?.stop()
        try await _Concurrency.Task.sleep(for: .milliseconds(100))
        container?.close()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    @discardableResult
    private func makeTask(_ title: String = "示例任务", due: Date? = nil, subtasks: [(String, Bool)] = []) async throws -> String {
        let id = try commands.save(TaskDraft(title: title, note: "", dueAt: due ?? self.due,
                                             subtasks: subtasks.map { .init(id: $0.0, content: $0.0, isCompleted: $0.1) }))
        try await waitUntil { self.store.tasks.contains { $0.id == id } }
        return id
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("等待超时") }
            try await _Concurrency.Task.sleep(for: .milliseconds(20))
        }
    }

    private func subtasks(_ id: String) -> [String] {
        (commands.draft(for: id)?.subtasks ?? []).map { "\($0.content)\($0.isCompleted ? "✓" : "")" }
    }

    // MARK: - 延期

    func testPreviewMatchesTheSavedDeadlineWithinCoreLimits() async throws {
        XCTAssertEqual(TaskCommands.maximumDelay(inHours: true), 168)
        XCTAssertEqual(TaskCommands.maximumDelay(inHours: false), 7)
        let id = try await makeTask()
        for (amount, hours, expected) in [(1, true, "2026-12-25T19:00:00"), (168, true, "2027-01-01T19:00:00"), (7, false, "2027-01-08T19:00:00")] {
            let preview = TaskCommands.postponed(commands.item(id)?.dueAt, amount: amount, inHours: hours)
            XCTAssertEqual(preview, CoreDates.parseLocal(expected))
            XCTAssertEqual(try commands.postpone(id, amount: amount, inHours: hours, from: commands.item(id)?.dueAt), preview)
            XCTAssertEqual(commands.item(id)?.dueAt, preview)
        }
        for (amount, hours) in [(0, true), (169, true), (0, false), (8, false), (-1, true), (Int.max, true)] {
            XCTAssertNil(TaskCommands.postponed(due, amount: amount, inHours: hours))
            XCTAssertThrowsError(try commands.postpone(id, amount: amount, inHours: hours))
        }
        XCTAssertNil(TaskCommands.postponed(nil, amount: 1, inHours: true))
    }

    func testPostponeStopsWhenTheShownDeadlineIsOutdated() async throws {
        let id = try await makeTask()
        let shown = commands.item(id)?.dueAt
        try commands.postpone(id, amount: 1, inHours: false)
        XCTAssertThrowsError(try commands.postpone(id, amount: 2, inHours: true, from: shown)) {
            XCTAssertEqual($0 as? TaskCommandError, .deadlineChanged)
        }
        XCTAssertEqual(commands.item(id)?.dueAt, CoreDates.parseLocal("2026-12-26T18:00:00"))
        try commands.toggleComplete(id)
        XCTAssertThrowsError(try commands.postpone(id, amount: 2, inHours: true, from: commands.item(id)?.dueAt)) {
            XCTAssertEqual($0 as? TaskCommandError, .invalidTransition)
        }
    }

    // MARK: - 子任务

    func testSubtaskEditsKeepChangesMadeElsewhere() async throws {
        let id = try await makeTask(subtasks: [("甲", false), ("乙", true)])
        // 详情打开期间，别处改了标题并添加了一条。
        var other = try XCTUnwrap(commands.draft(for: id))
        other.title = "别处改的标题"
        other.subtasks.append(.init(id: "丙", content: "丙", isCompleted: false))
        try commands.save(other)

        try commands.updateSubtask("甲", of: id) { $0.content = "甲改" }
        try commands.updateSubtask("乙", of: id) { $0.isCompleted = false }
        try commands.addSubtask("丁", to: id)
        XCTAssertEqual(subtasks(id), ["甲改", "乙", "丙", "丁"])
        try commands.removeSubtask("乙", of: id)
        try commands.removeSubtask("乙", of: id) // 已经没有了：不报错
        XCTAssertEqual(subtasks(id), ["甲改", "丙", "丁"])
        XCTAssertEqual(commands.item(id)?.title, "别处改的标题")

        XCTAssertThrowsError(try commands.updateSubtask("乙", of: id) { $0.content = "丢失" }) {
            XCTAssertEqual($0 as? TaskCommandError, .subtaskNotFound)
        }
        XCTAssertEqual(subtasks(id), ["甲改", "丙", "丁"])
        XCTAssertThrowsError(try commands.addSubtask("戊", to: "missing"))
    }

    /// 子任务输入了一半就点「开始专注」：先保存再开始；保存不了时留在详情里，也不开始。
    func testStartingFocusSavesTheSubtaskBeingTyped() async throws {
        let id = try await makeTask()
        model.focusTimer.start()
        try await waitUntil { self.model.focusTimer.isLoaded && !self.model.focusTimer.isBusy }
        // 平时 SwiftUI 不生成无障碍节点；打开这个标志后才能按名称找到按钮。
        func setAccessible(_ on: Bool) {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: on), with: "AXEnhancedUserInterface")
        }
        setAccessible(true)
        defer { setAccessible(false) }
        func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
        let item = try XCTUnwrap(commands.item(id))
        for exists in [true, false] {
            var closed = false
            let window = NSWindow.offscreen(TaskDetailSheet(taskId: id, task: { _ in item }, category: { _ in nil }, commands: commands,
                                                            onEdit: {}, onShare: {}, onClose: { closed = true })
                .environment(\.focusTimer, model.focusTimer), size: NSSize(width: 480, height: 1000))
            defer { window.closeOffscreen() }
            try await _Concurrency.Task.sleep(for: .milliseconds(500))
            let field = try XCTUnwrap(fields(try XCTUnwrap(window.contentView)).first { $0.isEditable })
            window.makeFirstResponder(field)
            (field.currentEditor() as? NSTextView)?.insertText("示例子任务", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await _Concurrency.Task.sleep(for: .milliseconds(200))
            if !exists { container.database.tasks.delete(uid: id, updatedAt: CoreClock.now()) }
            XCTAssertTrue(press(localizedExpectation("开始专注", "Start Focus"), in: window))
            if exists {
                try await waitUntil { self.model.focusTimer.running != nil && !self.model.focusTimer.isBusy }
                XCTAssertEqual(subtasks(id), ["示例子任务"])
                model.focusTimer.discard()
                try await waitUntil { self.model.focusTimer.running == nil && !self.model.focusTimer.isBusy }
            } else {
                try await _Concurrency.Task.sleep(for: .milliseconds(300))
                XCTAssertNil(model.focusTimer.running)
                XCTAssertNil(model.focusTimer.errorMessage)
            }
            XCTAssertEqual(closed, exists)
        }
    }

    /// 点开子任务但没有改字，这期间别的设备改了它：离开详情时不能写回旧文字。任务已被删除时直接关闭，不报错。
    func testLeavingTheDetailKeepsChangesMadeElsewhere() async throws {
        let id = try await makeTask()
        try commands.addSubtask("示例子任务", to: id)
        let subtask = try XCTUnwrap(commands.draft(for: id)?.subtasks.first)
        func setAccessible(_ on: Bool) {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: on), with: "AXEnhancedUserInterface")
        }
        setAccessible(true)
        defer { setAccessible(false) }
        func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
        var closed = 0
        let host = NSWindow.offscreen(Color.clear.sheet(isPresented: .constant(true)) { [store, commands] in
            TaskDetailSheet(taskId: id, task: { uid in store.tasks.first { $0.id == uid } }, category: { _ in nil }, commands: commands,
                            onEdit: {}, onShare: {}, onClose: { closed += 1 })
        })
        defer { host.closeOffscreen() }
        try await waitUntil { host.attachedSheet != nil }
        try await _Concurrency.Task.sleep(for: .milliseconds(500))
        let window = try XCTUnwrap(host.attachedSheet)
        let before = fields(try XCTUnwrap(window.contentView)).filter(\.isEditable).count
        XCTAssertTrue(press("示例子任务", in: window))
        try await _Concurrency.Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(fields(try XCTUnwrap(window.contentView)).filter(\.isEditable).count, before + 1)
        try commands.updateSubtask(subtask.id, of: id) { $0.content = "别处改过的" }
        try await waitUntil { self.store.tasks.first { $0.id == id }?.updatedAt == self.commands.item(id)?.updatedAt }
        try await _Concurrency.Task.sleep(for: .milliseconds(300))
        _ = press(localizedExpectation("关闭", "Close"), in: window) // 系统按钮按下后也返回 false，看下面的结果
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(subtasks(id), ["别处改过的"])

        let field = try XCTUnwrap(fields(try XCTUnwrap(window.contentView)).first { $0.isEditable })
        window.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.insertText("没来得及添加", replacementRange: NSRange(location: NSNotFound, length: 0))
        try commands.delete(id)
        try await waitUntil { self.store.tasks.isEmpty }
        try await _Concurrency.Task.sleep(for: .milliseconds(300))
        _ = press(localizedExpectation("关闭", "Close"), in: window) // 系统按钮按下后也返回 false，看下面的结果
        XCTAssertEqual(closed, 2)
        XCTAssertNil(window.attachedSheet, "没有弹出「操作失败」")
    }

    /// 主线程正忙时连按两次回车，新建窗口只能保存一份。
    func testPressingReturnTwiceSavesOnlyOnce() async throws {
        var task = TaskDraft(title: "示例任务")
        task.dueAt = due
        var habit = HabitDraft()
        habit.name = "示例习惯"
        let editors: [AnyView] = [
            AnyView(TaskEditorSheet(commands: commands, categoryCommands: model.categoryCommands, draft: task, onClose: {})),
            AnyView(HabitEditorSheet(commands: model.habitCommands, categories: [], draft: habit, onClose: {}))
        ]
        for editor in editors {
            let window = NSWindow.offscreen(Color.clear.sheet(isPresented: .constant(true)) { editor })
            defer { window.closeOffscreen() }
            try await waitUntil { window.attachedSheet != nil }
            try await _Concurrency.Task.sleep(for: .milliseconds(300))
            let sheet = try XCTUnwrap(window.attachedSheet)
            for _ in 0..<2 {
                let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                           windowNumber: sheet.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                                           isARepeat: false, keyCode: 36))
                XCTAssertTrue(sheet.performKeyEquivalent(with: event))
            }
            try await _Concurrency.Task.sleep(for: .milliseconds(300))
        }
        XCTAssertEqual(container.database.tasks.list().filter { $0.title == "示例任务" }.count, 1)
        XCTAssertEqual(container.database.habits.list().filter { $0.name == "示例习惯" }.count, 1)
    }

    // MARK: - 状态操作

    func testActionsCloseTheDetailOnlyAfterArchivingOrDeleting() async throws {
        let id = try await makeTask()
        store.detail = .init(id: id)
        func actions() throws -> TaskCard.Actions {
            store.cardActions(for: try XCTUnwrap(commands.item(id)), commands: commands, tapOpensDetail: true)
        }
        try actions().toggleGiveUp()
        XCTAssertEqual(commands.item(id)?.state, .abandoned)
        XCTAssertNotNil(store.detail)
        try actions().toggleGiveUp()
        XCTAssertEqual(commands.item(id)?.state, .active)

        try actions().archive() // 进行中的任务不能归档：报错，详情不关
        XCTAssertNotNil(store.actionError)
        XCTAssertNotNil(store.detail)
        store.actionError = nil

        try actions().toggleGiveUp()
        try actions().archive()
        XCTAssertEqual(commands.item(id)?.state, .abandonedArchived)
        XCTAssertNil(store.detail)
        XCTAssertNil(store.actionError)

        store.detail = .init(id: id)
        try actions().unarchive()
        XCTAssertEqual(commands.item(id)?.state, .abandoned)
        XCTAssertNotNil(store.detail)
        try commands.delete(id)
        store.closeDetail(of: "another", commands: commands)
        XCTAssertNotNil(store.detail)
        store.closeDetail(of: id, commands: commands)
        XCTAssertNil(store.detail)
    }

    func testQuickPostponeTellsTheNewDeadline() async throws {
        let id = try await makeTask()
        let actions = store.cardActions(for: try XCTUnwrap(commands.item(id)), commands: commands, tapOpensDetail: true)
        actions.postpone(1, false)
        let text = TaskDetailSheet.format(CoreDates.parseLocal("2026-12-26T18:00:00")!)
        XCTAssertEqual(store.notice, localizedExpectation("已延期到 \(text)", "Postponed to \(text)"))
        actions.postponeCustom()
        XCTAssertEqual(store.postponing?.id, id)
        actions.addToCalendar?()
        XCTAssertEqual(store.addingToCalendar?.draft.id, id)
        XCTAssertNil(actions.select, "「今天」页没有多选，不显示「选择」")
    }

    /// 弹窗都挂在详情上：删除确认、延期窗口和计时冲突要出现在详情之上，而不是被它挡住。
    func testPromptsAppearAboveTheDetail() async throws {
        let id = try await makeTask()
        let window = NSWindow.offscreen(Color.clear.taskSheets(store: store, commands: commands, categoryCommands: model.categoryCommands)
            .environment(\.appModel, model).environment(\.focusTimer, model.focusTimer))
        defer { window.closeOffscreen() }

        store.detail = .init(id: id)
        try await waitUntil { window.attachedSheet != nil }
        let detail = try XCTUnwrap(window.attachedSheet)

        store.postponing = .init(id: id)
        try await waitUntil { detail.attachedSheet != nil }
        store.postponing = nil
        try await waitUntil { detail.attachedSheet == nil }

        store.pendingDelete = commands.item(id)
        try await waitUntil { detail.attachedSheet != nil }
        store.pendingDelete = nil
        try await waitUntil { detail.attachedSheet == nil }

        // 正在专注时完成：详情里问要不要结束专注，确认后才完成。
        model.focusTimer.start()
        try await waitUntil { self.model.focusTimer.isLoaded && !self.model.focusTimer.isBusy }
        model.focusTimer.startTask(id, minutes: nil)
        try await waitUntil { self.model.focusTimer.running != nil && !self.model.focusTimer.isBusy }
        try commands.toggleComplete(id)
        XCTAssertEqual(model.timerConflict?.targetId, id)
        try await waitUntil { detail.attachedSheet != nil }
        XCTAssertEqual(commands.item(id)?.state, .active)
        let conflict = try XCTUnwrap(model.timerConflict)
        var message: String?? = .none
        model.resolveTimerConflict(conflict) { message = .some($0) }
        model.timerConflict = nil
        try await waitUntil { message != nil && detail.attachedSheet == nil }
        XCTAssertNil(message!)
        XCTAssertEqual(commands.item(id)?.state, .completed)
        XCTAssertNotNil(store.detail)

        // 在确认框里删除后，确认框和详情一起关闭；之后还能再打开别的详情。
        store.pendingDelete = commands.item(id)
        try await waitUntil { detail.attachedSheet != nil }
        try commands.delete(id)
        store.closeDetail(of: id, commands: commands)
        store.pendingDelete = nil
        try await waitUntil { window.attachedSheet == nil }
        store.detail = .init(id: try await makeTask("另一个任务"))
        try await waitUntil { window.attachedSheet != nil }
        store.detail = nil
        try await waitUntil { window.attachedSheet == nil }
    }

    /// 每个能打开任务详情的页面上，计时冲突都只由详情询问，主窗口不再排一个同样的确认框。
    func testTimerConflictIsAskedOnlyOnTheDetailOnEveryPage() async throws {
        let onboarding = UserDefaults.standard.object(forKey: Onboarding.doneKey)
        UserDefaults.standard.set(true, forKey: Onboarding.doneKey)
        defer { UserDefaults.standard.set(onboarding, forKey: Onboarding.doneKey) }
        let id = try await makeTask()
        model.focusTimer.start()
        try await waitUntil { self.model.focusTimer.isLoaded && !self.model.focusTimer.isBusy }
        model.focusTimer.startTask(id, minutes: nil)
        try await waitUntil { self.model.focusTimer.running != nil && !self.model.focusTimer.isBusy }
        let window = NSWindow.offscreen(MainView(model: model).deadlinerTheme(), size: NSSize(width: 1000, height: 800))
        defer { window.closeOffscreen() }
        for page in [AppModel.Page.today, .tasks, .search] {
            model.page = page
            store.detail = .init(id: id)
            try await waitUntil { window.attachedSheet != nil }
            try commands.toggleComplete(id)
            try await waitUntil { window.attachedSheet?.attachedSheet != nil }
            try await _Concurrency.Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(window.sheets.count, 1, page.rawValue)
            model.timerConflict = nil
            try await waitUntil { window.attachedSheet?.attachedSheet == nil }
            store.detail = nil
            try await waitUntil { window.attachedSheet == nil }
        }
        model.focusTimer.discard()
        try await waitUntil { self.model.focusTimer.running == nil && !self.model.focusTimer.isBusy }
    }

    /// 菜单按状态给出的操作；菜单弹出层截不到，直接排出内容。
    func testRenderStateMenu() async throws {
        var items: [TaskItem] = []
        for state in ["进行中 Active", "已完成 Completed", "已放弃 Abandoned", "已归档 Archived"] {
            let id = try await makeTask(state)
            switch items.count {
            case 1: try commands.toggleComplete(id)
            case 2: try commands.toggleGiveUp(id)
            case 3: try commands.toggleGiveUp(id); try commands.archive(id)
            default: break
            }
            items.append(try XCTUnwrap(commands.item(id)))
        }
        for scheme in [ColorScheme.light, .dark] {
            try Snapshot.capture(HStack(alignment: .top, spacing: 24) {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.title).font(.headline)
                        TaskStateMenu(task: item, actions: self.store.cardActions(for: item, commands: self.commands, tapOpensDetail: true))
                    }
                    .frame(width: 280, alignment: .leading)
                }
            }
            .padding(20).background(scheme == .dark ? DeadlinerPalette.dark.pageBg : DeadlinerPalette.light.pageBg),
            size: NSSize(width: 1232, height: 150), scheme: scheme, name: "task-state-menu-\(scheme == .dark ? "dark" : "light")")
        }
    }

    // MARK: - 截图

    func testRenderDetailAndPostponeSheets() async throws {
        let calendar = Calendar.current
        let due = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: calendar.date(byAdding: .day, value: 2, to: Date())!)!
        let active = try await makeTask("示例任务 · Prepare the quarterly review", due: due, subtasks: [
            ("整理数据 Collect the numbers", false),
            ("把上次讨论的意见逐条写进附录，并确认每一条都有负责人和完成时间 Write every comment from the last discussion into the appendix", false),
            ("确认日期 Confirm the date", true), ("预订会议室 Book a room", true)])
        let empty = try await makeTask("已放弃的任务", due: due)
        try commands.toggleGiveUp(empty)
        let late = try await makeTask("逾期的任务 Overdue", due: Date().addingTimeInterval(-9 * 86400))
        try await waitUntil { self.store.tasks.count == 3 && self.store.tasks.first { $0.id == empty }?.state == .abandoned }
        func detail(_ id: String, expanded: Bool = false) -> some View {
            TaskDetailSheet(taskId: id, task: { id in self.store.tasks.first { $0.id == id } }, category: { _ in nil }, commands: commands, onEdit: {}, onShare: {}, onShareAndroid: {},
                            actions: { self.store.cardActions(for: $0, commands: self.commands, tapOpensDetail: true) },
                            onClose: {}, showsCompletedSubtasks: expanded)
        }
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .dark ? "dark" : "light"
            try Snapshot.captureSheet(detail(active), scheme: scheme, name: "task-detail-active-\(suffix)")
            try Snapshot.captureSheet(detail(active), scheme: scheme, name: "task-detail-subtasks-\(suffix)", scrollToEnd: true)
            try Snapshot.captureSheet(detail(active, expanded: true), scheme: scheme, name: "task-detail-completed-\(suffix)", scrollToEnd: true)
            try Snapshot.captureSheet(detail(empty), scheme: scheme, name: "task-detail-abandoned-\(suffix)")
            try Snapshot.captureSheet(TaskEditorSheet(commands: commands, categoryCommands: model.categoryCommands, draft: try XCTUnwrap(commands.draft(for: active))) {},
                                      scheme: scheme, name: "task-editor-calendar-\(suffix)")
            try Snapshot.captureSheet(PostponeSheet(taskId: active, commands: commands) { _ in }, scheme: scheme, name: "postpone-\(suffix)")
            try Snapshot.captureSheet(PostponeSheet(taskId: late, commands: commands) { _ in }, scheme: scheme, name: "postpone-overdue-\(suffix)")
        }
    }
}
