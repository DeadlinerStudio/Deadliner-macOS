import Shared
import SQLite3
import SwiftUI
import XCTest
@testable import DeadlinerTestHost

/// 专注记录的分页、投入统计、详情与更正。记录直接写进临时数据库，读取和更正都经过 Core。
@MainActor
final class FocusHistoryTests: XCTestCase {
    private var directory: URL!
    private(set) var container: MacCoreContainer!
    private(set) var store: FocusStore!
    private var isClosed = false

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deadliner-focus-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        container = MacCoreContainer(databaseURL: directory.appendingPathComponent(MacCoreContainer.databaseFileName), deviceId: "focus-history")
        store = FocusStore(database: container.database)
        isClosed = false
    }

    override func tearDown() async throws {
        store.stop()
        if !isClosed { container.close() }
        try? FileManager.default.removeItem(at: directory)
    }

    struct Row {
        var id = UUID().uuidString
        var target: FocusStore.Target
        var title: String
        var daysAgo = 0
        var hour = 9.0
        var seconds = 1500
        /// 起止之间的秒数；默认与时长相同（没有暂停过）。
        var span: Int?
        var countdown = true
        var kind = "FOCUS_ONLY"
        var amount: Int?
        var isDeleted = false
    }

    func start(_ row: Row) -> Date {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -row.daysAgo, to: calendar.startOfDay(for: Date()))!
        return day.addingTimeInterval(row.hour * 3600)
    }

    func seed(_ rows: [Row]) throws {
        func text(_ value: String) -> String { "'\(value.replacingOccurrences(of: "'", with: "''"))'" }
        let values = rows.map { row in
            let start = start(row), end = start.addingTimeInterval(Double(row.span ?? row.seconds))
            return "(" + [
                text(row.id), text(row.target.isHabit ? "" : row.target.id), text(row.title), text(row.countdown ? "COUNTDOWN" : "STOPWATCH"),
                row.countdown ? "\(max(60, min(10800, row.seconds)))" : "NULL", text(CoreClock.instant(start)), text(CoreClock.instant(end)),
                "\(row.seconds)", text(row.kind), text(CoreClock.instant(end)), text(CoreClock.instant(end)), row.isDeleted ? "1" : "0",
                text(row.target.isHabit ? "HABIT" : "TASK"), row.target.isHabit ? text(row.target.id) : "NULL",
                row.target.isHabit ? text(HabitDates.string(start)) : "NULL", row.amount.map(String.init) ?? "NULL",
            ].joined(separator: ",") + ")"
        }
        try execute("INSERT INTO focus_session VALUES " + values.joined(separator: ","))
    }

    func execute(_ sql: String) throws {
        var handle: OpaquePointer?
        let opened = sqlite3_open_v2(container.databaseURL.path, &handle, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close(handle) }
        sqlite3_busy_timeout(handle, 2000)
        guard opened == SQLITE_OK, sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: String(cString: sqlite3_errmsg(handle)), code: 1)
        }
    }

    func makeTask(_ title: String, category: String? = nil, start: Date? = nil, due: Date? = nil) throws -> FocusStore.Target {
        var draft = TaskDraft()
        draft.title = title
        draft.categoryId = category
        draft.startAt = start
        draft.dueAt = due
        return .init(id: try TaskCommands(database: container.database) {}.save(draft), isHabit: false)
    }

    func makeHabit(_ name: String, category: String? = nil) throws -> FocusStore.Target {
        var draft = HabitDraft(name: name)
        draft.categoryId = category
        return .init(id: try HabitCommands(database: container.database) {}.save(draft), isHabit: true)
    }

    func adjust(_ session: FocusStore.Session, seconds: Int) async -> String? {
        await withCheckedContinuation { done in store.adjust(session, seconds: seconds) { done.resume(returning: $0) } }
    }

    func delete(_ session: FocusStore.Session) async -> String? {
        await withCheckedContinuation { done in store.delete(session) { done.resume(returning: $0) } }
    }

    // MARK: - 分页

    func testPagesReachEveryRecordAndDayTotalsIgnoreThePageBoundary() async throws {
        let task = try makeTask("QA report"), habit = try makeHabit("QA reading")
        // 每天 8 条，共 40 天；第 50 条落在某一天的中间。
        var rows = (0..<320).map { index in
            Row(id: "s\(index)", target: index % 4 == 0 ? habit : task, title: "QA", daysAgo: index / 8, hour: 20 - Double(index % 8), seconds: 600 + index)
        }
        rows.append(Row(id: "gone", target: task, title: "QA", isDeleted: true))
        try seed(rows)
        store.refresh()

        let loaded = await store.history(limit: 50)
        let first = try XCTUnwrap(loaded)
        XCTAssertEqual(first.count, 320)
        XCTAssertEqual(first.seconds, (0..<320).reduce(0) { $0 + 600 + $1 })
        XCTAssertEqual(first.shownCount, 50)
        XCTAssertTrue(first.hasMore)
        XCTAssertEqual(first.days.flatMap(\.sessions).map(\.id), (0..<50).map { "s\($0)" })
        let last = try XCTUnwrap(first.days.last)
        XCTAssertEqual(last.sessions.count, 2, "这一页只显示了这天的一部分")
        XCTAssertEqual(last.count, 8)
        XCTAssertEqual(last.seconds, (48..<56).reduce(0) { $0 + 600 + $1 })
        XCTAssertEqual(first.todaySeconds, (0..<8).reduce(0) { $0 + 600 + $1 })

        let everything = await store.history(limit: 370)
        XCTAssertEqual(everything?.shownCount, 320)
        XCTAssertEqual(everything?.hasMore, false)
        XCTAssertEqual(everything?.days.count, 40)

        let ofHabit = await store.history(limit: 5, target: habit)
        XCTAssertEqual(ofHabit?.count, 80)
        XCTAssertEqual(ofHabit?.days.flatMap(\.sessions).map(\.id), ["s0", "s4", "s8", "s12", "s16"])
        XCTAssertEqual(ofHabit?.days.flatMap(\.sessions).allSatisfy(\.target.isHabit), true)
        XCTAssertEqual(ofHabit?.todaySeconds, 600 + 604)
        let ofUnknown = await store.history(limit: 5, target: .init(id: task.id, isHabit: true))
        XCTAssertEqual(ofUnknown?.count, 0, "同一个编号的任务和习惯不能混在一起")
        XCTAssertEqual(ofUnknown?.todaySeconds, 0)
    }

    // MARK: - 时间投入

    func testAllocationUsesCurrentNamesCategoriesAndSplitsTasksFromHabits() async throws {
        let commands = TaskCommands(database: container.database) {}
        let work = try XCTUnwrap(CategoryCommands(database: container.database) {}.list().first)
        let renamed = try makeTask("QA old name", category: work.id), other = try makeTask("QA other"), habit = try makeHabit("QA habit", category: work.id)
        try seed([
            Row(target: renamed, title: "QA old name", seconds: 3000), Row(target: renamed, title: "QA old name", daysAgo: 400, seconds: 1000),
            Row(target: other, title: "QA other", daysAgo: 1, seconds: 500), Row(target: habit, title: "QA habit", daysAgo: 2, seconds: 5500),
        ])
        var draft = try XCTUnwrap(commands.draft(for: renamed.id))
        draft.title = "QA new name"
        try commands.save(draft)
        try commands.delete(other.id)
        store.refresh()

        XCTAssertEqual(store.allTime, .init(totalSeconds: 10_000, sessionCount: 4, taskSeconds: 4500, habitSeconds: 5500))
        let loaded = await store.allocation()
        let allocation = try XCTUnwrap(loaded)
        XCTAssertEqual(allocation.totalSeconds, 10_000)
        XCTAssertEqual(allocation.targets.map(\.title), ["QA habit", "QA new name", "QA other"])
        XCTAssertEqual(allocation.targets.map(\.target), [habit, renamed, other])
        XCTAssertEqual(allocation.targets.map(\.count), [1, 2, 1])
        XCTAssertEqual(allocation.targets.map(\.isDeleted), [false, false, true])
        // 已删除的任务算进「未分类」。
        XCTAssertEqual(allocation.categories.map(\.title), [work.name, localizedExpectation("未分类", "Uncategorized")])
        XCTAssertEqual(allocation.categories.map(\.seconds), [9500, 500])
        XCTAssertEqual(allocation.categories.map(\.category?.id), [work.id, nil])
        XCTAssertEqual(Set(allocation.targets.map(\.id)).count, 3)
    }

    // MARK: - 更正与删除

    func testAdjustAndDeleteKeepTheListAndTotalsInStep() async throws {
        let task = try makeTask("QA report")
        try seed((0..<60).map { Row(id: "s\($0)", target: task, title: "QA", daysAgo: $0 / 10, hour: 20 - Double($0 % 10), seconds: 1500) })
        store.refresh()
        let loaded = await store.history(limit: 50)
        let sessions = try XCTUnwrap(loaded).days.flatMap(\.sessions)

        // Core 只允许改短；失败时记录不变，并说明原因。
        for seconds in [0, 1501] {
            let message = await adjust(sessions[12], seconds: seconds)
            XCTAssertEqual(message, localizedExpectation("时长只能改短，且不能为 0", "The duration can only be shortened and can't be 0"))
        }
        let adjusted = await adjust(sessions[12], seconds: 61)
        XCTAssertNil(adjusted)
        let deleted = await delete(sessions[13])
        XCTAssertNil(deleted)

        XCTAssertEqual(store.allTime.totalSeconds, 58 * 1500 + 61)
        XCTAssertEqual(store.allTime.sessionCount, 59)
        let reloaded = await store.history(limit: 50)
        let after = try XCTUnwrap(reloaded)
        XCTAssertEqual(after.shownCount, 50, "条数不变，列表留在原来的位置")
        XCTAssertEqual(after.days.flatMap(\.sessions).prefix(14).map(\.id), (0..<15).filter { $0 != 13 }.map { "s\($0)" })
        XCTAssertEqual(after.days[1].seconds, 8 * 1500 + 61)
        XCTAssertEqual(after.days[1].count, 9)
        let allocation = await store.allocation()
        XCTAssertEqual(allocation?.targets.first?.seconds, store.allTime.totalSeconds)
        XCTAssertEqual(allocation?.targets.first?.count, 59)
    }

    func testStaleRecordIsNotOverwritten() async throws {
        let task = try makeTask("QA report")
        try seed([Row(id: "a", target: task, title: "QA", seconds: 1500), Row(id: "b", target: task, title: "QA", daysAgo: 1, seconds: 1500)])
        store.refresh()
        let loaded = await store.history(limit: 50)
        let sessions = try XCTUnwrap(loaded).days.flatMap(\.sessions)
        // 界面读取之后，另一处把 a 改短、把 b 删掉。
        _ = container.database.focusSessions.adjustDuration(uid: "a", durationSeconds: 600, updatedAt: CoreClock.now())
        _ = container.database.focusSessions.delete(uid: "b", updatedAt: CoreClock.now())

        let changed = await adjust(sessions[0], seconds: 1200)
        XCTAssertEqual(changed, localizedExpectation("这条记录的时长刚在别处改过，请确认后重试", "This record's duration was just changed elsewhere. Check it and try again"))
        XCTAssertEqual(container.database.focusSessions.find(uid: "a")?.durationSeconds, 600)
        let changedDelete = await delete(sessions[0])
        XCTAssertNotNil(changedDelete)
        XCTAssertEqual(container.database.focusSessions.find(uid: "a")?.isDeleted, false)
        let gone = await delete(sessions[1])
        XCTAssertEqual(gone, localizedExpectation("这条记录已在别处删除", "This record was deleted elsewhere"))
        // 失败后界面拿到的是最新内容，可以接着改。
        let latest = await store.session("a")
        XCTAssertEqual(latest?.durationSeconds, 600)
        XCTAssertEqual(latest?.maximumSeconds, 600)
        let missing = await store.session("b")
        XCTAssertNil(missing)
        XCTAssertNil(store.loadError)
        let retried = await adjust(try XCTUnwrap(latest), seconds: 300)
        XCTAssertNil(retried)
        XCTAssertEqual(store.allTime.totalSeconds, 300)
    }

    // MARK: - 详情

    func testDetailFollowsTheTargetAsItChanges() async throws {
        let commands = TaskCommands(database: container.database) {}
        let day = Calendar.current.startOfDay(for: Date())
        let task = try makeTask("QA draft", start: day.addingTimeInterval(-86400), due: day.addingTimeInterval(5 * 86400))
        let habit = try makeHabit("QA water")
        try seed([
            Row(id: "task", target: task, title: "QA draft", hour: 1, seconds: 3909, span: 4000, kind: "FOCUS_AND_TASK_COMPLETED"),
            Row(id: "habit", target: habit, title: "QA water", daysAgo: 1, countdown: false, kind: "FOCUS_AND_HABIT_RECORDED", amount: 300),
        ])
        store.refresh()
        func detail(_ id: String) async throws -> FocusStore.Session {
            let session = await store.session(id)
            return try XCTUnwrap(session)
        }
        var session = try await detail("task")
        XCTAssertEqual(session.status, .active)
        XCTAssertEqual(session.durationSeconds, 3909)
        XCTAssertEqual(session.maximumSeconds, 3909)
        XCTAssertEqual(session.endedAt!.timeIntervalSince(session.startedAt!), 4000, accuracy: 0.01)
        XCTAssertNil(session.habitDate)

        var draft = try XCTUnwrap(commands.draft(for: task.id))
        draft.title = "QA final"
        try commands.save(draft)
        try commands.toggleComplete(task.id)
        store.refresh()
        session = try await detail("task")
        XCTAssertEqual(session.title, "QA final")
        XCTAssertEqual(session.originalTitle, "QA draft")
        XCTAssertEqual(session.status, .completed)
        // 列表里提前完成的任务带标签，归档后仍然保留。
        var listed = await store.history(limit: 1, target: task)
        XCTAssertEqual(listed?.days.first?.sessions.first?.timing, .early)
        try commands.archive(task.id)
        store.refresh()
        session = try await detail("task")
        XCTAssertEqual(session.status, .archived)
        listed = await store.history(limit: 1, target: task)
        XCTAssertEqual(listed?.days.first?.sessions.first?.timing, .early)
        try commands.deleteArchived(task.id)
        store.refresh()
        session = try await detail("task")
        XCTAssertEqual(session.status, .deleted)
        XCTAssertEqual(session.title, "QA draft", "目标删除后显示计时时的名称")

        let recorded = try await detail("habit")
        XCTAssertEqual(recorded.habitDate, HabitDates.string(day.addingTimeInterval(-3600)))
        XCTAssertEqual(recorded.habitAmount, 300)
        XCTAssertFalse(recorded.isCountdown)
        XCTAssertEqual(FocusTexts.endReason(recorded), localizedExpectation("结束时打了卡", "Ended with a check-in"))
    }

    // MARK: - 读取失败与退出

    func testFailedReadReportsTheReasonInsteadOfAnEmptyList() async throws {
        try seed([Row(target: try makeTask("QA report"), title: "QA")])
        store.refresh()
        container.close()
        isClosed = true
        let history = await store.history(limit: 50)
        XCTAssertNil(history)
        XCTAssertNotNil(store.loadError)
        let version = store.version
        store.retry()
        XCTAssertGreaterThan(store.version, version, "重试会让正在显示的界面重新读取")
    }

    func testStoppingDuringAReadReturnsInsteadOfHanging() async throws {
        let task = try makeTask("QA report")
        try seed((0..<500).map { Row(target: task, title: "QA", daysAgo: $0) })
        store.refresh()
        let pending = _Concurrency.Task { await store.history(limit: 50) }
        await _Concurrency.Task.yield()
        store.stop()
        _ = await pending.value
        let after = await store.history(limit: 50)
        XCTAssertNil(after)
    }

    // MARK: - 文字与输入

    func testDurationInputAndTexts() {
        func parse(_ m: String, _ s: String, _ max: Int = 3909) -> Int? { FocusSessionSheet.duration(minutes: m, seconds: s, maximum: max) }
        XCTAssertEqual(parse("65", "9"), 3909)
        XCTAssertNil(parse("65", "10"))
        XCTAssertEqual(parse("0", "1"), 1)
        XCTAssertNil(parse("0", "0"))
        XCTAssertNil(parse("", ""))
        XCTAssertEqual(parse("3", ""), 180)
        XCTAssertNil(parse("1", "60"))
        XCTAssertNil(parse("-1", "5"))
        XCTAssertNil(parse("1.5", "0"))
        XCTAssertNil(parse("99999999999999999999", "0"))
        XCTAssertNil(parse("9223372036854775807", "0"))

        XCTAssertEqual(FocusTexts.exact(3909), localizedExpectation("1小时5分9秒", "1h 5m 9s"))
        XCTAssertEqual(FocusTexts.exact(1500), localizedExpectation("25分0秒", "25m 0s"))
        XCTAssertEqual(FocusTexts.exact(42), localizedExpectation("42秒", "42s"))
        XCTAssertEqual(FocusTexts.share(1, of: 1000), "<1%")
        XCTAssertEqual(FocusTexts.share(0, of: 0), "0%")
        XCTAssertEqual(FocusTexts.share(1, of: 3), "33%")
        XCTAssertEqual(FocusTexts.counted("33%", 1), localizedExpectation("33% · 1 次", "33% · 1 session"))
        XCTAssertEqual(FocusTexts.counted("33%", 12), localizedExpectation("33% · 12 次", "33% · 12 sessions"))
        XCTAssertEqual(FocusTexts.dayTitle(HabitDates.string(Date())), localizedExpectation("今天", "Today"))
        XCTAssertEqual(FocusTexts.dayTitle("2020-02-03"), localizedExpectation("2020年2月3日", "Feb 3, 2020"))
    }
}
