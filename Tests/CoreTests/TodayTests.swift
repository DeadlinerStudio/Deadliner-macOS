import XCTest
@testable import DeadlinerTestHost

/// 「今天」页的分组与习惯筛选（不需要数据库）。
@MainActor
final class TodayTests: XCTestCase {
    private let calendar = Calendar.current
    /// 本地时间 2026-12-03 10:00。
    private lazy var now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 10))!

    private func task(_ id: String, due: TimeInterval?, start: TimeInterval? = nil, state: TaskItem.State = .active,
                      starred: Bool = false) -> TaskItem {
        TaskItem(id: id, title: id, note: "", startAt: start.map { now.addingTimeInterval($0) },
                 dueAt: due.map { now.addingTimeInterval($0) }, state: state, isStarred: starred, categoryId: nil,
                 subtaskDone: 0, subtaskTotal: 0, createdAt: now.addingTimeInterval(-86400), updatedAt: nil)
    }

    private func habit(_ id: String, due: Bool, completed: Bool = false) -> HabitItem {
        HabitItem(id: id, name: id, note: "", colorHex: nil, categoryId: nil, doneCount: completed ? 1 : 0, targetCount: 1,
                  isCompleted: completed, canApplyPrimaryAction: true, actionKind: .checkOff, actionAmount: 1, unit: nil,
                  goalWindow: .scheduledDay, scheduleKind: .weeklyDays, weekdaysMask: nil, isDue: due,
                  dueReason: due ? "DUE" : "NOT_SCHEDULED", hintKind: nil, daysUntil: nil)
    }

    func testActiveTasksAreGroupedByUrgency() {
        let tasks = [
            task("overdue", due: -3600),
            task("tonight", due: 3600 * 10),
            task("meeting-later-today", due: 3600 * 6, start: 3600 * 5),
            task("tomorrow", due: 86400),
            task("no-due", due: nil),
            task("next-week", due: 86400 * 7, start: 86400 * 2),
            task("done", due: 3600, state: .completed),
            task("given-up", due: -3600, state: .abandoned),
        ]
        let groups = TodayPlan.groups(tasks, now: now, calendar: calendar)
        XCTAssertEqual(groups.map(\.group), [.overdue, .dueToday, .inProgress, .notStarted])
        XCTAssertEqual(groups[0].tasks.map(\.id), ["overdue"])
        // 今天晚些时候才开始、但今天到期的任务也算今天的事。
        XCTAssertEqual(groups[1].tasks.map(\.id), ["meeting-later-today", "tonight"])
        // 没有截止时间的排在最后。
        XCTAssertEqual(groups[2].tasks.map(\.id), ["tomorrow", "no-due"])
        XCTAssertEqual(groups[3].tasks.map(\.id), ["next-week"])
    }

    func testStarredTasksComeFirstAndEmptyGroupsAreHidden() {
        let tasks = [task("a", due: 86400 * 2), task("b", due: 86400 * 5, starred: true)]
        let groups = TodayPlan.groups(tasks, now: now, calendar: calendar)
        XCTAssertEqual(groups.map(\.group), [.inProgress])
        XCTAssertEqual(groups[0].tasks.map(\.id), ["b", "a"])
        XCTAssertTrue(TodayPlan.groups([task("x", due: 0, state: .completed)], now: now, calendar: calendar).isEmpty)
    }

    func testHabitsShowOnlyTodaysDueHabits() {
        let today = HabitDates.string(now)
        let daily = [habit("due", due: true), habit("done", due: true, completed: true), habit("rest-day", due: false)]
        let period = [habit("weekly", due: true), habit("weekly-met", due: false)]
        let habits = try! XCTUnwrap(TodayPlan.habits(selectedDate: today, daily: daily, period: period, now: now))
        XCTAssertEqual(habits.daily.map(\.id), ["due", "done"])
        XCTAssertEqual(habits.period.map(\.id), ["weekly"])
        XCTAssertEqual(habits.done, 1)
        XCTAssertEqual(habits.total, 2)
        XCTAssertEqual(habits.fraction, 0.5)
        // 习惯列表还停在别的日期时不显示（页面会切回今天）。
        let yesterday = HabitDates.string(now.addingTimeInterval(-86400))
        XCTAssertNil(TodayPlan.habits(selectedDate: yesterday, daily: daily, period: period, now: now))
    }

    func testTaskColumnsFollowTheLayoutSettingAndFit() {
        // 宽窗口：习惯栏占去右侧，任务栏 1300 - 48 - 28 - 340 = 884，最多放两列。
        XCTAssertEqual(TodayContent.taskColumnCount(pageWidth: 1300, layout: .single), 1)
        XCTAssertEqual(TodayContent.taskColumnCount(pageWidth: 1300, layout: .double), 2)
        XCTAssertEqual(TodayContent.taskColumnCount(pageWidth: 1300, layout: .triple), 2)
        // 窄窗口上下排列，任务栏占满宽度。
        XCTAssertEqual(TodayContent.taskColumnCount(pageWidth: 720, layout: .double), 2)
        XCTAssertEqual(TodayContent.taskColumnCount(pageWidth: 500, layout: .triple), 1)
    }

    func testTodayIsTheFirstPage() {
        XCTAssertEqual(AppModel.Page.allCases.first, .today)
    }
}
