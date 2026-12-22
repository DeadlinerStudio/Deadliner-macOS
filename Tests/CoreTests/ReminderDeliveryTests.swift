import Shared
import UserNotifications
import XCTest
@testable import DeadlinerTestHost

/// 习惯提醒一次排好、已弹出的提醒收回、提醒上的按钮。通知中心用内存替身，数据库在临时目录。
@MainActor
final class ReminderDeliveryTests: XCTestCase {
    private var root: URL!
    private var container: MacCoreContainer!
    private var center: FakeNotificationCenter!
    private var sink: UserNotificationSink!
    private var tasks: TaskCommands!
    private var habits: HabitCommands!
    /// 测试里可以改的设置。
    private final class Settings: @unchecked Sendable {
        var habits = true
        var tasks = TaskReminderOptions(nearby: true, due: true, nearbyHours: 24)
    }
    private let settings = Settings()

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-reminders-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        container = MacCoreContainer(databaseURL: root.appendingPathComponent("db.sqlite"), deviceId: "reminders")
        center = FakeNotificationCenter()
        sink = UserNotificationSink(center: center, coalesceDelay: 0)
        tasks = TaskCommands(database: container.database, writes: container.writes) {}
        habits = HabitCommands(database: container.database, writes: container.writes) {}
        let settings = settings
        _ = container.database.configureNotificationUpdates(
            gateway: MacNotificationGateway(sink: sink, habitsEnabled: { settings.habits }, shaping: { .init(daytime: false) },
                                            taskReminders: { settings.tasks }, habits: HabitReminders(database: container.database)),
            policyProvider: {
                NotificationPolicy(taskRealtime: false, taskNearby: false, taskDue: settings.tasks.nearby || settings.tasks.due,
                                   habitMode: HabitNotificationMode.due)
            },
            interactionsProvider: NotificationController.interactionsProvider
        )
    }

    override func tearDown() async throws {
        sink?.stop()
        container?.close()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func settle() {
        let done = expectation(description: "idle")
        sink.whenIdle { done.fulfill() }
        wait(for: [done], timeout: 10)
    }

    private func day(_ offset: Int) -> String {
        HabitDates.string(Calendar.current.date(byAdding: .day, value: offset, to: Date())!)
    }

    /// 提醒时间固定在 23:59，这样今天的那一次总是还没到（跨零点的瞬间除外）。
    @discardableResult
    private func habit(_ name: String = "示例习惯", _ change: (inout HabitDraft) -> Void = { _ in }) throws -> String {
        var draft = HabitDraft()
        draft.name = name
        draft.startOn = Calendar.current.date(byAdding: .day, value: -10, to: Date())!
        draft.reminderEnabled = true
        draft.reminderTime = Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: Date())!
        change(&draft)
        return try habits.save(draft)
    }

    private func task(_ title: String = "示例任务", days: Double = 3) throws -> String {
        try tasks.save(TaskDraft(title: title, dueAt: Date().addingTimeInterval(days * 86400)))
    }

    private func habitId(_ uid: String, _ offset: Int) -> String { "deadliner.HABIT_DUE:\(uid):\(day(offset))" }
    private func pending(_ uid: String) -> [String] { center.identifiers.filter { $0.contains(uid) }.sorted() }
    private func recorded(_ uid: String, _ offset: Int) -> Int {
        container.database.habits.records(habitUid: uid).filter { $0.occurredOn == day(offset) }.reduce(0) { $0 + Int($1.count) }
    }

    // MARK: - 习惯提醒一次排好

    func testDailyHabitIsPlannedForTheNext48Days() throws {
        let uid = try habit()
        settle()
        XCTAssertEqual(pending(uid), (0..<48).map { habitId(uid, $0) }.sorted())
        let request = try XCTUnwrap(center.request(habitId(uid, 1)))
        XCTAssertEqual(request.content.title, "示例习惯")
        XCTAssertEqual(request.content.body, localizedExpectation("该打卡了", "Time to check in"))
        XCTAssertEqual(request.content.categoryIdentifier, TaskNotificationActions.habitCategoryId)
        XCTAssertEqual(ReminderInfo(request.content.userInfo).day, day(1))
        let time = (request.trigger as? UNCalendarNotificationTrigger)?.dateComponents
        XCTAssertEqual([time?.hour, time?.minute], [23, 59])
    }

    func testCheckingInRemovesOnlyThatDay() throws {
        let uid = try habit()
        settle()
        XCTAssertTrue(try habits.checkIn(uid, on: day(0)))
        settle()
        XCTAssertFalse(center.identifiers.contains(habitId(uid, 0)))
        XCTAssertTrue(center.identifiers.contains(habitId(uid, 1)))
        // 取消打卡后，今天的提醒排回来。
        _ = container.database.habits.clearRecords(habitUid: uid, occurredOn: day(0), occurredAt: CoreClock.now())
        settle()
        XCTAssertTrue(center.identifiers.contains(habitId(uid, 0)))
    }

    func testFinishedWeekIsSkippedUntilTheNextOne() throws {
        let uid = try habit { $0.goalWindow = .week }
        settle()
        XCTAssertEqual(pending(uid).count, 48)
        XCTAssertTrue(try habits.checkIn(uid, on: day(0)))
        settle()
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .current
        let week = calendar.dateInterval(of: .weekOfYear, for: Date())!
        let first = try XCTUnwrap(pending(uid).first.map { String($0.suffix(10)) })
        XCTAssertEqual(first, HabitDates.string(week.end), "本周目标完成后，下周一再提醒")
    }

    func testEditingArchivingAndDeletingReplaceOldPlans() throws {
        let uid = try habit()
        settle()
        // 只在周一提醒，并改名。
        var draft = try XCTUnwrap(habits.draft(for: uid))
        draft.name = "改过的名称"
        draft.weekdaysMask = 1
        try habits.save(draft)
        settle()
        XCTAssertTrue((9...10).contains(pending(uid).count), "64 天里有 9 或 10 个周一")
        for id in pending(uid) {
            XCTAssertEqual(HabitDates.date(String(id.suffix(10))).map { Calendar.current.component(.weekday, from: $0) }, 2)
            XCTAssertEqual(center.request(id)?.content.title, "改过的名称")
        }
        // 关掉提醒。
        draft = try XCTUnwrap(habits.draft(for: uid))
        draft.reminderEnabled = false
        try habits.save(draft)
        settle()
        XCTAssertEqual(pending(uid), [])

        let archived = try habit("归档的"), deleted = try habit("删除的")
        settle()
        XCTAssertFalse(pending(archived).isEmpty || pending(deleted).isEmpty)
        try habits.archive(archived)
        habits.delete(deleted)
        settle()
        XCTAssertEqual(pending(archived) + pending(deleted), [])
    }

    func testTurningOffHabitRemindersLeavesTasksAlone() throws {
        let uid = try habit(), task = try task()
        settle()
        settings.habits = false
        container.database.triggerNotificationInfoUpdate(force: true)
        settle()
        XCTAssertEqual(pending(uid), [])
        XCTAssertEqual(pending(task).count, 2)
    }

    func testPlannerSkipsPastTimesAndMissingHours() throws {
        var berlin = Calendar(identifier: .gregorian)
        berlin.timeZone = TimeZone(identifier: "Europe/Berlin")!
        func at(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            berlin.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
        }
        let start = at(3, 1, 12)
        let uid = try habit { draft in
            draft.startOn = start
            draft.reminderTime = Calendar.current.date(bySettingHour: 2, minute: 30, second: 0, of: Date())!
        }
        let plan = HabitReminders(database: container.database).upcoming(now: at(3, 27, 2, 30), timeZone: berlin.timeZone)
        XCTAssertEqual(plan.first?.ownerUid, uid)
        XCTAssertEqual(plan.prefix(3).map(\.day), ["2026-03-28", "2026-03-29", "2026-03-30"], "正好到点的那一次不再补发")
        // 3 月 29 日没有 2:30，顺延到 3:00；第二天恢复。
        XCTAssertEqual(plan.prefix(3).map(\.fireAt), [at(3, 28, 2, 30), at(3, 29, 3), at(3, 30, 2, 30)])
        XCTAssertNil(HabitProjection.localDate("2026-02-30"))
        XCTAssertNil(HabitProjection.localDate("bad"))
    }

    // MARK: - 名额

    private func planned(_ kind: String, _ owner: String, hours: Double) -> PlannedNotification {
        PlannedNotification(id: "\(kind)-\(owner)-\(hours)", ownerUid: owner, kind: kind, title: "", body: "",
                            fireAt: Date(timeIntervalSince1970: hours * 3600))
    }

    // 下面几个小函数都写明类型：连在一个长表达式里时，Xcode 26.6 的编译器会超时。

    /// 从第 start 小时起，每小时一条任务提醒。
    private func plannedTasks(_ count: Int, from start: Int) -> [PlannedNotification] {
        (0..<count).map { (index: Int) -> PlannedNotification in
            planned("TASK_DUE", "t\(index)", hours: Double(start + index))
        }
    }

    /// 每个习惯每天一条提醒，共 days 天。
    private func plannedHabits(_ count: Int, days: Int, name: String = "h") -> [PlannedNotification] {
        (0..<count).flatMap { (habit: Int) -> [PlannedNotification] in
            (0..<days).map { (day: Int) -> PlannedNotification in
                planned("HABIT_DUE", "\(name)\(habit)", hours: Double(day * 24 + habit))
            }
        }
    }

    private func taskOwners(_ count: Int) -> [String] {
        (0..<count).map { (index: Int) -> String in "t\(index)" }
    }

    private func owners(_ items: [PlannedNotification], kind: String) -> [String] {
        items.filter { $0.kind == kind }.map { $0.ownerUid }
    }

    func testFarTasksDoNotTakeTheNextWeeksOfHabits() {
        // 3 个每日习惯，每个任务有临近、到期两条提醒，都在两个月以后。
        for tasks in [20, 30, 40] {
            let items: [PlannedNotification] = plannedTasks(tasks * 2, from: 24 * 60) + plannedHabits(3, days: 64)
            let chosen = NotificationQuota.select(items.shuffled())
            XCTAssertEqual(chosen.count, NotificationQuota.total)
            for habit in 0..<3 {
                let owner = "h\(habit)"
                let times: [Date] = chosen.filter { $0.ownerUid == owner }.map { $0.fireAt }
                let expected: [Date] = (0..<10).map { (day: Int) -> Date in
                    Date(timeIntervalSince1970: Double((day * 24 + habit) * 3600))
                }
                XCTAssertEqual(times, expected)
            }
            XCTAssertEqual(owners(chosen, kind: "TASK_DUE"), taskOwners(30))
        }
    }

    func testQuotaKeepsTasksAndOneReminderPerHabit() {
        func select(tasks: Int, habits: Int, days: Int = 64) -> (tasks: [PlannedNotification], habits: [PlannedNotification]) {
            // 任务全部排在习惯后面，按时间截取时会先被挤掉。
            let items: [PlannedNotification] = plannedTasks(tasks, from: 5000) + plannedHabits(habits, days: days)
            let chosen = NotificationQuota.select(items.shuffled())
            XCTAssertLessThanOrEqual(chosen.count, NotificationQuota.total)
            let ids: Set<String> = Set(chosen.map { $0.id })
            XCTAssertEqual(ids.count, chosen.count)
            return (chosen.filter { $0.kind == "TASK_DUE" }, chosen.filter { $0.kind == "HABIT_DUE" })
        }
        XCTAssertEqual(select(tasks: 0, habits: 2).habits.count, 48)
        XCTAssertEqual(select(tasks: 12, habits: 2).habits.count, 48)
        // 习惯再多，最近的 30 条任务提醒也不会被挤掉。
        XCTAssertEqual(owners(select(tasks: 100, habits: 30).tasks, kind: "TASK_DUE"), taskOwners(30))
        XCTAssertEqual(select(tasks: 100, habits: 30).habits.count, 30)
        XCTAssertEqual(select(tasks: 100, habits: 0).tasks.count, 60)
        // 任务都在近处时，每个习惯仍有下一次。
        let habits: [PlannedNotification] = (0..<3).map { (habit: Int) -> PlannedNotification in
            planned("HABIT_DUE", "h\(habit)", hours: Double(500 + habit))
        }
        let near = NotificationQuota.select(plannedTasks(100, from: 0) + habits)
        XCTAssertEqual(owners(near, kind: "TASK_DUE"), taskOwners(57))
        XCTAssertEqual(near.suffix(3).map(\.ownerUid), ["h0", "h1", "h2"])
    }

    func testRareHabitIsNotCrowdedOutByDailyOnes() {
        let items: [PlannedNotification] = plannedHabits(4, days: 60, name: "daily") + [planned("HABIT_DUE", "once", hours: 24 * 60)]
        XCTAssertTrue(NotificationQuota.select(items).contains { $0.ownerUid == "once" })
    }

    // MARK: - 收回已弹出的提醒

    func testCompletedOrRescheduledTaskRetractsItsReminder() throws {
        let done = try task("完成的"), moved = try task("改期的", days: 4), kept = try task("没动的", days: 9)
        settle()
        func due(_ uid: String) -> String { "deadliner.TASK_DUE:\(uid)" }
        func nearby(_ uid: String) -> String { "deadliner.nearby.TASK_DUE:\(uid)" }
        for id in [due(done), nearby(moved), due(kept), nearby(kept)] {
            XCTAssertNotNil(center.request(id))
            center.deliver(id)
        }
        // 每日摘要、专注倒计时和别处的通知不归这里管。
        let others = [DailySummary.identifier, FocusAlarmScheduler.prefix + "s", "other"]
        for id in others {
            center.add(UNNotificationRequest(identifier: id, content: UNMutableNotificationContent(), trigger: nil))
            center.deliver(id)
        }
        try tasks.toggleComplete(done)
        try tasks.postpone(moved, amount: 1, inHours: false)
        settle()
        XCTAssertEqual(center.deliveredIdentifiers, Set([due(kept), nearby(kept)] + others))
        XCTAssertNotNil(center.request(nearby(moved)), "改期后按新时间重新排")

        try tasks.delete(kept)
        settle()
        XCTAssertEqual(center.deliveredIdentifiers, Set(others))
    }

    func testTurningOffAKindRetractsOnlyThatKind() throws {
        let uid = try task(), habit = try habit()
        settle()
        let due = "deadliner.TASK_DUE:\(uid)", nearby = "deadliner.nearby.TASK_DUE:\(uid)"
        [due, nearby, habitId(habit, 0)].forEach(center.deliver)
        settings.tasks.nearby = false
        container.database.triggerNotificationInfoUpdate(force: true)
        settle()
        XCTAssertEqual(center.deliveredIdentifiers, [due, habitId(habit, 0)])
        settings.habits = false
        container.database.triggerNotificationInfoUpdate(force: true)
        settle()
        XCTAssertEqual(center.deliveredIdentifiers, [due])
        settings.tasks.due = false
        container.database.triggerNotificationInfoUpdate(force: true)
        settle()
        XCTAssertEqual(center.deliveredIdentifiers, [])
    }

    func testHabitReminderIsRetractedAfterCheckInButYesterdaysMissStays() throws {
        let uid = try habit()
        settle()
        center.deliver(habitId(uid, 0))
        // 昨天的提醒：模拟成昨天排好、已经弹出。
        let version = try XCTUnwrap(container.database.habits.find(uid: uid)).updatedAt
        let content = UNMutableNotificationContent()
        content.userInfo = ReminderInfo(ownerUid: uid, kind: "HABIT_DUE", day: day(-1), versions: [uid: version]).userInfo
        center.add(UNNotificationRequest(identifier: habitId(uid, -1), content: content, trigger: nil))
        center.deliver(habitId(uid, -1))

        try habits.checkIn(uid, on: day(0))
        settle()
        XCTAssertEqual(center.deliveredIdentifiers, [habitId(uid, -1)])
        try habits.checkIn(uid, on: day(-1))
        settle()
        XCTAssertEqual(center.deliveredIdentifiers, [])
    }

    func testMergedReminderStaysWhileAnyTaskIsStillOpen() {
        let policy = DeliveredPolicy(versions: ["a": "1", "b": "2"], kinds: ["TASK_DUE"])
        func stale(_ versions: [String: String], owner: String = "", kind: String = "TASK_DUE") -> Bool {
            policy.isStale(ReminderInfo(ReminderInfo(ownerUid: owner, kind: kind, versions: versions).userInfo)) { _, _ in true }
        }
        XCTAssertFalse(stale(["a": "1", "b": "old"]))
        XCTAssertTrue(stale(["a": "old", "gone": "1"]))
        XCTAssertTrue(stale(["a": "1"], kind: "TASK_NEARBY"))
        // 更新前弹出的提醒没有版本：单条的只看任务是否还在进行中，合并的不动。
        XCTAssertFalse(stale([:], owner: "a"))
        XCTAssertTrue(stale([:], owner: "gone"))
        XCTAssertFalse(stale([:]))
        XCTAssertFalse(stale(["gone": "1"], kind: DailySummary.kind))
    }

    func testMergedReminderCarriesEveryTask() {
        let fire = Date().addingTimeInterval(3600)
        let merged = NotificationShaping.apply(["a", "b"].map {
            PlannedNotification(id: "deadliner.\($0)", ownerUid: $0, kind: "TASK_DUE", title: $0, body: "", fireAt: fire, versions: [$0: "v\($0)"])
        }, options: .init(daytime: false))
        XCTAssertEqual(merged.map(\.versions), [["a": "va", "b": "vb"]])
    }

    func testVersionOnlyChangeUpdatesThePendingReminder() throws {
        let uid = try task()
        settle()
        try tasks.setStarred(uid, true)
        settle()
        let id = "deadliner.TASK_DUE:\(uid)"
        XCTAssertEqual(ReminderInfo(try XCTUnwrap(center.request(id)).content.userInfo).versions,
                       [uid: container.database.tasks.find(uid: uid)!.updatedAt])
        // 之后弹出时不会被当成过期。
        center.deliver(id)
        container.database.triggerNotificationInfoUpdate(force: true)
        settle()
        XCTAssertEqual(center.deliveredIdentifiers, [id])
    }

    func testSnoozedReminderSurvivesEditsUntilTheTaskEnds() throws {
        let uid = try task()
        settle()
        let controller = NotificationController(database: container.database, center: center) { _ in }
        let original = try XCTUnwrap(center.request("deadliner.TASK_DUE:\(uid)")).content
        controller.snooze(uid, content: original)
        try tasks.setStarred(uid, true)
        center.deliver(TaskNotificationActions.snoozeId(uid))
        settle()
        XCTAssertEqual(center.deliveredIdentifiers, [TaskNotificationActions.snoozeId(uid)])
        try tasks.toggleComplete(uid)
        settle()
        XCTAssertEqual(center.deliveredIdentifiers, [])
        controller.stop()
    }

    func testDisablingTheDailySummaryRetractsIt() {
        let suite = "deadliner-reminders-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func schedule() {
            DailySummary.schedule(tasks: [], defaults: defaults, center: center)
            let drained = expectation(description: "drained")
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { drained.fulfill() }
            wait(for: [drained], timeout: 2)
        }
        defaults.set(true, forKey: NotificationSettings.enabledKey)
        defaults.set(true, forKey: DailySummary.enabledKey)
        schedule()
        center.deliver(DailySummary.identifier)
        schedule()
        XCTAssertEqual(center.deliveredIdentifiers, [DailySummary.identifier], "开着时留着今天这条")
        defaults.set(false, forKey: DailySummary.enabledKey)
        schedule()
        XCTAssertEqual(center.deliveredIdentifiers, [])
        XCTAssertFalse(center.identifiers.contains(DailySummary.identifier))
    }

    func testStoppedSinkNoLongerTouchesTheDatabase() throws {
        try habit()
        settle()
        let before = center.adds
        sink.replaceAll(with: NotificationPlan(reminders: [], habits: HabitReminders(database: container.database)))
        sink.stop()
        container.close()
        sink.replaceAll(with: NotificationPlan(reminders: [], habits: HabitReminders(database: container.database)))
        let drained = expectation(description: "drained")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { drained.fulfill() }
        wait(for: [drained], timeout: 2)
        XCTAssertEqual(center.adds, before)
    }

    // MARK: - 专注倒计时

    func testCancellingACountdownClearsItButAFinishedOneStays() {
        let key = NotificationSettings.enabledKey
        let old = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.set(old, forKey: key) }
        let alarm = FocusAlarmScheduler(center: center)
        for (session, seconds) in [("cancelled", 600.0), ("finished", -0.5)] {
            let id = FocusAlarmScheduler.prefix + session
            XCTAssertTrue(alarm.scheduleCountdown(sessionUid: session, fireAt: CoreClock.instant(Date().addingTimeInterval(seconds)), taskTitle: "示例").succeeded)
            center.deliver(id)
            _ = alarm.cancelCountdown(sessionUid: session)
        }
        XCTAssertEqual(center.deliveredIdentifiers, [FocusAlarmScheduler.prefix + "finished"])
        // 还没弹出就取消：待发送的也去掉。
        _ = alarm.scheduleCountdown(sessionUid: "pending", fireAt: CoreClock.instant(Date().addingTimeInterval(600)), taskTitle: "示例")
        _ = alarm.cancelCountdown(sessionUid: "pending")
        XCTAssertFalse(center.identifiers.contains(FocusAlarmScheduler.prefix + "pending"))
    }

    // MARK: - 提醒上的按钮

    func testCheckInRecordsOnceForTheReminderDay() throws {
        let uid = try habit()
        XCTAssertTrue(try habits.checkIn(uid, on: day(-1)))
        XCTAssertEqual([recorded(uid, -1), recorded(uid, 0)], [1, 0], "记在提醒的那一天，不是今天")
        XCTAssertFalse(try habits.checkIn(uid, on: day(-1)), "再点一次不重复记，也不清掉")
        XCTAssertEqual(recorded(uid, -1), 1)
    }

    func testCheckInAmountMatchesTheHabitsPage() throws {
        let water = try habit("喝水") { $0.trackingMode = .quantity; $0.unit = "ml"; $0.defaultIncrement = 250; $0.targetCount = 600 }
        for expected in [250, 500, 600] {
            XCTAssertTrue(try habits.checkIn(water, on: day(0)))
            XCTAssertEqual(recorded(water, 0), expected)
        }
        XCTAssertFalse(try habits.checkIn(water, on: day(0)))
        XCTAssertEqual(recorded(water, 0), 600)

        // 每天 3 次的勾选习惯：点一次就是完成；手机上已经记了 1 次时补齐，不清零。
        let thrice = try habit("三次") { $0.targetCount = 3 }
        _ = container.database.habits.addRecordAmount(habitUid: thrice, occurredOn: day(0), amount: 1, occurredAt: CoreClock.now())
        XCTAssertTrue(try habits.checkIn(thrice, on: day(0)))
        XCTAssertEqual(recorded(thrice, 0), 3)

        // 每周 3 次：一天只记一次。
        let weekly = try habit("每周") { $0.goalWindow = .week; $0.targetCount = 3 }
        XCTAssertTrue(try habits.checkIn(weekly, on: day(0)))
        XCTAssertFalse(try habits.checkIn(weekly, on: day(0)))
        XCTAssertEqual(recorded(weekly, 0), 1)
    }

    func testCheckInIgnoresChangedOrMissingHabits() throws {
        let archived = try habit("归档的"), deleted = try habit("删除的")
        try habits.archive(archived)
        habits.delete(deleted)
        // 改成只在明天那个星期几打卡：今天已不需要。
        let changed = try habit("改过的")
        var draft = try XCTUnwrap(habits.draft(for: changed))
        let tomorrow = Calendar.current.component(.weekday, from: Calendar.current.date(byAdding: .day, value: 1, to: Date())!)
        draft.weekdaysMask = 1 << ((tomorrow + 5) % 7)
        try habits.save(draft)
        for uid in [archived, deleted, changed, "missing"] {
            XCTAssertFalse((try? habits.checkIn(uid, on: day(0))) ?? false)
            XCTAssertEqual(recorded(uid, 0), 0)
        }
        let open = try habit("正常的")
        for bad in ["", "2026-02-30", "not-a-day", day(1)] { XCTAssertFalse((try? habits.checkIn(open, on: bad)) ?? false) }
    }

    /// 应用开着时换了时区：按新时区的今天打卡，不当成将来的日期拒绝。
    func testCheckInFollowsATimeZoneChange() throws {
        func move(to zone: String?) {
            if let zone { setenv("TZ", zone, 1) } else { unsetenv("TZ") }
            NSTimeZone.resetSystemTimeZone()
        }
        defer { move(to: nil) }
        // 两地相差 25 小时，任何时候都不是同一天。
        move(to: "Pacific/Pago_Pago")
        let uid = try habit(), before = HabitDates.string(Date())
        move(to: "Pacific/Kiritimati")
        let today = HabitDates.string(Date())
        XCTAssertGreaterThan(today, before)
        XCTAssertTrue(try habits.checkIn(uid, on: today))
        XCTAssertEqual(container.database.habits.records(habitUid: uid).map(\.occurredOn), [today])
    }

    /// 有的地区在零点拨快时钟，那一天没有零点，习惯照常显示和打卡。
    func testDaysWithoutMidnightStillWork() throws {
        func move(to zone: String?) {
            if let zone { setenv("TZ", zone, 1) } else { unsetenv("TZ") }
            NSTimeZone.resetSystemTimeZone()
        }
        defer { move(to: nil) }
        for (zone, day) in [("Africa/Cairo", "2026-04-24"), ("America/Santiago", "2026-09-06"), ("Europe/Berlin", "2026-03-29")] {
            move(to: zone)
            let date = try XCTUnwrap(HabitDates.date(day), zone)
            XCTAssertEqual(HabitDates.string(date), day)
            XCTAssertEqual(Calendar.current.startOfDay(for: date), date)
            XCTAssertEqual(HabitDates.string(date.addingTimeInterval(-60)) < day, true)
            XCTAssertNotNil(HabitProjection.localDate(day))
        }
        for bad in ["", "2026-02-30", "not-a-day", "2026-13-01"] { XCTAssertNil(HabitDates.date(bad)) }
    }

    func testButtonsAndClicksReachTheRightHandler() throws {
        var performed: [TaskNotificationActions.Action] = [], opened: [ReminderInfo] = []
        let controller = NotificationController(database: container.database, center: center) { opened.append($0) }
        controller.perform = { action, info in
            performed.append(action)
            XCTAssertEqual(info.day, "2026-12-22")
        }
        let content = UNMutableNotificationContent()
        let info = ReminderInfo(ownerUid: "h", kind: "HABIT_DUE", day: "2026-12-22", versions: ["h": "1"])
        content.userInfo = info.userInfo
        controller.handle(TaskNotificationActions.action(for: TaskNotificationActions.checkIn), content: content)
        XCTAssertEqual(performed, [.checkIn])
        controller.handle(TaskNotificationActions.action(for: TaskNotificationActions.ignore), content: content)
        XCTAssertEqual(performed, [.checkIn], "忽略不写任何数据")
        XCTAssertTrue(opened.isEmpty)
        controller.handle(TaskNotificationActions.action(for: UNNotificationDefaultActionIdentifier), content: content)
        XCTAssertEqual(opened, [info])
        controller.stop()
        controller.handle(.checkIn, content: content)
        XCTAssertEqual(performed, [.checkIn], "退出时不再写入")
    }
}
