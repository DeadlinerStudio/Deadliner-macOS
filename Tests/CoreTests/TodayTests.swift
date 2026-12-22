import SwiftUI
import XCTest
@testable import DeadlinerTestHost

/// 「今天」页的分组与习惯筛选（不需要数据库）。
@MainActor
final class TodayTests: XCTestCase {
    private let calendar = Calendar.current
    /// 本地时间 2026-12-03 10:00。
    private lazy var now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 10))!

    private func task(_ id: String, due: TimeInterval?, start: TimeInterval? = nil, state: TaskItem.State = .active,
                      starred: Bool = false, completed: TimeInterval? = nil) -> TaskItem {
        TaskItem(id: id, title: id, note: "", startAt: start.map { now.addingTimeInterval($0) },
                 dueAt: due.map { now.addingTimeInterval($0) }, state: state, isStarred: starred, categoryId: nil,
                 subtaskDone: 0, subtaskTotal: 0, createdAt: now.addingTimeInterval(-86400), updatedAt: nil,
                 completedAt: completed.map { now.addingTimeInterval($0) })
    }

    private func event(_ id: String, start: TimeInterval, end: TimeInterval, allDay: Bool = false) -> CalendarBridge.Event {
        CalendarBridge.Event(id: id, title: id, start: now.addingTimeInterval(start), end: now.addingTimeInterval(end),
                             isAllDay: allDay, notes: "", calendarId: "cal", calendarTitle: "工作")
    }

    func testCalendarQueryMayLoseAccessBeforeReturningToBrief() {
        let row = event("QA confidential", start: 5, end: 15)
        func prompt(_ hasReadAccess: Bool, excluding: Set<String>) -> String {
            TodayPlan.briefRequest(now: now) { _ in
                .events(CalendarBridge.visibleAfterQuery([row], hasReadAccess: hasReadAccess, excluded: excluding))
            }
        }
        XCTAssertFalse(prompt(false, excluding: []).contains(row.title))
        XCTAssertFalse(prompt(true, excluding: [row.calendarId]).contains(row.title))
        XCTAssertTrue(prompt(true, excluding: ["other"]).contains(row.title))
        XCTAssertEqual(TodayPlan.agenda(events: [event("   ", start: 5, end: 15)], now: now).first?.title,
                       localizedExpectation("日历事件", "Calendar event"))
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
        // 「进行中的任务」只数已经开始的：今天晚些时候才开始的和下周才开始的都不算。
        XCTAssertEqual(TodayPlan.ongoing(tasks, now: now).map(\.id), ["overdue", "tonight", "tomorrow", "no-due"])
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

    func testFullStyleSplitsTomorrowAndListsTodaysCompletedTasks() {
        let tasks = [
            task("tonight", due: 3600 * 10),
            task("tomorrow", due: 86400),
            task("later", due: 86400 * 3),
            task("done-early", due: 86400, state: .completed, completed: -3600 * 3),
            task("done-just-now", due: -60, state: .completed, completed: -60),
            task("done-yesterday", due: 0, state: .completed, completed: -86400),
            task("given-up-today", due: 0, state: .abandoned, completed: nil),
        ]
        // 简洁样式不变：明天到期的仍在「其他进行中」，不列出已完成的。
        XCTAssertEqual(TodayPlan.groups(tasks, now: now, calendar: calendar).map(\.group), [.dueToday, .inProgress])
        let groups = TodayPlan.groups(tasks, now: now, calendar: calendar, splitTomorrow: true, includeCompleted: true)
        XCTAssertEqual(groups.map(\.group), [.dueToday, .dueTomorrow, .inProgress, .completedToday])
        XCTAssertEqual(groups[1].tasks.map(\.id), ["tomorrow"])
        // 今天完成的，最近完成的在前；昨天完成的和放弃的不算。
        XCTAssertEqual(groups[3].tasks.map(\.id), ["done-just-now", "done-early"])
    }

    func testWeekCountsActiveTasksDuePerDay() {
        let tasks = [
            task("earlier-today", due: -3600 * 2),
            task("tonight", due: 3600 * 10),
            task("tomorrow", due: 86400),
            task("in-six-days", due: 86400 * 6),
            task("in-a-week", due: 86400 * 7),
            task("done-tomorrow", due: 86400, state: .completed),
            task("yesterday", due: -86400),
            task("no-due", due: nil),
        ]
        let week = TodayPlan.week(tasks, now: now, calendar: calendar)
        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(week.first?.day, calendar.startOfDay(for: now))
        XCTAssertEqual(week.map(\.count), [2, 1, 0, 0, 0, 0, 1])
    }

    func testAgendaPutsAllDayFirstAndTasksAtTheirDueTime() {
        let events = [
            event("standup", start: -3600 * 2, end: -3600),
            event("review", start: -1800, end: 1800),
            event("holiday", start: -3600 * 10, end: 3600 * 14, allDay: true),
            event("dinner", start: 3600 * 8, end: 3600 * 9),
        ]
        let tasks = [task("report", due: 3600 * 3), task("late", due: -600), task("tomorrow", due: 86400),
                     task("done", due: 3600, state: .completed)]
        let schedule = TodayPlan.agenda(events: events, now: now, calendar: calendar)
        XCTAssertEqual(schedule.map(\.title), ["holiday", "standup", "review", "dinner"])
        let timeline = TodayPlan.agenda(events: events, tasks: tasks, now: now, calendar: calendar)
        XCTAssertEqual(timeline.map(\.title), ["holiday", "standup", "review", "late", "report", "dinner"])
        XCTAssertEqual(timeline.map { $0.phase(at: now) }, [.ongoing, .past, .ongoing, .past, .upcoming, .upcoming])
        // 「现在」排在第一项还没开始的之前。
        XCTAssertEqual(TodayPlan.nowIndex(timeline, now: now), 4)
        XCTAssertEqual(TodayPlan.nowIndex(Array(timeline.prefix(3)), now: now), 3)
    }

    func testPlanUsesFreshPermissionAndNeverSendsEventNotesOrCalendarIdentifiers() {
        let meeting = CalendarBridge.Event(id: "qa-identifier", title: "QA Meeting", start: now,
                                           end: now.addingTimeInterval(3600), isAllDay: false, notes: "QA Secret",
                                           calendarId: "qa-private", calendarTitle: "QA Business")
        var state = TodayCalendar.events([meeting])
        var calls = 0
        func prompt() -> String {
            TodayPlan.briefRequest(now: now) { instant in
                calls += 1
                XCTAssertEqual(instant, self.now)
                return state
            }
        }
        let first = prompt()
        XCTAssertTrue(first.contains("QA Meeting"))
        for secret in [meeting.id, meeting.notes, meeting.calendarId, meeting.calendarTitle] {
            XCTAssertFalse(first.contains(secret))
        }
        for updated in [TodayCalendar.needsAccess, .denied, .events([])] {
            state = updated
            XCTAssertFalse(prompt().contains("QA Meeting"))
        }
        XCTAssertEqual(calls, 4)
    }

    func testLifiPromptListsTodaysCalendar() {
        let prompt = TodayPlan.lifiPrompt(now: now, events: [event("周会", start: 3600, end: 7200),
                                                              event("假期", start: 0, end: 3600, allDay: true)], calendar: calendar)
        XCTAssertTrue(prompt.contains("- 11:00–12:00 周会"), prompt)
        XCTAssertTrue(prompt.contains("假期"), prompt)
        XCTAssertFalse(TodayPlan.lifiPrompt(now: now, events: [], calendar: calendar).contains("- "))
    }

    func testStylesAddSectionsStepByStep() {
        XCTAssertEqual(TodayStyle.allCases, [.classic, .standard, .full])
        let classic = TodayStyle.classic, standard = TodayStyle.standard, full = TodayStyle.full
        XCTAssertFalse(classic.showsCompleted || classic.showsAgenda || classic.showsFocus || classic.showsWeek)
        XCTAssertTrue(standard.showsCompleted && standard.showsAgenda && standard.showsFocus)
        XCTAssertFalse(standard.showsWeek || standard.splitsTomorrow || standard.showsTimeline || standard.showsIdeas || standard.showsLifi)
        XCTAssertTrue(full.showsCompleted && full.showsAgenda && full.showsFocus && full.showsWeek && full.splitsTomorrow
                      && full.showsTimeline && full.showsIdeas && full.showsLifi)
        XCTAssertEqual(TodayContent.focusText(0), localizedExpectation("0分钟", "0 min"))
        XCTAssertEqual(TodayContent.focusText(4800), localizedExpectation("1小时20分", "1h 20m"))
    }

    func testTodayIsTheFirstPage() {
        XCTAssertEqual(AppModel.Page.allCases.first, .today)
    }

    func testLifiMarkdownKeepsLinesAndSimplifiesBlocks() {
        let text = String(LifiMarkdown.attributed("### 建议顺序\n1. **先做 A**\n- 再做 B\n  * 子项").characters)
        XCTAssertEqual(text, "建议顺序\n1. 先做 A\n• 再做 B\n  • 子项")
    }

    func testIdeasAndLifiMoveLeftOnlyWhenTheRightColumnIsMuchLonger() {
        // 左栏本来就长：不挪。
        XCTAssertEqual(TodayBalance.moved(current: 0, main: 1200, side: 600, extras: [300, 200]), 0)
        // 右栏明显更长：只挪 Lifi 就最平衡。
        XCTAssertEqual(TodayBalance.moved(current: 0, main: 400, side: 600, extras: [300, 200]), 1)
        // 右栏长很多：灵感也挪过去。
        XCTAssertEqual(TodayBalance.moved(current: 0, main: 200, side: 900, extras: [300, 200]), 2)
        // 内容小幅变化时留在原处（防抖）。
        XCTAssertEqual(TodayBalance.moved(current: 1, main: 460, side: 600, extras: [300, 200]), 1)
        // 左栏变得很长（例如展开了分组）：挪回右栏。
        XCTAssertEqual(TodayBalance.moved(current: 2, main: 1500, side: 700, extras: [300, 200]), 0)
        // 没有灵感与 Lifi（简洁、标准样式）。
        XCTAssertEqual(TodayBalance.moved(current: 1, main: 300, side: 700, extras: []), 0)
    }

    func testSideColumnFollowsScrollingWithinTheTaskColumn() {
        func shift(top: CGFloat, height: CGFloat = 400, container: CGFloat = 1200) -> CGFloat {
            TodayStickyColumn<EmptyView>.shift(top: top, height: height, containerHeight: container, viewportTop: 50, viewportHeight: 800)
        }
        XCTAssertEqual(shift(top: 100), 0)                      // 还没滚到
        XCTAssertEqual(shift(top: -300), 366)                   // 贴在工具栏下方
        XCTAssertEqual(shift(top: -2000), 800)                  // 不超出左栏底部
        XCTAssertEqual(shift(top: -100, height: 1000, container: 2000), 0)     // 比可见区域高：底部还没露出来
        XCTAssertEqual(shift(top: -500, height: 1000, container: 2000), 284)     // 底部露出来后贴在底部
        XCTAssertEqual(shift(top: -300, container: 380), 0)     // 右栏更长时不动
    }
}
