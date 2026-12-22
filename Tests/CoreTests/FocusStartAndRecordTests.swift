import AppKit
import Shared
import SwiftUI
import XCTest
@testable import DeadlinerTestHost

/// 直接开始专注、结束后补打卡、数量输入，以及任务图旁的专注图。
@MainActor
final class FocusStartAndRecordTests: XCTestCase {
    private var directory: URL!
    private var container: MacCoreContainer!
    private var timer: FocusTimerStore!
    private var store: FocusStore!
    private var changes = 0
    private var database: DeadlinerDatabase { container.database }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deadliner-focus-start-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        container = MacCoreContainer(databaseURL: directory.appendingPathComponent(MacCoreContainer.databaseFileName),
                                     deviceId: "macos-test-device")
        changes = 0
        store = FocusStore(database: container.database)
        timer = FocusTimerStore(database: container.database, alarm: FocusAlarmPortCompanion.shared.NONE) { [unowned self] in
            changes += 1
            store.refresh()
        }
    }

    override func tearDown() async throws {
        try await waitUntil { !self.timer.isBusy }
        timer.stop()
        store.stop()
        try await _Concurrency.Task.sleep(nanoseconds: 100_000_000)
        container.close()
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - 补打卡

    func testFinishedCheckOffHabitCanStillBeCheckedIn() async throws {
        let id = try habit("示例习惯")
        try await finishHabit(id)
        guard case .available(let context)? = timer.result?.habitRecord else { return XCTFail("应当可以补打卡") }
        XCTAssertEqual(context.occurredOn, HabitDates.string(Date()))
        XCTAssertFalse(context.isQuantity)
        let before = changes

        timer.recordSavedHabit(amount: nil)
        try await waitUntil { self.timer.result?.recordedHabit == true && !self.timer.isBusy }
        XCTAssertEqual(timer.result?.habitRecord, .recorded(amount: 1, unit: nil))
        XCTAssertEqual(counts(id), [HabitDates.string(Date()): 1])
        XCTAssertGreaterThan(changes, before)
        XCTAssertNil(timer.errorMessage)

        // 已经打过卡：再点没有效果，也不会重复记录。
        timer.recordSavedHabit(amount: nil)
        try await settle()
        XCTAssertEqual(counts(id), [HabitDates.string(Date()): 1])

        // 关掉之后不会因为别处的改动又冒出来。
        timer.dismissResult()
        timer.refreshPending()
        timer.reconcile()
        try await settle()
        XCTAssertNil(timer.result)
    }

    func testQuantityTypedWhileRunningIsKeptForTheResult() async throws {
        let id = try quantityHabit()
        try startTimer()
        timer.startHabit(id, minutes: nil)
        try await waitUntil { self.timer.running != nil && !self.timer.isBusy }
        XCTAssertEqual(timer.amountText, "250")
        timer.amountText = "１２３"
        try await _Concurrency.Task.sleep(nanoseconds: 1_200_000_000)
        timer.finish()
        try await waitUntil { self.timer.result != nil && !self.timer.isBusy }
        XCTAssertEqual(timer.amountText, "１２３")

        // 没有数量或数量无效时不提交。
        timer.recordSavedHabit(amount: nil)
        XCTAssertEqual(timer.errorMessage, localizedExpectation("打卡数量无效", "Invalid check-in amount"))
        timer.recordSavedHabit(amount: 0)
        XCTAssertNotNil(timer.result)
        XCTAssertTrue(counts(id).isEmpty)

        timer.recordSavedHabit(amount: timer.amount)
        try await waitUntil { self.timer.result?.recordedHabit == true && !self.timer.isBusy }
        XCTAssertEqual(timer.result?.habitRecord, .recorded(amount: 123, unit: "ml"))
        XCTAssertEqual(counts(id), [HabitDates.string(Date()): 123])

        // 下一次重新从默认增量开始。
        timer.startHabit(id, minutes: 1)
        try await waitUntil { self.timer.running != nil && !self.timer.isBusy }
        XCTAssertEqual(timer.amountText, "250")
        XCTAssertNil(timer.result)
        timer.discard()
        try await waitUntil { self.timer.running == nil }
    }

    func testCheckInAfterMidnightCountsForTheDayItStarted() async throws {
        let start = try XCTUnwrap(Calendar.current.date(byAdding: .minute, value: -10, to: Calendar.current.startOfDay(for: Date())))
        let id = try habit("示例习惯")
        _ = try await run(FocusTimerCommandStartHabit(habitUid: id, mode: .stopwatch, plannedDurationSeconds: nil), at: start)
        try startTimer()
        try await waitUntil { self.timer.running != nil && !self.timer.isBusy }
        XCTAssertEqual(timer.running?.habit?.occurredOn, HabitDates.string(start))
        timer.finish()
        try await waitUntil { self.timer.result != nil && !self.timer.isBusy }
        XCTAssertEqual(timer.result?.habitDay, HabitDates.string(start))
        timer.recordSavedHabit(amount: nil)
        try await waitUntil { self.timer.result?.recordedHabit == true }
        XCTAssertEqual(counts(id), [HabitDates.string(start): 1])
    }

    func testReasonsWhenCheckInIsNotPossible() async throws {
        let today = HabitDates.string(Date())
        let day = HabitDates.monthDay(today)
        let commands = HabitCommands(database: database) {}

        // 当天已经在习惯页打过卡。
        let checked = try habit("示例已打卡")
        try await finishHabit(checked)
        _ = database.habits.toggleRecord(habitUid: checked, occurredOn: today, occurredAt: CoreClock.now())
        try await expectReason(localizedExpectation("\(day)已经打过卡，不用再打", "Already checked in for \(day)."))

        // 一周一次的目标，这周另一天已经完成。
        var weekly = HabitDraft(name: "示例周目标")
        weekly.goalWindow = .week
        let weeklyId = try commands.save(weekly)
        let weekday = Calendar(identifier: .gregorian).component(.weekday, from: Date())
        let other = Date().addingTimeInterval(weekday == 2 ? 86400 : -86400)
        try await finishHabit(weeklyId)
        database.habits.saveRecord(record: HabitRecord(uid: UUID().uuidString, habitUid: weeklyId, occurredOn: HabitDates.string(other), count: 1,
                                                       status: .completed, createdAt: CoreClock.now(), updatedAt: CoreClock.now(), isDeleted: false),
                                   operation: .insert)
        try await expectReason(localizedExpectation("这个周期的目标已经达成，不用再打卡", "The goal for this period is already met."))

        // 今天不在计划内：可以专注，但不能打卡。
        var off = HabitDraft(name: "示例休息日")
        off.weekdaysMask = 0b111_1111 & ~(1 << ((weekday + 5) % 7))
        try await finishHabit(try commands.save(off))
        try await expectReason(localizedExpectation("\(day)不需要为这个习惯打卡", "No check-in is due on \(day)."))

        // 结果页开着时归档、删除。
        let gone = try habit("示例归档")
        try await finishHabit(gone)
        guard case .available? = timer.result?.habitRecord else { return XCTFail("应当可以补打卡") }
        try commands.archive(gone)
        try await expectReason(localizedExpectation("习惯已归档，不能打卡", "The habit is archived, so it can't be checked in."))
        database.habits.delete(uid: gone, updatedAt: CoreClock.now())
        try await expectReason(localizedExpectation("习惯已删除，不能打卡", "The habit was deleted, so it can't be checked in."))

        // 这条专注记录在专注页被删除。
        let deleted = try habit("示例删记录")
        try await finishHabit(deleted)
        _ = database.focusSessions.delete(uid: try XCTUnwrap(timer.result?.sessionId), updatedAt: CoreClock.now())
        try await expectReason(localizedExpectation("这次专注记录已经删除，不能再打卡", "This focus record was deleted, so it can't be checked in."))
    }

    /// 用户看到的是旧的习惯设置时，Core 拒绝；结果页保留，核对后可以再打。
    func testChangedHabitMustBeConfirmedAgain() async throws {
        let id = try quantityHabit()
        try await finishHabit(id)
        let commands = HabitCommands(database: database) {}
        var draft = try XCTUnwrap(commands.draft(for: id))
        draft.targetCount = 3000
        try await _Concurrency.Task.sleep(nanoseconds: 10_000_000)
        try commands.save(draft)
        timer.recordSavedHabit(amount: 100)
        try await waitUntil { self.timer.errorMessage != nil && !self.timer.isBusy }
        XCTAssertEqual(timer.errorMessage, localizedExpectation("习惯刚刚有改动，请核对后重新打卡", "The habit just changed. Review it and check in again."))
        XCTAssertTrue(counts(id).isEmpty)
        guard case .available(let context)? = timer.result?.habitRecord else { return XCTFail("结果页应当保留") }
        XCTAssertEqual(context.target, 3000)
        timer.recordSavedHabit(amount: 100)
        try await waitUntil { self.timer.result?.recordedHabit == true }
        XCTAssertNil(timer.errorMessage)
    }

    func testFailedTaskCompletionKeepsTheResult() async throws {
        let id = try task("示例任务")
        try startTimer()
        timer.startTask(id, minutes: nil)
        try await waitUntil { self.timer.running != nil && !self.timer.isBusy }
        try await _Concurrency.Task.sleep(nanoseconds: 1_200_000_000)
        timer.finish()
        try await waitUntil { self.timer.result != nil && !self.timer.isBusy }
        try TaskCommands(database: database) {}.delete(id)
        timer.completeSavedTask()
        try await waitUntil { self.timer.errorMessage != nil && !self.timer.isBusy }
        XCTAssertEqual(timer.result?.title, "示例任务")
        XCTAssertEqual(timer.result?.canCompleteTask, false)
        XCTAssertEqual(timer.result?.taskCompleted, false)
    }

    func testAmountOnlyAcceptsWholeNumbersInRange() {
        for (text, value) in [("1", 1), (" 250 ", 250), ("007", 7), ("２５", 25), ("2147483647", 2_147_483_647)] {
            XCTAssertEqual(FocusTimerStore.parseAmount(text), value, text)
        }
        for text in ["", " ", "0", "-1", "+5", "1.5", "1,000", "abc", "12 3", "2147483648", "99999999999999999999"] {
            XCTAssertNil(FocusTimerStore.parseAmount(text), text)
        }
        timer.amountText = "2147483648"
        XCTAssertEqual(timer.amountHint, localizedExpectation("数量太大了", "That number is too large."))
        timer.amountText = "0"
        XCTAssertEqual(timer.amountHint, localizedExpectation("请输入大于 0 的整数", "Enter a whole number greater than 0."))
        // 加减：不会减到 0，也不会超过上限；从无效内容开始时按加号得到一个有效的数。
        timer.stepAmount(up: false)
        XCTAssertEqual(timer.amountText, "0")
        timer.stepAmount(up: true)
        XCTAssertEqual(timer.amount, 1)
        timer.stepAmount(up: false)
        XCTAssertEqual(timer.amount, 1)
        timer.amountText = "2147483647"
        timer.stepAmount(up: true)
        XCTAssertEqual(timer.amount, 2_147_483_647)
        XCTAssertNil(timer.amountHint)
    }

    /// 重新读取的同时点了打卡：读取的结果不能当成打卡的结果，真正的失败原因也不能被顶掉。
    func testRecordingDuringARefreshReportsItsOwnOutcome() async throws {
        let id = try quantityHabit()
        try await finishHabit(id)
        let commands = HabitCommands(database: database) {}
        var draft = try XCTUnwrap(commands.draft(for: id))
        draft.note = "示例改动"
        try await _Concurrency.Task.sleep(nanoseconds: 10_000_000)
        try commands.save(draft)
        timer.refreshPending()
        timer.recordSavedHabit(amount: 100)
        timer.recordSavedHabit(amount: 200)  // 连点两次只算一次
        XCTAssertTrue(timer.isBusy)
        try await settle()
        XCTAssertEqual(timer.errorMessage, localizedExpectation("习惯刚刚有改动，请核对后重新打卡", "The habit just changed. Review it and check in again."))

        timer.reconcile()
        timer.recordSavedHabit(amount: 100)
        try await settle()
        XCTAssertEqual(timer.result?.habitRecord, .recorded(amount: 100, unit: "ml"))
        XCTAssertNil(timer.errorMessage)
        XCTAssertEqual(counts(id), [HabitDates.string(Date()): 100])
    }

    // MARK: - 只显示这里刚结束的专注

    /// 放弃之后 Core 会补上库里最近的一条，不能当成刚刚结束的。
    func testDiscardingDoesNotBringBackAnEarlierResult() async throws {
        try await finishHabit(try habit("示例习惯"))
        XCTAssertNotNil(timer.result)
        timer.startTask(try task("示例任务"), minutes: 25)
        try await waitUntil { self.timer.running != nil && !self.timer.isBusy }
        timer.discard()
        try await waitUntil { self.timer.running == nil && !self.timer.isBusy }
        timer.reconcile()
        try await settle()
        XCTAssertNil(timer.result)
    }

    func testSessionsSyncedFromThePhoneAreNotShownAsResults() async throws {
        let id = try habit("示例习惯")
        try startTimer()
        try await waitUntil { self.timer.isLoaded && !self.timer.isBusy }
        let start = Date().addingTimeInterval(-26 * 3600), before = changes
        try await run(FocusTimerCommandStartHabit(habitUid: id, mode: .stopwatch, plannedDurationSeconds: nil), at: start)
        try await run(FocusTimerCommandFinish.shared, at: start.addingTimeInterval(1500))
        timer.reconcile()
        try await waitUntil { self.changes > before }
        try await settle()
        XCTAssertNil(timer.result)
    }

    /// 在专注页改短、删除刚结束的那条记录：结果页和计时窗里的今日时长跟着变。
    func testCorrectingTheRecordUpdatesTheResult() async throws {
        let model = AppModel(container: MacCoreContainer(databaseURL: directory.appendingPathComponent("model.db"), deviceId: "macos-test-device"))
        defer { model.stop() }
        model.start()
        let timer = model.focusTimer!
        let id = try model.habitCommands.save(HabitDraft(name: "示例习惯"))
        try await waitUntil { timer.isLoaded && !timer.isBusy }
        timer.startHabit(id, minutes: nil)
        try await waitUntil { timer.running != nil && !timer.isBusy }
        try await _Concurrency.Task.sleep(nanoseconds: 2_200_000_000)
        timer.finish()
        try await waitUntil { timer.result != nil && !timer.isBusy }
        XCTAssertGreaterThan(timer.result?.seconds ?? 0, 1)

        func latest() async throws -> FocusStore.Session {
            let history = await model.focus.history(limit: 1)
            return try XCTUnwrap(history?.days.first?.sessions.first)
        }
        let longer = try await latest()
        let adjusted = await withCheckedContinuation { done in model.focus.adjust(longer, seconds: 1) { done.resume(returning: $0) } }
        XCTAssertNil(adjusted)
        try await waitUntil { timer.result?.seconds == 1 }
        XCTAssertEqual(model.focus.today.totalSeconds, 1)
        let shorter = try await latest()
        let deleted = await withCheckedContinuation { done in model.focus.delete(shorter) { done.resume(returning: $0) } }
        XCTAssertNil(deleted)
        let reason = localizedExpectation("这次专注记录已经删除，不能再打卡", "This focus record was deleted, so it can't be checked in.")
        try await waitUntil { timer.result?.habitRecord == .unavailable(reason) }
        XCTAssertEqual(model.focus.today.totalSeconds, 0)
    }

    // MARK: - 直接开始

    func testChooserListsActiveTargetsAndStarts() async throws {
        let first = try task("示例任务甲"), done = try task("示例任务乙")
        try TaskCommands(database: database) {}.toggleComplete(done)
        let habitId = try habit("示例习惯")
        try HabitCommands(database: database) {}.archive(try habit("示例归档习惯"))
        try startTimer()
        try await waitUntil { self.timer.isLoaded }

        timer.chooseStart(.init(id: habitId, isHabit: true))
        XCTAssertEqual(timer.choice?.target, .init(id: habitId, isHabit: true))
        let loaded = await store.startTargets()
        let targets = try XCTUnwrap(loaded)
        XCTAssertEqual(Set(targets.map(\.id)), [.init(id: first, isHabit: false), .init(id: habitId, isHabit: true)])
        XCTAssertEqual(FocusStartView.visible(targets, habits: false, query: "").map(\.title), ["示例任务甲"])
        XCTAssertEqual(FocusStartView.visible(targets, habits: true, query: " 习惯 ").map(\.title), ["示例习惯"])
        XCTAssertTrue(FocusStartView.visible(targets, habits: true, query: "任务").isEmpty)

        timer.cancelChoice()
        XCTAssertNil(timer.choice)
        timer.chooseStart()
        timer.start(.init(id: first, isHabit: false), minutes: 25)
        try await waitUntil { self.timer.running != nil && !self.timer.isBusy }
        XCTAssertNil(timer.choice)
        XCTAssertTrue(timer.hasRunning)
        XCTAssertEqual(timer.running?.plannedSeconds, 1500)

        // 已经有计时：不打开选择，计时窗显示那次计时。
        timer.chooseStart()
        XCTAssertNil(timer.choice)
        timer.discard()
        try await waitUntil { !self.timer.hasRunning }
    }

    /// 选好的任务刚在别处完成：不能开始，选择界面保留并更新列表。
    func testChooserSurvivesAFailedStart() async throws {
        let id = try task("示例任务")
        try startTimer()
        try await waitUntil { self.timer.isLoaded }
        timer.chooseStart(.init(id: id, isHabit: false))
        let before = await store.startTargets()
        XCTAssertEqual(before?.count, 1)
        try TaskCommands(database: database) {}.toggleComplete(id)
        timer.start(.init(id: id, isHabit: false), minutes: nil)
        try await waitUntil { self.timer.errorMessage != nil }
        let after = await store.startTargets()
        XCTAssertEqual(after, [])
        XCTAssertEqual(timer.errorMessage, localizedExpectation("只有进行中的任务可以开始专注", "Only active tasks can start a focus session"))
        XCTAssertNotNil(timer.choice)
        XCTAssertNil(timer.running)
        // 时长在 Core 允许的 1～180 分钟之外时直接拦下。
        timer.start(.init(id: id, isHabit: false), minutes: 181)
        XCTAssertEqual(timer.errorMessage, FocusTimerStore.message(for: "INVALID_DURATION"))
    }

    /// 选择目标时没有关掉的结果还在，取消后可以继续补打卡。
    func testPendingResultReturnsAfterCancellingTheChooser() async throws {
        try await finishHabit(try habit("示例习惯"))
        timer.chooseStart()
        XCTAssertNotNil(timer.result)
        timer.cancelChoice()
        guard case .available? = timer.result?.habitRecord else { return XCTFail("应当可以补打卡") }
    }

    /// 选择界面里已经输入了搜索词，再从卡片点「其他时长…」：清空搜索，并选中那张卡片，回车就能开始。
    func testTargetChosenFromACardSurvivesAnEarlierSearch() async throws {
        _ = try task("示例甲")
        let id = try task("示例乙")
        try startTimer()
        try await waitUntil { self.timer.isLoaded && !self.timer.isBusy }
        timer.chooseStart()
        let window = NSWindow.offscreen(FocusTimerWindowView(timer: timer, store: store), size: NSSize(width: 320, height: 500))
        defer { window.closeOffscreen() }
        func press(_ characters: String, _ keyCode: UInt16) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: window.windowNumber, context: nil, characters: characters,
                                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
            _ = window.performKeyEquivalent(with: event)
        }
        func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
        try await settle()
        let field = try XCTUnwrap(fields(try XCTUnwrap(window.contentView)).first { $0.isEditable })
        window.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.insertText("甲", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await settle()
        XCTAssertEqual(field.stringValue, "甲")
        timer.chooseStart(.init(id: id, isHabit: false))
        try await settle()
        XCTAssertEqual(field.stringValue, "")
        try press("\r", 36)
        try await waitUntil { self.timer.running != nil && !self.timer.isBusy }
        XCTAssertEqual(timer.running?.targetId, id)
        timer.discard()
        try await waitUntil { self.timer.running == nil }
    }

    /// 失败原因只出现在相关的任务或习惯窗口里，关闭计时窗后不留到下次。
    func testErrorsBelongToTheTargetThatFailed() async throws {
        let done = try task("示例任务")
        try TaskCommands(database: database) {}.toggleComplete(done)
        try await finishHabit(try quantityHabit())
        timer.startTask(done, minutes: 25)
        try await waitUntil { self.timer.errorMessage != nil }
        XCTAssertEqual(timer.errorTarget, .init(id: done, isHabit: false))
        timer.recordSavedHabit(amount: 0)
        XCTAssertNotNil(timer.errorMessage)
        XCTAssertNil(timer.errorTarget)
        timer.cancelChoice()
        XCTAssertNil(timer.errorMessage)
        XCTAssertNotNil(timer.result)
    }

    /// 选择界面正在后台读取时退出应用：等读完再关闭数据库，不能崩溃。
    /// 同步方法：和真正退出时一样，等待期间主线程能收到读取结果。
    func testQuittingWhileTheChooserIsReading() throws {
        let id = try task("示例任务")
        var seeded = false
        _Concurrency.Task {
            do { for day in 0..<150 { try await focus(id, daysAgo: day, minutes: 25) } } catch { XCTFail("\(error)") }
            seeded = true
        }
        spin { seeded }
        container.close()
        for round in 0..<4 {
            let model = AppModel(container: MacCoreContainer(databaseURL: container.databaseURL, deviceId: "macos-test-device"))
            model.start()
            spin { model.focusTimer.isLoaded && !model.focusTimer.isBusy }
            model.focusTimer.chooseStart()
            let window = NSWindow.offscreen(FocusTimerWindowView(timer: model.focusTimer, store: model.focus), size: NSSize(width: 320, height: 500))
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            model.refreshAll()
            RunLoop.main.run(until: Date().addingTimeInterval(Double(round) * 0.004))
            let start = Date()
            model.stop()
            XCTAssertLessThan(Date().timeIntervalSince(start), 1, "读完就退出，不用等到时限")
            window.closeOffscreen()
        }
    }

    /// 右键菜单里真的有「开始专注」；计时中换成「打开计时窗」。
    func testCardMenusOfferFocus() async throws {
        let taskId = try task("示例任务")
        let habitId = try habit("示例习惯")
        try startTimer()
        try await waitUntil { self.timer.isLoaded }
        let item = TaskItem(core: try XCTUnwrap(database.tasks.find(uid: taskId)))
        var finished = item
        finished.state = .completed
        let actions = TaskCard.Actions(toggleComplete: {}, open: {}, toggleStar: {}, toggleGiveUp: {}, archive: {}, delete: {})
        let start = localizedExpectation("开始专注", "Start Focus")
        let open = localizedExpectation("打开计时窗", "Open Timer Window")
        func card(_ task: TaskItem) -> some View { TaskCard(task: task, category: nil, now: Date(), actions: actions) }
        let habitCard = HabitCardRow(habit: habitItem(habitId), category: nil, onOpen: { _ in }, onArchive: { _ in }, onDelete: { _ in })

        XCTAssertEqual(try menu(card(item)).filter { $0 == start || $0 == open }, [start])
        XCTAssertEqual(try menu(habitCard).filter { $0 == start || $0 == open }, [start])
        XCTAssertFalse(try menu(card(finished)).contains(start))
        timer.startTask(taskId, minutes: 5)
        try await waitUntil { self.timer.hasRunning && !self.timer.isBusy }
        XCTAssertEqual(try menu(card(item)).filter { $0 == start || $0 == open }, [open])
        XCTAssertEqual(try menu(habitCard).filter { $0 == start || $0 == open }, [open])
        timer.discard()
        try await waitUntil { !self.timer.hasRunning }
    }

    // MARK: - 专注图

    func testFocusTrendAveragesAndLabels() {
        let weeks = ["2026-11-25", "2026-12-02", "2026-12-09", "2026-12-16"].map { OverviewStore.FocusPoint(start: $0, seconds: 25200) }
        XCTAssertEqual(OverviewFocusSpan.weeks.dailyAverage(weeks), 3600)
        XCTAssertEqual(OverviewFocusSpan.weeks.dailyAverage([]), 0)
        XCTAssertEqual(OverviewFocusSpan.weeks.axisLabel("2026-12-16"), "12/16")
        // 纵轴只用整分钟和整小时，最多四格，并且盖得住最长的一天。
        XCTAssertEqual(FocusTexts.axisMinutes(max: 30), [0, 1])
        XCTAssertEqual(FocusTexts.axisMinutes(max: 9000), [0, 60, 120, 180])
        XCTAssertEqual(FocusTexts.axisMinutes(max: 14400), [0, 60, 120, 180, 240])
        for seconds in [0, 1, 59, 240, 241, 3600, 5000, 86400, 172800, 172801, 1_080_000] {
            let values = FocusTexts.axisMinutes(max: seconds)
            XCTAssertTrue((2...5).contains(values.count), "\(seconds)")
            XCTAssertGreaterThanOrEqual(values.last ?? 0, Double(seconds) / 60)
        }
        XCTAssertEqual(OverviewFocusSpan.weeks.hoverTitle("2026-12-30"), localizedExpectation("12月30日–1月5日", "Dec 30–Jan 5"))
        XCTAssertEqual(OverviewFocusSpan.months.hoverTitle("2026-12-01"), localizedExpectation("2026年12月", "December 2026"))
        func lines(_ task: Int, _ habit: Int) -> [String] {
            OverviewStore.FocusPoint(start: "2026-12-16", seconds: task + habit, taskSeconds: task, habitSeconds: habit).hoverLines
        }
        XCTAssertEqual(lines(3600, 1800), [localizedExpectation("1小时30分", "1h 30m"), localizedExpectation("任务 1小时 · 习惯 30分钟", "Tasks 1h · Habits 30 min")])
        XCTAssertEqual(lines(3600, 0), [localizedExpectation("任务 1小时", "Tasks 1h")])
        XCTAssertEqual(lines(0, 0), [localizedExpectation("0秒", "0s")])
    }

    /// 专注图的分段与旁边的任务图是同一批日期。
    func testFocusTrendCoversTheSameRangesAsTheTaskCharts() async throws {
        let id = try task("示例任务")
        try await focus(id, daysAgo: 0, minutes: 30)
        try await focus(id, daysAgo: 8, minutes: 60)
        let overview = OverviewStore(database: database)
        defer { overview.stop() }
        overview.refresh()
        try await waitUntil { !overview.isLoading && !overview.annualLoading }
        XCTAssertEqual(overview.focus.daily.map(\.start), overview.daily.map(\.date))
        XCTAssertEqual(overview.focus.rollingWeekly.map(\.start), overview.weekly.suffix(4).map(\.date))
        XCTAssertEqual(overview.focus.monthly.map(\.start), overview.monthly.map(\.monthStart))
        XCTAssertEqual(overview.focus.daily.reduce(0) { $0 + $1.seconds }, 1800)
        XCTAssertEqual(overview.focus.rollingWeekly.map(\.seconds), [0, 0, 3600, 1800])
    }

    // MARK: - 截图

    // 同步方法：异步方法占着主线程时，选择界面读不到列表，只能截到加载中的样子。
    func testRenderChooser() throws {
        for (index, title) in ["写季度总结", "准备示例评审材料，并整理成一份可以直接发给大家查看的说明文档", "回复示例邮件", "Example task", "整理照片", "预约体检"].enumerated() {
            _ = try task("\(title)\(index)")
        }
        let selected = try habit("喝水")
        _ = try habit("阅读三十分钟")
        try startTimer()
        spin { timer.isLoaded }
        // 计时窗关闭时会取消选择，所以选择界面单独渲染，不经过会反复开关的测试窗口。
        func chooser(_ name: String) throws {
            store.refresh()
            try snapshot(FocusStartView(timer: timer, store: store, choice: try XCTUnwrap(timer.choice)).padding(20).frame(width: 320, height: 500), name, height: 500)
        }
        try snapshot(FocusTimerWindowView(timer: timer, store: store), "focus-window-empty", height: 380)
        timer.chooseStart()
        try chooser("focus-start-tasks")
        timer.chooseStart(.init(id: selected, isHabit: true))
        try chooser("focus-start-habit-selected")
        timer.start(.init(id: "missing", isHabit: false), minutes: nil)
        spin { timer.errorMessage != nil }
        try chooser("focus-start-error")
        for habit in database.habits.list() { try HabitCommands(database: database) {}.archive(habit.uid) }
        timer.chooseStart(.init(id: selected, isHabit: true))
        try chooser("focus-start-no-habits")
        timer.cancelChoice()
        // 任务、习惯编辑窗口里的「专注」仍然是一行。
        let id = try XCTUnwrap(database.tasks.list().first).uid
        for scheme in [ColorScheme.light, .dark] {
            try Snapshot.capture(Form { FocusStartSection(targetId: id, isHabit: false) }.formStyle(.grouped).environment(\.focusTimer, timer),
                                 size: NSSize(width: 540, height: 330), scheme: scheme, name: "focus-editor-section-\(scheme == .dark ? "dark" : "light")")
        }
    }

    func testRenderResultAndRunning() async throws {
        func result(_ name: String) throws {
            try snapshot(FocusTimerWindowView(timer: timer, store: store), name, height: 380)
        }
        let long = try quantityHabit("每天喝够八杯水，而且每一次都要认真记下来，不能忘记")
        try startTimer()
        timer.startHabit(long, minutes: 25)
        try await waitUntil { self.timer.running != nil && !self.timer.isBusy }
        try await _Concurrency.Task.sleep(nanoseconds: 1_200_000_000)
        try result("focus-running-quantity")
        timer.amountText = "1.5"
        try result("focus-running-quantity-invalid")
        timer.finish()
        try await waitUntil { self.timer.result != nil && !self.timer.isBusy }
        try result("focus-result-quantity-invalid")
        timer.amountText = "300"
        try result("focus-result-quantity")
        timer.recordSavedHabit(amount: 300)
        try await waitUntil { self.timer.result?.recordedHabit == true && !self.timer.isBusy }
        try result("focus-result-recorded")

        let plain = try habit("晨间拉伸")
        try await finishHabit(plain)
        try result("focus-result-check-off")
        _ = database.habits.toggleRecord(habitUid: plain, occurredOn: HabitDates.string(Date()), occurredAt: CoreClock.now())
        timer.refreshPending()
        try await waitUntil { if case .unavailable? = self.timer.result?.habitRecord { true } else { false } }
        try result("focus-result-unavailable")
        timer.dismissResult()

        // 昨晚开始、今天结束。
        let start = try XCTUnwrap(Calendar.current.date(byAdding: .minute, value: -10, to: Calendar.current.startOfDay(for: Date())))
        _ = try await run(FocusTimerCommandStartHabit(habitUid: long, mode: .stopwatch, plannedDurationSeconds: nil), at: start)
        timer.reconcile()
        try await waitUntil { self.timer.running != nil && !self.timer.isBusy }
        try result("focus-running-past-midnight")
        timer.finish()
        try await waitUntil { self.timer.result != nil && !self.timer.isBusy }
        try result("focus-result-past-midnight")
    }

    func testRenderFocusTrends() async throws {
        let id = try task("示例任务")
        let tasks = TaskCommands(database: database) {}
        for (daysAgo, minutes) in [(0, 50), (1, 95), (3, 25), (4, 130), (6, 40), (9, 180), (16, 75), (24, 240), (45, 600), (100, 320), (200, 900)] {
            try await focus(id, daysAgo: daysAgo, minutes: minutes)
        }
        for index in 0..<4 { try tasks.toggleComplete(try task("示例完成\(index)")) }
        let overview = OverviewStore(database: database)
        defer { overview.stop() }
        overview.refresh()
        overview.loadMonth(OverviewPeriod.key(OverviewPeriod.month()))
        try await waitUntil { !overview.isLoading && !overview.monthLoading && !overview.annualLoading }
        let saved = UserDefaults.standard.string(forKey: OverviewStorage.tabKey)
        defer { UserDefaults.standard.set(saved, forKey: OverviewStorage.tabKey) }
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .dark ? "dark" : "light"
            func capture<V: View>(_ view: V, _ name: String, width: Double, height: Double) throws {
                try Snapshot.capture(view.background((scheme == .dark ? DeadlinerPalette.dark : .light).pageBg),
                                     size: NSSize(width: width, height: height), scheme: scheme, name: "\(name)-\(suffix)", settle: 1)
            }
            for (columns, name, width, height) in [(2, "overview-focus-trends", 1100.0, 1520.0), (1, "overview-focus-trends-narrow", 600.0, 2520.0)] {
                try capture(ScrollView { VStack(spacing: 18) { OverviewTrendWorkspace(store: overview, columns: columns) }.padding(24) }, name, width: width, height: height)
            }
            let hover = VStack(spacing: 18) {
                OverviewFocusTrendChart(points: overview.focus.daily, span: .days, hovered: OverviewFocusSpan.days.axisLabel(overview.focus.daily[2].start))
                OverviewFocusTrendChart(points: overview.focus.rollingWeekly, span: .weeks, hovered: OverviewFocusSpan.weeks.axisLabel(overview.focus.rollingWeekly[3].start))
                OverviewFocusTrendChart(points: overview.focus.monthly, span: .months, hovered: OverviewFocusSpan.months.axisLabel(overview.focus.monthly[0].start))
            }
            try capture(hover.padding(24), "overview-focus-hover", width: 520, height: 640)
            try capture(OverviewRow(columns: 3) {
                ForEach([OverviewFocusSpan.days, .weeks, .months], id: \.self) { OverviewFocusTrendCard(points: [], span: $0) }
            }.padding(24), "overview-focus-empty", width: 1100, height: 240)
            UserDefaults.standard.set(OverviewTab.dashboard.rawValue, forKey: OverviewStorage.tabKey)
            for (name, width) in [("overview-focus-dashboard", 1300.0), ("overview-focus-dashboard-narrow", 700.0)] {
                try await captureLoading(NavigationStack { OverviewWorkbench(store: overview) }, scheme: scheme, name: "\(name)-\(suffix)", width: width)
            }
        }
    }

    func testRenderEntries() throws {
        let id = try task("示例任务")
        try startTimer()
        spin { self.timer.isLoaded }
        store.refresh()
        let summary = MenuBarSummary.make(tasks: [], habits: [], today: nil, focusTodaySeconds: 0, focusDays: [], now: Date())
        func render(_ name: String, running: Bool) throws {
            for scheme in [ColorScheme.light, .dark] {
                let suffix = scheme == .dark ? "dark" : "light"
                try Snapshot.capture(NavigationStack { FocusView(store: store) }.environment(\.focusTimer, timer).frame(width: 900, height: 420),
                                     size: NSSize(width: 900, height: 420), scheme: scheme, name: "focus-page-\(name)-\(suffix)", titled: true)
                let row = running ? AnyView(FocusPanelTimerRow(timer: timer, running: try XCTUnwrap(timer.running)) {}) : nil
                let panels = HStack(alignment: .top, spacing: 20) {
                    ForEach(PanelStyle.allCases) { style in
                        MenuBarPanelContent(summary: summary, style: style, sections: [.tasks, .quickAdd], syncStatus: .idle, now: Date(), timerRow: row)
                    }
                }
                try Snapshot.capture(panels.padding(24).environment(\.forceLegacyGlass, true)
                    .background(LinearGradient(colors: [.purple, .orange], startPoint: .topLeading, endPoint: .bottomTrailing)),
                    size: NSSize(width: 780, height: 460), scheme: scheme, name: "focus-menubar-\(name)-\(suffix)")
            }
        }
        try render("idle", running: false)
        timer.startTask(id, minutes: 25)
        spin { self.timer.running != nil && !self.timer.isBusy }
        try render("running", running: true)
        timer.discard()
        spin { self.timer.running == nil }
    }

    // MARK: - 辅助

    private func startTimer() throws { timer.start() }

    private func task(_ title: String) throws -> String {
        var draft = TaskDraft()
        draft.title = title
        draft.dueAt = Date().addingTimeInterval(86400)
        return try TaskCommands(database: database) {}.save(draft)
    }

    private func habit(_ name: String) throws -> String {
        var draft = HabitDraft(name: name)
        draft.startOn = Date().addingTimeInterval(-7 * 86400)
        return try HabitCommands(database: database) {}.save(draft)
    }

    private func quantityHabit(_ name: String = "示例喝水") throws -> String {
        var draft = HabitDraft(name: name)
        draft.startOn = Date().addingTimeInterval(-7 * 86400)
        draft.trackingMode = .quantity
        draft.unit = "ml"
        draft.targetCount = 2000
        draft.defaultIncrement = 250
        return try HabitCommands(database: database) {}.save(draft)
    }

    /// 开始并结束一次习惯专注，停在结果页。
    private func finishHabit(_ id: String) async throws {
        timer.start()
        try await waitUntil { self.timer.isLoaded && !self.timer.isBusy }
        timer.dismissResult()
        timer.startHabit(id, minutes: nil)
        try await waitUntil { self.timer.running != nil && !self.timer.isBusy }
        // 不满 1 秒的专注不会保存。
        try await _Concurrency.Task.sleep(nanoseconds: 1_200_000_000)
        timer.finish()
        try await waitUntil { self.timer.result != nil && !self.timer.isBusy }
    }

    private func expectReason(_ reason: String, line: UInt = #line) async throws {
        timer.refreshPending()
        try await waitUntil { self.timer.result?.habitRecord == .unavailable(reason) }
        XCTAssertEqual(timer.result?.habitRecord, .unavailable(reason), line: line)
    }

    /// 每天的打卡数量。
    private func counts(_ id: String) -> [String: Int] {
        database.habits.records(habitUid: id).filter { !$0.isDeleted }.reduce(into: [:]) { $0[$1.occurredOn, default: 0] += Int($1.count) }
    }

    private func habitItem(_ id: String) -> HabitItem {
        HabitItem(id: id, name: "示例习惯", note: "", colorHex: nil, categoryId: nil, doneCount: 0, targetCount: 1, isCompleted: false,
                  canApplyPrimaryAction: true, actionKind: .checkOff, actionAmount: 1, unit: nil, goalWindow: .scheduledDay,
                  scheduleKind: .weeklyDays, weekdaysMask: nil, isDue: true, dueReason: "DUE", hintKind: nil, daysUntil: nil)
    }

    /// 直接用 Core 的计时服务造指定时间的计时和记录。
    @discardableResult
    private func run(_ command: FocusTimerCommand, at date: Date) async throws -> FocusTimerResult {
        let service = database.createFocusTimerService(alarmPort: FocusAlarmPortCompanion.shared.NONE)
        let now = Kotlinx_datetimeInstant.companion.fromEpochMilliseconds(epochMilliseconds: Int64(date.timeIntervalSince1970 * 1000))
        return try await service.execute(command: command, now: now, expectedSessionUid: nil, expectedUpdatedAt: nil)
    }

    private func focus(_ taskId: String, daysAgo: Int, minutes: Int) async throws {
        let calendar = Calendar.current
        let day = try XCTUnwrap(calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: Date())))
        try await run(FocusTimerCommandStart(taskUid: taskId, mode: .stopwatch, plannedDurationSeconds: nil), at: day)
        try await run(FocusTimerCommandFinish.shared, at: day.addingTimeInterval(Double(minutes) * 60))
    }

    /// 视图的右键菜单（含子菜单）里的全部标题。
    private func menu<V: View>(_ view: V) throws -> [String] {
        let size = NSSize(width: 500, height: 100)
        let hosting = NSHostingView(rootView: view.environment(\.focusTimer, timer).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 250, y: 50), modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let target = try XCTUnwrap(hosting.hitTest(NSPoint(x: 250, y: 50)))
        let menu = try XCTUnwrap(target.menu(for: event) ?? hosting.menu(for: event))
        menu.delegate?.menuNeedsUpdate?(menu)
        return menu.items.map(\.title)
    }

    private func snapshot<V: View>(_ view: V, _ name: String, height: Double) throws {
        for scheme in [ColorScheme.light, .dark] {
            try Snapshot.capture(view.background(scheme == .dark ? Color(white: 0.12) : Color(white: 0.96)),
                                 size: NSSize(width: 320, height: height), scheme: scheme, name: "\(name)-\(scheme == .dark ? "dark" : "light")")
        }
    }

    /// 总览打开时会重新读取月份；Core 的回调要等主队列空出来，所以这里不能用同步的 `Snapshot.capture`。
    private func captureLoading<V: View>(_ view: V, scheme: ColorScheme, name: String, width: Double) async throws {
        let size = NSSize(width: width, height: width > 1000 ? 950 : 1500)
        let hosting = NSHostingView(rootView: view.environment(\.palette, scheme == .dark ? .dark : .light).environment(\.colorScheme, scheme))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try await _Concurrency.Task.sleep(nanoseconds: 1_500_000_000)
        hosting.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-snapshots/\(name).png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
    }

    private func settle() async throws {
        try await _Concurrency.Task.sleep(nanoseconds: 300_000_000)
        try await waitUntil { !self.timer.isBusy }
    }

    /// 同步的 `waitUntil`：等待时主线程照常处理界面和回调。
    private func spin(until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(condition(), "等待 Core 状态超时")
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("等待 Core 状态超时") }
            try await _Concurrency.Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
