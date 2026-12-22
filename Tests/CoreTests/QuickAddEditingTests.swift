import SwiftUI
import XCTest
import Shared
@testable import DeadlinerTestHost

/// 快速添加里直接改识别结果：手动改过的值不被覆盖，没有把握的部分逐项确认。
@MainActor
final class QuickAddEditingTests: XCTestCase {
    private var directory: URL!
    private var model: AppModel!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("quick-add-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        model = AppModel(container: MacCoreContainer(databaseURL: directory.appendingPathComponent("db.sqlite"), deviceId: "qa"))
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: 2027, month: 3, day: day, hour: hour, minute: minute))!
    }

    private func state(_ text: String) -> QuickAddState {
        let state = QuickAddState()
        state.text = text
        return state
    }

    private func recognize(_ state: QuickAddState, _ json: String) async {
        state.recognize { _, _ in json }
        for _ in 0..<50 where state.recognizing { await _Concurrency.Task.yield() }
        XCTAssertFalse(state.recognizing)
    }

    func testManualValuesSurviveTypingAndRecognition() async {
        let entry = state("明天下午3点交报告")
        XCTAssertNotNil(entry.dueAt)
        entry.dueAt = date(5, 17)
        entry.startAt = date(4, 9)
        entry.note = "带附件"
        entry.categoryId = "category"
        entry.text = "后天上午10点交报告给老师"
        XCTAssertEqual(entry.taskDraft, TaskDraft(title: "交报告给老师", note: "带附件", startAt: date(4, 9), dueAt: date(5, 17), categoryId: "category"))
        await recognize(entry, #"{"title":"提交报告","dueAt":"2027-04-01T08:00","note":"AI 备注","ready":true,"source":"AI"}"#)
        XCTAssertEqual(entry.taskDraft, TaskDraft(title: "提交报告", note: "带附件", startAt: date(4, 9), dueAt: date(5, 17), categoryId: "category"))
        XCTAssertTrue(entry.canAdd)

        // 去掉的值也不会因为继续打字又冒出来。
        entry.dueAt = nil
        entry.note = ""
        entry.text = "后天上午10点交报告给老师和同学"
        XCTAssertNil(entry.dueAt)
        await recognize(entry, #"{"title":"提交报告","dueAt":"2027-04-01T08:00","note":"AI 备注","ready":true,"source":"AI"}"#)
        XCTAssertNil(entry.dueAt)
        XCTAssertEqual(entry.note, "")
        XCTAssertTrue(entry.canAdd)
    }

    /// 打开日期面板又关上会把原来的时间写回一次。这不是用户的修改，之后打的字仍要更新时间。
    func testReopeningAPickerDoesNotFreezeTheRecognizedValue() {
        let entry = state("明天下午3点交报告")
        entry.dueAt = entry.dueAt
        entry.text = "明天下午5点交报告"
        XCTAssertEqual(entry.dueAt.map { Calendar.current.component(.hour, from: $0) }, 17)
        let habit = state("每天读书 7:30")
        habit.reminder = habit.reminder
        habit.text = "每天读书 8:30"
        XCTAssertEqual(habit.reminder.map(HabitCommands.localTime), "08:30")
    }

    func testConfirmingTheDeadlineIsEnoughWhenOnlyTheTimeWasUnclear() {
        let entry = state("明晚8点吃饭")
        XCTAssertEqual(entry.pending, [.due])
        entry.note = "靠窗"
        entry.startAt = date(1, 9)
        XCTAssertTrue(entry.needsReview, "改别的内容不算确认时间")
        entry.dueAt = date(2, 20)
        XCTAssertFalse(entry.needsReview)
        XCTAssertNil(entry.message)
        XCTAssertTrue(entry.canAdd)
        XCTAssertEqual(entry.taskDraft.title, "明晚8点吃饭")
        XCTAssertEqual(entry.taskDraft.dueAt, date(2, 20))
        entry.text = "明晚8点吃饭，带酒"
        XCTAssertFalse(entry.needsReview, "时间已经由用户决定，继续打字不再要求核对")
        XCTAssertEqual(entry.dueAt, date(2, 20))

        // 明确不设截止时间也是确认。
        let none = state("Dinner tonight at 8")
        XCTAssertTrue(none.needsReview)
        none.dueAt = nil
        XCTAssertTrue(none.canAdd)
        XCTAssertNil(none.taskDraft.dueAt)
    }

    func testOtherDoubtsStillNeedReview() async {
        // 有条件或好几件事的句子，改了时间也要到完整表单里核对。
        let conditional = state("如果下雨明晚8点改期")
        conditional.dueAt = date(2, 20)
        XCTAssertEqual(conditional.pending, [.content])
        XCTAssertTrue(conditional.needsReview)
        XCTAssertFalse(conditional.canAdd)
        XCTAssertNotNil(conditional.message)

        let several = state("明天下午3点开会和交报告")
        several.dueAt = date(2, 15)
        await recognize(several, QuickAddAiResult.shared.tasks(proposals: [
            AiTaskProposal(title: "开会", dueAt: nil, note: nil), AiTaskProposal(title: "交报告", dueAt: nil, note: nil)
        ]).toJson())
        XCTAssertTrue(several.needsReview)
        XCTAssertFalse(several.canAdd)

        // 习惯的重复和提醒分别确认。
        let habit = state("每天晚10点睡觉")
        XCTAssertEqual(habit.pending, [.schedule, .reminder])
        habit.reminder = date(1, 22)
        XCTAssertEqual(habit.pending, [.schedule])
        XCTAssertFalse(habit.canAdd)
        XCTAssertNotNil(habit.message)
        habit.setSchedule(habit.habitDraft)
        XCTAssertTrue(habit.canAdd)
        XCTAssertNil(habit.message)
        XCTAssertEqual(HabitCommands.localTime(habit.habitDraft.reminderTime), "22:00")

        // AI 没有带过来单位和特殊日程：两项都看过才能直接添加。
        let quantity = state("阅读")
        await recognize(quantity, #"{"kind":"HABIT","title":"阅读","targetCount":20,"source":"AI","ready":false,"message":"提案包含高级日程或计量单位，请展开确认"}"#)
        XCTAssertEqual(quantity.pending, [.schedule, .goal])
        var goal = quantity.habitDraft
        goal.trackingMode = .quantity
        goal.unit = "分钟"
        quantity.setGoal(goal)
        XCTAssertTrue(quantity.needsReview)
        quantity.setSchedule(quantity.habitDraft)
        XCTAssertTrue(quantity.canAdd)
        XCTAssertNil(quantity.message)
        XCTAssertEqual(quantity.habitDraft.targetCount, 20)
        XCTAssertEqual(quantity.habitDraft.unit, "分钟")
    }

    func testDeadlineBeforeStartCannotBeSaved() {
        let entry = state("交报告")
        entry.dueAt = date(2, 9)
        entry.startAt = date(2, 10)
        XCTAssertFalse(entry.canAdd)
        XCTAssertFalse(entry.needsReview)
        XCTAssertEqual(entry.problem, localizedExpectation("截止时间不能早于开始时间", "The deadline can't be before the start time"))
        entry.startAt = date(2, 9)
        XCTAssertNil(entry.problem)
        XCTAssertTrue(entry.canAdd)
        // 时间颠倒时换成习惯，开始和截止都用不上，不应再拦。
        entry.startAt = date(2, 10)
        entry.type = "HABIT"
        XCTAssertNil(entry.problem)
        XCTAssertTrue(entry.canAdd)
    }

    func testPickingADeadlineReplacesAnUnreadableOne() async {
        let entry = state("QA")
        await recognize(entry, #"{"title":"manual","source":"AI","dueAt":"2027-02-30 09:00","message":"截止时间无效，请展开修正"}"#)
        XCTAssertTrue(entry.invalidDeadline)
        XCTAssertNotNil(entry.message)
        entry.dueAt = date(1, 9)
        XCTAssertFalse(entry.invalidDeadline)
        XCTAssertNil(entry.message)
        XCTAssertTrue(entry.canAdd)
        // 之后再次识别仍给出读不出的时间，也不影响已经选好的。
        await recognize(entry, #"{"title":"manual","source":"AI","dueAt":"2027-02-30 09:00","message":"截止时间无效，请展开修正"}"#)
        XCTAssertFalse(entry.invalidDeadline)
        XCTAssertNil(entry.message)
        XCTAssertEqual(entry.taskDraft.dueAt, date(1, 9))
    }

    func testTypeFollowsTheSentenceUntilTheUserChooses() async {
        let entry = state("每天读书")
        XCTAssertEqual(entry.type, "HABIT")
        XCTAssertEqual(entry.kind, "TASK")
        entry.type = "TASK"
        XCTAssertEqual(entry.taskDraft.title, "读书")
        entry.text = "每天读书一小时"
        XCTAssertEqual(entry.type, "TASK", "用户选了任务，继续打字不再变回习惯")
        var sent = ""
        entry.recognize { _, kind in sent = kind; return "{}" }
        for _ in 0..<50 where entry.recognizing { await _Concurrency.Task.yield() }
        XCTAssertEqual(sent, "TASK")
        entry.type = "HABIT"
        XCTAssertTrue(entry.isHabit)
        entry.text = "买牛奶"
        XCTAssertTrue(entry.isHabit)
        entry.recognize { _, kind in sent = kind; return "{}" }
        for _ in 0..<50 where entry.recognizing { await _Concurrency.Task.yield() }
        XCTAssertEqual(sent, "HABIT")

        // 没把握的提醒时间改成任务后，变成没把握的截止时间。
        let unclear = state("每天晚10点睡觉")
        unclear.type = "TASK"
        XCTAssertEqual(unclear.pending, [.due])
        // 只是重复方式不认识，改成任务就没有别的疑问了。
        let interval = state("每隔两天跑步")
        XCTAssertTrue(interval.needsReview)
        interval.type = "TASK"
        XCTAssertTrue(interval.canAdd)
        XCTAssertNil(interval.message)
    }

    func testEditedHabitIsSavedWithEveryField() throws {
        let category = try model.categoryCommands.create(name: "QA", iconKey: "book", colorHex: "#10B981")
        let entry = state("每天读书")
        var schedule = entry.habitDraft
        schedule.weekdaysMask = 0b001_0101
        entry.setSchedule(schedule)
        var goal = entry.habitDraft
        goal.trackingMode = .quantity
        goal.targetCount = 20
        goal.unit = "页"
        goal.goalWindow = .week
        entry.setGoal(goal)
        entry.reminder = date(1, 21, 30)
        entry.note = "睡前"
        entry.categoryId = category
        entry.text = "每天读小说"
        let id = try model.habitCommands.save(entry.habitDraft)
        let saved = try XCTUnwrap(model.habitCommands.draft(for: id))
        XCTAssertEqual(saved.name, "读小说")
        XCTAssertEqual(saved.weekdaysMask, 0b001_0101)
        XCTAssertEqual(saved.targetCount, 20)
        XCTAssertEqual(saved.unit, "页")
        XCTAssertEqual(saved.trackingMode, .quantity)
        XCTAssertEqual(saved.goalWindow, .week)
        XCTAssertEqual(HabitCommands.localTime(saved.reminderTime), "21:30")
        XCTAssertEqual(saved.note, "睡前")
        XCTAssertEqual(saved.categoryId, category)

        // 改成一次性：不再写星期。
        var once = entry.habitDraft
        once.scheduleKind = .once
        once.startOn = date(8, 0)
        entry.setSchedule(once)
        let single = try XCTUnwrap(model.habitCommands.draft(for: model.habitCommands.save(entry.habitDraft)))
        XCTAssertEqual(single.scheduleKind, .once)
        XCTAssertEqual(HabitDates.string(single.startOn), "2027-03-08")
    }

    /// 选过「一次」的日期再改回按星期，日期不再显示，也不能悄悄变成习惯的开始日期。
    func testDateOfAOneTimeHabitIsNotKeptForOtherSchedules() throws {
        let entry = state("每天读书")
        var draft = entry.habitDraft
        draft.scheduleKind = .once
        draft.startOn = date(8, 0)
        entry.setSchedule(draft)
        XCTAssertEqual(HabitDates.string(entry.habitDraft.startOn), "2027-03-08")
        for kind in [HabitDraft.ScheduleKind.weeklyDays, .algorithm] {
            draft.scheduleKind = kind
            entry.setSchedule(draft)
            let saved = try XCTUnwrap(model.habitCommands.draft(for: model.habitCommands.save(entry.habitDraft)))
            XCTAssertEqual(saved.scheduleKind, kind)
            XCTAssertEqual(HabitDates.string(saved.startOn), HabitDates.string(Date()))
        }
    }

    private func pressReturn(in window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                         isARepeat: false, keyCode: 36)!
            if type == .keyUp || !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    /// 待确认的时间没有选就按回车，不能关掉面板让人以为设好了；选了或明确点「不设时间」才算确认。
    func testUncertainTimeNeedsAnExplicitChoice() throws {
        let due = state("明晚8点吃饭"), habit = state("每天早8点喝水")
        XCTAssertEqual(habit.pending, [.schedule, .reminder])
        for (entry, field) in [(due, QuickAddState.Field.due), (habit, .reminder)] {
            var closed = 0
            let binding = Binding(get: { field == .due ? entry.dueAt : entry.reminder },
                                  set: { if field == .due { entry.dueAt = $0 } else { entry.reminder = $0 } })
            let window = NSWindow.offscreen(DeadlinerDatePickerPanel(selection: binding, components: field == .due ? .dateAndTime : .time, bounds: .unbounded,
                                                                     allowsNone: true, needsChoice: true, defaultValue: { self.date(2, 9) }) { closed += 1 }.deadlinerTheme(),
                                            size: NSSize(width: 332, height: 420))
            defer { window.closeOffscreen() }
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            func find(_ view: NSView) -> NSTextField? { view as? NSTextField ?? view.subviews.lazy.compactMap(find).first }
            let time = try XCTUnwrap(window.contentView.flatMap(find))
            pressReturn(in: window)
            window.makeFirstResponder(time)
            pressReturn(in: window)
            XCTAssertEqual(closed, 0)
            XCTAssertTrue(entry.pending.contains(field))
            (time.currentEditor() as? NSTextView)?.insertText("20:00", replacementRange: NSRange(location: 0, length: 0))
            pressReturn(in: window)
            XCTAssertEqual(closed, 1)
            XCTAssertFalse(entry.pending.contains(field))
            XCTAssertEqual(binding.wrappedValue.map(HabitCommands.localTime), "20:00")
        }
        XCTAssertTrue(due.canAdd)
    }

    /// 弹窗关闭前又收到一次回车，不能再添加一条。
    func testSecondReturnDoesNotAddTheTaskAgain() throws {
        let entry = state("明天下午3点交报告")
        var added = 0
        let window = NSWindow.offscreen(QuickAddSheet(lifi: model.lifi, taskCommands: model.taskCommands, habitCommands: model.habitCommands,
                                                      categoryCommands: model.categoryCommands, openTaskEditor: { _ in }, openHabitEditor: { _ in },
                                                      onAdded: { _ in added += 1 }, onClose: {}, entry: entry).deadlinerTheme(),
                                        size: NSSize(width: 480, height: 420))
        defer { window.closeOffscreen() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertTrue(window.firstResponder is NSTextView)
        for _ in 0..<3 { pressReturn(in: window) }
        XCTAssertEqual(added, 1)
        XCTAssertEqual(model.container.database.tasks.list().map(\.title), ["交报告"])
    }

    // MARK: - 截图

    private func sheet(_ entry: QuickAddState) -> some View {
        QuickAddSheet(lifi: model.lifi, taskCommands: model.taskCommands, habitCommands: model.habitCommands,
                      categoryCommands: model.categoryCommands, openTaskEditor: { _ in }, openHabitEditor: { _ in },
                      onAdded: { _ in }, onClose: {}, entry: entry).deadlinerTheme()
    }

    private func capture<V: View>(_ view: V, _ size: NSSize, _ name: String, titled: Bool = true) throws {
        for scheme in [ColorScheme.light, .dark] {
            try Snapshot.capture(view.environment(\.colorScheme, scheme).background(Color(nsColor: .windowBackgroundColor)), size: size,
                                 scheme: scheme, name: "\(name)-\(scheme == .dark ? "dark" : "light")", titled: titled)
        }
    }

    /// 底部的按钮只有作为真正的弹窗打开时才看得出有没有显示。
    func testRenderToolbarInSheet() throws {
        let saved = UserDefaults.standard.object(forKey: LifiSettings.enabledKey)
        UserDefaults.standard.set(true, forKey: LifiSettings.enabledKey)
        defer { UserDefaults.standard.set(saved, forKey: LifiSettings.enabledKey) }
        let entry = state(localizedExpectation("明天下午3点交报告", "Submit report tomorrow 15:00"))
        for scheme in [ColorScheme.light, .dark] {
            XCTAssertEqual(try Snapshot.captureSheet(sheet(entry), scheme: scheme, name: "quick-add-sheet-\(scheme == .dark ? "dark" : "light")").width, 480)
        }
        // 「核对后添加…」是最长的确认按钮，底栏放不下时会把弹窗撑宽。
        let unsure = state(localizedExpectation("明晚8点吃饭", "Dinner tonight at 8"))
        XCTAssertTrue(unsure.needsReview)
        XCTAssertEqual(try Snapshot.captureSheet(sheet(unsure), scheme: .light, name: "quick-add-sheet-review-light").width, 480)
    }

    func testRenderChips() async throws {
        let category = try model.categoryCommands.create(name: localizedExpectation("工作", "Work"), iconKey: "briefcase", colorHex: "#8B5CF6")
        let size = NSSize(width: 480, height: 420)
        let task = state(localizedExpectation("明天下午3点交报告", "Submit report tomorrow 15:00"))
        try capture(sheet(task), size, "quick-add-chips-task")
        task.startAt = Calendar.current.startOfDay(for: Date()).addingTimeInterval(9 * 3600)
        task.note = localizedExpectation("带上打印好的附件和去年的数据，先给小王看一遍再交", "Bring the printed attachments and last year's numbers, and let Sam read it first")
        task.categoryId = category
        try capture(sheet(task), size, "quick-add-chips-task-full")
        task.startAt = Calendar.current.date(byAdding: .day, value: 3, to: Date())
        try capture(sheet(task), size, "quick-add-chips-dates")

        let habit = state(localizedExpectation("每周一三五读书 21:30", "Read every day 21:30"))
        var goal = habit.habitDraft
        goal.trackingMode = .quantity
        goal.targetCount = 20
        goal.unit = localizedExpectation("页", "pages")
        habit.setGoal(goal)
        habit.categoryId = category
        try capture(sheet(habit), size, "quick-add-chips-habit")
        try capture(sheet(state("每天晚10点睡觉")), size, "quick-add-chips-unsure")

        try capture(DeadlinerDatePickerPanel(selection: .constant(nil), components: .dateAndTime, bounds: .unbounded, allowsNone: true, needsChoice: true,
                                             defaultValue: TaskEditorSheet.defaultDue, close: {}).deadlinerTheme(),
                    NSSize(width: 332, height: 400), "quick-add-edit-due-unsure", titled: false)
        try capture(QuickAddScheduleEditor(entry: habit, close: {}), NSSize(width: 332, height: 180), "quick-add-edit-repeat", titled: false)
        var once = habit.habitDraft
        once.scheduleKind = .once
        habit.setSchedule(once)
        try capture(QuickAddScheduleEditor(entry: habit, close: {}), NSSize(width: 332, height: 360), "quick-add-edit-once", titled: false)
        try capture(QuickAddGoalEditor(entry: habit, close: {}), NSSize(width: 332, height: 210), "quick-add-edit-goal", titled: false)
        try capture(QuickAddCategoryEditor(entry: habit, categories: model.categoryCommands.list(), onNew: {}, close: {}),
                    NSSize(width: 332, height: 260), "quick-add-edit-category", titled: false)
    }
}
