import SwiftUI
import XCTest
@testable import DeadlinerTestHost

/// 窄卡片、窄窗口和较长的英文文案：文字不撑宽卡片、不拆行，放不下时换用短写法。
@MainActor
final class NarrowLayoutTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let category = CategoryItem(id: "c", name: "一个名字特别长的示例分类", iconKey: "book", colorHex: "#4A90E2", sortOrder: 0)

    private func size(_ view: some View, width: CGFloat) -> CGSize {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 10_000))
    }

    /// 按给定宽度画出来的图。两份只差一处文字的图相同，说明那处文字没有显示出来。
    private func image(_ view: some View, width: CGFloat) throws -> NSBitmapImageRep {
        let hosting = NSHostingView(rootView: view.frame(width: width).background(.white).environment(\.palette, .light).environment(\.colorScheme, .light))
        hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
        hosting.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        return rep
    }

    private func looksDifferent(_ a: some View, _ b: some View, width: CGFloat) throws -> Bool {
        try image(a, width: width).tiffRepresentation != image(b, width: width).tiffRepresentation
    }

    /// 按给定宽度排好以后的高度；文字折行时会变高。
    private func height(_ view: some View, width: CGFloat) -> CGFloat {
        NSHostingView(rootView: view.frame(width: width)).fittingSize.height
    }

    private func task(_ title: String = "示例任务的标题", start: Double? = nil, due: Double?, completed: Double? = nil, starred: Bool = false) -> TaskItem {
        func date(_ days: Double?) -> Date? { days.map { now.addingTimeInterval($0 * 86400) } }
        return TaskItem(id: "t", title: title, note: "", startAt: date(start), dueAt: date(due), state: completed == nil ? .active : .completed,
                        isStarred: starred, categoryId: "c", subtaskDone: 0, subtaskTotal: 0,
                        createdAt: now.addingTimeInterval(-86400 * 30), updatedAt: nil, completedAt: date(completed))
    }

    private func habit(mask: Int? = nil, amount: Int = 1, done: Int = 0, target: Int = 1, window: HabitItem.GoalWindow = .scheduledDay,
                       reason: String = "DUE", hint: String? = nil, days: Int? = nil, kind: HabitItem.ScheduleKind = .weeklyDays, note: String = "") -> HabitItem {
        HabitItem(id: "h", name: "示例习惯的名称", note: note, colorHex: nil, categoryId: "c", doneCount: done, targetCount: target, isCompleted: false,
                  canApplyPrimaryAction: reason == "DUE", actionKind: amount > 1 ? .addQuantity : .checkOff, actionAmount: amount,
                  unit: amount > 1 ? "ml" : nil, goalWindow: window, scheduleKind: kind, weekdaysMask: mask, isDue: reason == "DUE",
                  dueReason: reason, hintKind: hint, daysUntil: days)
    }

    // MARK: - 卡片

    /// 三列、窗口最小时卡片约 157～181 宽，双列约 246～276 宽；卡片不能超出自己的那一列。
    func testCardsStayInsideTheirColumn() {
        let tasks = [task(due: -12.96), task(due: -12.96, starred: true), task(start: 2, due: 30), task(due: 12.5),
                     task(due: 20, completed: 0), task(start: 5, due: 20, completed: 0, starred: true)]
        let habits = [habit(mask: 0b011_1111), habit(mask: 0b011_1111, amount: 1000, done: 12500, target: 60000, window: .month),
                      habit(reason: "WEEKDAY_NOT_SELECTED", days: 3), habit(reason: "BEFORE_START", days: 12), habit(reason: "ALGORITHM_NOT_DUE", days: 6, kind: .algorithm)]
        for width in [157, 181, 246, 276, 360] as [CGFloat] {
            for (index, task) in tasks.enumerated() {
                XCTAssertLessThanOrEqual(size(TaskCard(task: task, category: category, now: now), width: width).width, width + 0.5, "任务 \(index)，宽 \(width)")
            }
            for (index, habit) in habits.enumerated() {
                for selected in [nil, false] as [Bool?] {
                    let card = HabitCard(habit: habit, category: category, reason: HabitTexts.reason(habit), selected: selected)
                    XCTAssertLessThanOrEqual(size(card, width: width).width, width + 0.5, "习惯 \(index)，宽 \(width)")
                }
            }
        }
    }

    /// 最窄的卡片也看得到标题的第一个字；分类图标移到第二行，不会消失。
    func testNarrowTaskCardsKeepTitleAndCategory() throws {
        let other = CategoryItem(id: "c", name: "一个名字特别长的示例分类", iconKey: "flag", colorHex: "#4A90E2", sortOrder: 0)
        for width in [152, 157, 181] as [CGFloat] {
            for starred in [false, true] {
                for (start, due, completed) in [(nil, -12.96, nil), (12.5, 30, nil), (nil, 20, 0)] as [(Double?, Double, Double?)] {
                    func card(_ title: String, _ category: CategoryItem) -> TaskCard {
                        TaskCard(task: task(title, start: start, due: due, completed: completed, starred: starred), category: category, now: now)
                    }
                    let name = "宽 \(width) 星标 \(starred) 截止 \(due)"
                    XCTAssertTrue(try looksDifferent(card("复习下周的课程", category), card("预习下周的课程", category), width: width), "标题 \(name)")
                    XCTAssertTrue(try looksDifferent(card("复习下周的课程", category), card("复习下周的课程", other), width: width), "分类 \(name)")
                }
            }
        }
    }

    /// 习惯页「即将复习」的卡片不传原因，右上角的「N 天后复习」是唯一说明，多窄都要显示。
    func testUpcomingReviewAlwaysShowsTheDays() throws {
        for width in [157, 181, 213, 246, 276, 360] as [CGFloat] {
            func card(_ days: Int) -> HabitCard {
                HabitCard(habit: habit(reason: "ALGORITHM_NOT_DUE", hint: "NEXT_REVIEW_IN", days: days, kind: .algorithm), category: category)
            }
            XCTAssertTrue(try looksDifferent(card(3), card(7), width: width), "宽 \(width)")
        }
    }

    /// 双列时分类名称不能把备注挤到看不见。
    func testHabitNoteStaysVisibleNextToTheCategory() throws {
        for width in [246, 276] as [CGFloat] {
            func card(_ note: String) -> HabitCard { HabitCard(habit: habit(note: note), category: category) }
            XCTAssertTrue(try looksDifferent(card("睡前十分钟"), card("饭后十分钟"), width: width), "宽 \(width)")
        }
        // 反过来，备注也不能把分类名称挤得只剩省略号。
        for (note, width) in [("第三章的生词和例句", 246), ("睡前", localizedExpectation(212, 232))] as [(String, CGFloat)] {
            func card(_ name: String) -> HabitCard {
                HabitCard(habit: habit(note: note), category: CategoryItem(id: "c", name: name, iconKey: "briefcase", colorHex: "#4A90E2", sortOrder: 0))
            }
            XCTAssertTrue(try looksDifferent(card("Work"), card("Fork"), width: width), "\(note)，宽 \(width)")
        }
    }

    /// 三列、窗口最窄时，「+10,000」这样宽的按钮旁边，原因和天数也要看得到最后一个字。
    func testReasonIsCompleteNextToAWideButton() throws {
        for amount in [1, 500, 1000, 10000] {
            for passed in [true, false] {
                for (days, other) in [(12, 13), (128, 129)] {
                    func card(_ days: Int) -> HabitCard {
                        let habit = habit(amount: amount, target: 20000, reason: "BEFORE_START", hint: "STARTS_IN", days: days)
                        return HabitCard(habit: habit, category: category, reason: passed ? HabitTexts.reason(habit) : nil)
                    }
                    XCTAssertTrue(try looksDifferent(card(days), card(other), width: 157), "+\(amount)，\(days) 天，传原因 \(passed)")
                }
            }
            for (text, other) in [("Next is tomorrow", "Next is tomorrov"), ("Round complete", "Round completa"), ("下次在 12 天后", "下次在 12 天前")] {
                func card(_ text: String) -> HabitCard { HabitCard(habit: habit(amount: amount, target: 20000), category: category, reason: text) }
                XCTAssertTrue(try looksDifferent(card(text), card(other), width: 157), "+\(amount)，\(text)")
            }
        }
    }

    /// 原因后面带备注时，省略号只能落在备注里，原因要看得到最后一个字。
    func testReasonIsNeverCutByTheNote() throws {
        for width in [276, 300, 340, 380, 420] as [CGFloat] {
            func card(_ reason: String) -> HabitCard { HabitCard(habit: habit(reason: "AFTER_END", note: "第三章的生词和例句"), category: category, reason: reason) }
            XCTAssertTrue(try looksDifferent(card("已结束了"), card("已结束吗"), width: width), "宽 \(width)")
        }
    }

    func testShortTaskTexts() {
        XCTAssertEqual(TaskStatus.shortRemainingText(task(due: -12.96), now: now), localizedExpectation("逾期 12天", "12d late"))
        XCTAssertEqual(TaskStatus.shortRemainingText(task(due: 12.96), now: now), localizedExpectation("12天", "12d"))
        XCTAssertEqual(TaskStatus.shortRemainingText(task(start: 2.5, due: 30), now: now), localizedExpectation("2天后开始", "Starts in 2d"))
        XCTAssertEqual(TaskStatus.shortRemainingText(task(due: 12, completed: 0), now: now), localizedExpectation("提前 12 天", "12d early"))
        XCTAssertEqual(TaskStatus.shortRemainingText(task(due: 0, completed: 0), now: now), localizedExpectation("已完成", "Completed"))
        XCTAssertEqual(TaskStatus.shortRemainingText(task(due: nil), now: now), "")
    }

    func testShortHabitTexts() {
        XCTAssertNil(HabitTexts.shortReason(habit()))
        let cases: [(String, Int?, String)] = [
            ("WEEKDAY_NOT_SELECTED", 3, localizedExpectation("下次在 3 天后", "Next in 3 days")),
            ("WEEKDAY_NOT_SELECTED", 1, localizedExpectation("下次是明天", "Next is tomorrow")),
            ("WEEKDAY_NOT_SELECTED", nil, localizedExpectation("没有打卡日了", "No days left")),
            ("BEFORE_START", 12, localizedExpectation("12 天后开始", "Starts in 12 days")),
            ("BEFORE_START", 1, localizedExpectation("明天开始", "Starts tomorrow")),
            ("ALGORITHM_NOT_DUE", 6, localizedExpectation("6 天后复习", "Review in 6 days")),
            ("ALGORITHM_NOT_DUE", 1, localizedExpectation("明天复习", "Review tomorrow")),
            ("ALGORITHM_NOT_DUE", nil, localizedExpectation("没有复习了", "No reviews left")),
            ("AFTER_END", nil, localizedExpectation("已结束", "Ended")),
        ]
        for (reason, days, expected) in cases { XCTAssertEqual(HabitTexts.shortReason(habit(reason: reason, days: days)), expected) }
        XCTAssertEqual(HabitTexts.shortSchedule(habit(mask: 0b011_1111)), localizedExpectation("每周 6 天", "6 days/week"))
        for mask in [nil, 0b111_1111, 0b001_1111, 0b000_0100] { XCTAssertEqual(HabitTexts.shortSchedule(habit(mask: mask)), HabitTexts.schedule(habit(mask: mask))) }
        let monthly = habit(amount: 500, done: 1500, target: 20000, window: .month)
        XCTAssertEqual(HabitTexts.progress(monthly), localizedExpectation("本月 ", "This month ") + "1500/20000 ml")
        XCTAssertEqual(HabitTexts.progress(monthly, short: true), "1500/20000 ml")
        XCTAssertEqual(HabitTexts.shortReason(habit(reason: "ALGORITHM_NOT_DUE", kind: .once)), localizedExpectation("日期已过", "Date has passed"))
        for (done, target, text) in [(5800, 10000, "58%"), (29000, 100_000, "29%"), (9960, 10000, "99%"), (0, 2000, "0%"), (9000, 1_000_000, "<1%")] {
            XCTAssertEqual(HabitTexts.percent(habit(amount: 1000, done: done, target: target)), text)
        }
    }

    // MARK: - 概览

    /// 宽度够时不缩小：网格把高度平分给三行，大字号那行也要保持原来的大小。
    func testShrinkToLineOnlyLooksAtWidth() throws {
        func grid(_ shrinks: Bool) -> some View {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
                ForEach(0..<4, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("标题").font(.caption)
                        if shrinks { Text("50%").modifier(ShrinkToLine(scale: 0.5)).font(.system(size: 22, weight: .bold)) }
                        else { Text("50%").font(.system(size: 22, weight: .bold)) }
                        Text("说明").font(.caption2)
                    }
                }
            }
        }
        XCTAssertFalse(try looksDifferent(grid(true), grid(false), width: 300))
    }

    /// 一整年的热力图始终画在卡片里：侧栏最宽、窗口最小、滚动条常显时约 440 宽；宽窗口的格子大小不变。
    func testHeatmapFitsAWholeYear() {
        for width in stride(from: 440, through: 1400, by: 20) as StrideThrough<CGFloat> {
            for weeks in [1, 30, 52, 53, 54] {
                let (cell, gap) = OverviewHeatmapCard.cellSize(width: width, weeks: weeks)
                XCTAssertLessThanOrEqual(18 + CGFloat(weeks) * (cell + gap), width + 0.01, "\(width) \(weeks)")
                XCTAssertGreaterThanOrEqual(cell, 5.5)
                XCTAssertLessThanOrEqual(cell, 22)
            }
        }
        XCTAssertEqual(OverviewHeatmapCard.cellSize(width: 700, weeks: 53).gap, 3)
        XCTAssertEqual(OverviewHeatmapCard.cellSize(width: 700, weeks: 53).cell, (700 - 18 - 159) / 53, accuracy: 0.001)
    }

    /// 数字和说明不拆行：窄卡片与宽卡片一样高。
    func testOverviewNumbersStayOnOneLine() throws {
        let today = OverviewTodayCard(today: .init(), focusSeconds: 3600 * 12 + 1800)
        XCTAssertEqual(height(today, width: 420), height(today, width: 900), accuracy: 0.5)
        func card(_ comparison: String, previousTotal: Int = 40, previousRate: Double = 31) -> OverviewMetricsCard {
            let review = OverviewStore.MonthReview(daily: [], totalTasks: 148, completedTasks: 139, completionRate: 81, overdueTasks: 15,
                                                   mostActivePeriod: .overnight, averageCompletionMinutes: 1500, previousTotalTasks: previousTotal,
                                                   previousCompletedTasks: 29, previousCompletionRate: previousRate, previousOverdueTasks: 3)
            return OverviewMetricsCard(review: review, comparison: comparison)
        }
        for comparison in [String(localized: "较前一月"), String(localized: "较上一等长周期")] {
            // 402：窗口最窄、侧栏最宽、显示大小「更大」时卡片的宽度。
            for width in [402, 420, 480] as [CGFloat] {
                XCTAssertEqual(height(card(comparison), width: width), height(card(comparison), width: 1000), accuracy: 0.5, "\(comparison) \(width)")
                // 差值的最后一位看得到。
                XCTAssertTrue(try looksDifferent(card(comparison), card(comparison, previousTotal: 39), width: width), "\(comparison) \(width)")
                XCTAssertTrue(try looksDifferent(card(comparison), card(comparison, previousRate: 30), width: width), "\(comparison) \(width)")
            }
        }
    }

    // MARK: - 侧栏、日程与菜单栏

    func testProfileLinesFromLongToShort() throws {
        func lines(_ hour: Int) throws -> [String] {
            let date = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: hour)))
            return Sidebar.profileLines(date)
        }
        XCTAssertEqual(try lines(15), localizedExpectation("下午好 · 12月22日 周二|下午好 · 12月22日|12月22日 周二",
                                                           "Good afternoon · Tue, Dec 22|Good afternoon · Dec 22|Tue, Dec 22").components(separatedBy: "|"))
        let late = try lines(1)
        XCTAssertEqual(late.count, 5)
        XCTAssertTrue(late[2].hasPrefix(localizedExpectation("夜深了 · ", "It's late · ")), late[2])
        // 侧栏默认宽度下留给这一行的约 116，最短的一种一定放得下。
        XCTAssertLessThanOrEqual(size(Text(verbatim: try XCTUnwrap(late.last)).font(.caption).fixedSize(), width: 500).width, 86)
    }

    func testAgendaTimeColumnFitsItsLabels() {
        for label in [String(localized: "跨天"), String(localized: "全天"), "23:59"] {
            XCTAssertLessThanOrEqual(size(Text(verbatim: label).font(.caption.monospacedDigit()).fixedSize(), width: 500).width, TodayAgendaView.timeWidth, label)
        }
    }

    /// 仪表盘样式的数字格都只有一行标题；列表样式的标题有的占两行，四格仍然一样高。
    func testMenuBarTilesKeepOneHeight() throws {
        func panel(_ stats: [PanelStat], _ style: PanelStyle) -> some View {
            MenuBarPanelContent(summary: MenuBarSummary(), style: style, sections: [.overview], syncStatus: .idle, now: now, stats: stats)
        }
        func height(_ stats: [PanelStat]) -> CGFloat { NSHostingView(rootView: panel(stats, .dashboard)).fittingSize.height }
        XCTAssertEqual(height([.dueToday, .overdue, .activeThisWeek, .habits]), height([.dueToday, .overdue, .habits, .focusToday]), accuracy: 0.5)

        // 面板宽 330：左右各 14，四格间距 8。在每格左边缘内 5 处往下看，底色连续的一段就是格子的高度。
        // 系统玻璃离屏画不出来，和其他截图测试一样改用旧样式。
        let rep = try image(panel([.dueToday, .overdue, .activeThisWeek, .focusToday], .list).environment(\.forceLegacyGlass, true), width: 330)
        let scale = CGFloat(rep.pixelsWide) / 330
        func brightness(_ x: CGFloat, _ y: Int) -> CGFloat { rep.colorAt(x: Int(x * scale), y: y)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0 }
        let tile = (330 - 28 - 24) / 4.0
        let tiles = (0..<4).map { index -> ClosedRange<Int> in
            let left = 14 + CGFloat(index) * (tile + 8)
            var best = 0...0, start: Int?
            for y in 0..<rep.pixelsHigh {
                // 与两格之间的空隙比，明显更暗才算格子。
                if brightness(left + 5, y) < brightness(index == 3 ? left - 4 : left + tile + 4, y) - 0.02 {
                    if let from = start { if y - from > best.count - 1 { best = from...y } } else { start = y }
                } else { start = nil }
            }
            return best
        }
        XCTAssertGreaterThan(CGFloat(tiles[0].count), 40 * scale)
        for tile in tiles {
            // 圆角边缘的像素随格子的小数位置略有不同，允许差 1 点。
            XCTAssertEqual(CGFloat(tile.lowerBound), CGFloat(tiles[0].lowerBound), accuracy: scale, "\(tiles)")
            XCTAssertEqual(CGFloat(tile.upperBound), CGFloat(tiles[0].upperBound), accuracy: scale, "\(tiles)")
        }
    }
}
