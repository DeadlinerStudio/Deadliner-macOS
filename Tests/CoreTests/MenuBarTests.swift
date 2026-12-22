import SwiftUI
import XCTest
@testable import DeadlinerTestHost

/// 菜单栏汇总：今天到期、逾期、下一个截止与设置编码。
final class MenuBarSummaryTests: XCTestCase {
    private let calendar = Calendar.current
    private var now: Date { calendar.date(bySettingHour: 10, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_800_000_000))! }

    private func task(_ id: String, due: TimeInterval?, state: TaskItem.State = .active) -> TaskItem {
        TaskItem(id: id, title: id, note: "", startAt: nil, dueAt: due.map { now.addingTimeInterval($0) }, state: state,
                 isStarred: false, categoryId: nil, subtaskDone: 0, subtaskTotal: 0, createdAt: now.addingTimeInterval(-86400), updatedAt: nil)
    }

    func testCountsAndOrdering() {
        let tasks = [
            task("later-today", due: 3600 * 5),
            task("overdue", due: -3600),
            task("tomorrow", due: 86400 + 3600),
            task("no-due", due: nil),
            task("done", due: 3600, state: .completed),
        ]
        let summary = MenuBarSummary.make(tasks: tasks, habits: [], today: HabitDay(date: "x", completed: 1, total: 3, fraction: 1 / 3),
                                          focusTodaySeconds: 4800, focusDays: [], now: now)
        XCTAssertEqual(summary.activeCount, 4)
        XCTAssertEqual(summary.overdue, 1)
        XCTAssertEqual(summary.dueToday, 1)
        XCTAssertEqual(summary.pending, 2)
        XCTAssertEqual(summary.upcoming.map(\.id), ["overdue", "later-today", "tomorrow"])
        XCTAssertEqual(summary.next?.id, "later-today")
        XCTAssertEqual(summary.value(for: .habits, now: now), "1/3")
        XCTAssertEqual(summary.value(for: .focus, now: now), "1h20")
        XCTAssertEqual(summary.value(for: .next, now: now), localizedExpectation("5小时", "5h"))
    }

    /// 面板数据格与「即将到期」范围。测试日期 2027-01-15 是周五：周日仍在本周，下周二不在。
    func testWeekCountsAndUpcomingRange() {
        let tasks = [
            task("overdue", due: -3600),
            task("today", due: 3600 * 5),
            task("tomorrow", due: 86400 + 3600),
            task("sunday", due: 86400 * 2 + 3600),
            task("next-week", due: 86400 * 4),
        ]
        let summary = MenuBarSummary.make(tasks: tasks, habits: [], today: nil, focusTodaySeconds: 600,
                                          focusDays: [], now: now, focusWeekSeconds: 5400)
        XCTAssertEqual(summary.dueTomorrow, 1)
        XCTAssertEqual(summary.dueThisWeek, 3)
        XCTAssertEqual(summary.pendingThisWeek, 4)
        XCTAssertEqual(summary.activeToday, 5)
        XCTAssertEqual(summary.value(for: .focusThisWeek), "1h30")
        XCTAssertEqual(summary.value(for: .pendingThisWeek), "4")
        XCTAssertEqual(summary.upcoming(in: .today, now: now).map(\.id), ["overdue", "today"])
        XCTAssertEqual(summary.upcoming(in: .threeDays, now: now).map(\.id), ["overdue", "today", "tomorrow", "sunday"])
        XCTAssertEqual(summary.upcoming(in: .week, now: now).map(\.id), ["overdue", "today", "tomorrow", "sunday"])
        XCTAssertEqual(summary.upcoming(in: .all, now: now).count, 5)
        // 自定义：只含截止日期在范围内的任务（不自动带上逾期的）。
        let custom = DateRange(start: now.addingTimeInterval(86400), end: now.addingTimeInterval(86400 * 4))
        XCTAssertEqual(summary.upcoming(in: .custom, now: now, custom: custom).map(\.id), ["tomorrow", "sunday", "next-week"])
        XCTAssertEqual(PanelStat.decode(nil), PanelStat.defaults)
        XCTAssertEqual(PanelStat.decode("overdue,focusThisWeek"), [.overdue, .focusThisWeek])
    }

    func testSettingsEncoding() {
        XCTAssertEqual(StatusField.decode("overdue,focus"), [.overdue, .focus])
        XCTAssertEqual(StatusField.decode(""), StatusField.defaults)
        XCTAssertEqual(PanelSection.decode(nil), PanelSection.defaults)
        XCTAssertEqual(PanelSection.decode(""), [])
        XCTAssertEqual(PanelSection.encode([.tasks, .sync]), "tasks,sync")
    }

    /// 横向专注图的星期不折行：英文三个字母与一个字符的行一样高。
    @MainActor
    func testHorizontalFocusChartKeepsWeekdaysOnOneLine() {
        func height(_ labels: [String]) -> CGFloat {
            var summary = MenuBarSummary()
            summary.focusDays = labels.map { .init(label: $0, seconds: 1800) }
            return NSHostingView(rootView: MenuBarPanelContent(summary: summary, style: .list, sections: [.focusChart], syncStatus: .idle, now: now,
                                                               focusOrientation: .horizontal)).fittingSize.height
        }
        let single = height(["1", "2", "3", "4", "5", "6", "7"])
        XCTAssertEqual(height(["Sat", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri"]), single, accuracy: 0.5)
        XCTAssertEqual(height(["六", "日", "一", "二", "三", "四", "五"]), single, accuracy: 0.5)
    }

    /// 菜单栏项目的宽度跟随内容（2026-11-01：关掉尺寸约束后宽度没被设上，图标只显示一半、数字消失）。
    @MainActor
    func testStatusItemLengthFollowsContent() throws {
        let summary = MenuBarSummary.make(tasks: (0..<12).map { task("t\($0)", due: -3600 * Double($0 + 1)) }, habits: [], today: nil,
                                          focusTodaySeconds: 0, focusDays: [], now: now)
        XCTAssertEqual(summary.pending, 12)
        let content = StatusLabelView(summary: summary, style: .iconCount, fields: [], now: now)
        let expected = NSHostingView(rootView: content).fittingSize.width.rounded(.up)
        XCTAssertGreaterThan(expected, 30)

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        defer { NSStatusBar.system.removeStatusItem(item) }
        MenuBarController.attachLabel(AnyView(content), to: item)
        let deadline = Date().addingTimeInterval(2)
        while abs(item.length - expected) > 1 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(item.length, expected, accuracy: 1)
    }
}
