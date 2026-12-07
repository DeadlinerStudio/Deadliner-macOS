import SwiftUI
import XCTest
@testable import DeadlinerTestHost

/// 任务统计分享卡片：数据推算与各风格、排版的渲染（只用占位数据）。
@MainActor
final class StatsShareTests: XCTestCase {
    private let calendar = OverviewPeriod.calendar
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 12))! }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    /// 从 `start` 到 `end`（包含）每天一条，完成数由 `count` 给出。
    private func days(_ start: Date, _ end: Date, _ count: (Int) -> Int) -> [OverviewStore.DayCount] {
        var result: [OverviewStore.DayCount] = []
        var day = start, index = 0
        while day <= end {
            result.append(OverviewStore.DayCount(date: OverviewPeriod.key(day), completed: count(index)))
            day = calendar.date(byAdding: .day, value: 1, to: day)!
            index += 1
        }
        return result
    }

    private func review(_ daily: [OverviewStore.DayCount]) -> OverviewStore.MonthReview {
        OverviewStore.MonthReview(daily: daily, totalTasks: 48, completedTasks: 39, completionRate: 81.25, overdueTasks: 3,
                                  mostActivePeriod: .evening, averageCompletionMinutes: 1500, previousTotalTasks: 40,
                                  previousCompletedTasks: 29, previousCompletionRate: 72.5, previousOverdueTasks: 5)
    }

    private let periods = [OverviewStore.PeriodCount(period: .overnight, count: 2), OverviewStore.PeriodCount(period: .morning, count: 11),
                           OverviewStore.PeriodCount(period: .afternoon, count: 9), OverviewStore.PeriodCount(period: .evening, count: 17)]
    private let timing: [CompletionTiming: Int] = [.ahead: 4, .early: 12, .onTime: 18, .late: 5]
    private let distribution = OverviewStore.History(completed: 39, pending: 9, abandoned: 2, overdue: 3)

    private func month(focus: Bool = true) -> StatsShareData {
        let pattern = [0, 2, 1, 3, 0, 4, 2, 1, 0, 5, 3, 2, 1, 0, 2, 6, 3, 1, 2, 0, 1, 2, 3, 4, 0, 1, 2, 2, 3, 1]
        return .range(scope: .selectedMonth, start: date(2026, 11, 1), end: date(2026, 11, 30), review: review(days(date(2026, 11, 1), date(2026, 11, 30)) { pattern[$0] }),
                      distribution: distribution, periods: periods, timing: timing,
                      focus: focus ? OverviewStore.FocusRange(totalSeconds: 45_000, sessions: 23, activeDays: 12) : nil, now: now)
    }

    private func year() -> StatsShareData {
        // 12 月 31 日之前都在范围内，今天（12 月 7 日）之后是未来。
        .range(scope: .thisYear, start: date(2026, 1, 1), end: date(2026, 12, 31),
               review: review(days(date(2026, 1, 1), date(2026, 12, 31)) { ($0 * 7 % 11) % 5 == 0 ? 0 : ($0 * 7 % 11) % 5 }),
               distribution: distribution, periods: periods, timing: timing, focus: nil, now: now)
    }

    private func allTime() -> StatsShareData {
        let counts = [12, 18, 9, 22, 30, 25, 14, 19, 27, 33, 21, 8]
        let months = counts.enumerated().map { index, count in
            OverviewStore.MonthCount(monthStart: OverviewPeriod.key(calendar.date(byAdding: .month, value: index - 11, to: date(2026, 12, 1))!),
                                     total: count + 4, completed: count, overdueCompleted: 1)
        }
        return .allTime(history: OverviewStore.History(completed: 412, pending: 23, abandoned: 17, overdue: 6), periods: periods,
                        monthly: months, timing: timing, now: now)
    }

    // MARK: 数据

    func testRangeTitlesAndSpansFollowTheScope() {
        XCTAssertEqual(StatsShareData.title(scope: .selectedMonth, start: date(2026, 11, 1), end: date(2026, 11, 30), now: now), "2026年11月")
        XCTAssertEqual(StatsShareData.title(scope: .thisYear, start: date(2026, 1, 1), end: date(2026, 12, 7), now: now), "2026年")
        XCTAssertEqual(StatsShareData.title(scope: .last30Days, start: date(2026, 11, 8), end: date(2026, 12, 7), now: now), "近 30 天")
        XCTAssertEqual(StatsShareData.title(scope: .custom, start: date(2026, 5, 1), end: date(2026, 6, 2), now: now), "5月1日 – 6月2日")
        XCTAssertEqual(StatsShareData.title(scope: .custom, start: date(2025, 12, 20), end: date(2026, 1, 3), now: now), "2025年12月20日 – 2026年1月3日")
        XCTAssertEqual(StatsShareData.span(date(2026, 11, 1), date(2026, 11, 30)), "2026年11月1日 – 11月30日")
        XCTAssertEqual(StatsShareData.span(date(2025, 12, 1), date(2026, 1, 31)), "2025年12月1日 – 2026年1月31日")
        XCTAssertEqual(month().span, "2026年11月1日 – 11月30日")
        XCTAssertEqual(allTime().span, "截至 2026年12月7日")
        XCTAssertEqual(month().generated, "生成于 2026年12月7日")
    }

    func testDerivedNumbersOnlyCountDaysUpToToday() {
        let data = month()
        XCTAssertEqual(data.completed, 57)        // 按完成日期，与完成活动一致
        XCTAssertEqual(data.activeDays, 24)
        XCTAssertEqual(data.longestStreak, 5)     // 11月15日～19日、26日～30日
        XCTAssertEqual(data.bestDay?.completed, 6)
        XCTAssertEqual(data.bestDay?.date, "2026-11-16")
        XCTAssertEqual(data.completionRateDelta, "+9%")
        XCTAssertEqual(data.overdueDelta, "-2")
        XCTAssertEqual(data.comparisonLabel, "较前一时段")
        XCTAssertEqual(data.pending, 6)           // 未完成里不算逾期的

        // 本年：12 月 8 日之后是未来，不计入。
        let year = year()
        XCTAssertEqual(year.elapsedDays.last?.date, "2026-12-07")
        XCTAssertEqual(year.completed, year.elapsedDays.reduce(0) { $0 + $1.completed })

        let all = allTime()
        XCTAssertEqual(all.completionRate, 412.0 / 452.0 * 100, accuracy: 1e-9)
        XCTAssertEqual(all.bestMonth?.completed, 33)
        XCTAssertEqual(all.monthlyAverage, 238.0 / 12, accuracy: 1e-9)
        XCTAssertNil(all.comparisonLabel)
        XCTAssertEqual(all.mostActivePeriod, .evening)
    }

    func testActivityShapeFollowsTheLengthOfTheRange() {
        XCTAssertEqual(month().activityShape, .calendar)
        XCTAssertEqual(year().activityShape, .monthRows)
        XCTAssertEqual(allTime().activityShape, .monthBars)
        let long = StatsShareData.range(scope: .custom, start: date(2024, 1, 1), end: date(2026, 3, 31),
                                        review: review(days(date(2024, 1, 1), date(2026, 3, 31)) { $0 % 3 }),
                                        distribution: distribution, periods: periods, timing: timing, focus: nil, now: now)
        XCTAssertEqual(long.activityShape, .yearRows)
        XCTAssertEqual(long.span, "共 821 天")
        XCTAssertEqual(StatsShareData.level(0, peak: 8), 0)
        XCTAssertEqual(StatsShareData.level(1, peak: 8), 0.25)
        XCTAssertEqual(StatsShareData.level(3, peak: 8), 0.5)
        XCTAssertEqual(StatsShareData.level(8, peak: 8), 1)
    }

    // MARK: 渲染

    /// 每种风格 × 排版各一张，另有本年、全部时间与超长自定义范围；最后拼一张总览图。
    func testRenderEveryStyleAndLayout() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let long = StatsShareData.range(scope: .custom, start: date(2024, 3, 1), end: date(2026, 11, 30),
                                        review: review(days(date(2024, 3, 1), date(2026, 11, 30)) { ($0 * 5 % 13) % 4 }),
                                        distribution: distribution, periods: periods, timing: timing, focus: nil, now: now)
        var cards: [(String, StatsShareData, StatsShareStyle, StatsShareLayout)] = []
        for style in StatsShareStyle.allCases {
            for layout in StatsShareLayout.allCases { cards.append(("share-\(style.rawValue)-\(layout.rawValue)", month(), style, layout)) }
        }
        cards += [("share-year-activity", year(), .fresh, .activity), ("share-year-report", year(), .night, .report),
                  ("share-alltime-summary", allTime(), .vivid, .summary), ("share-alltime-activity", allTime(), .paper, .activity),
                  ("share-alltime-report", allTime(), .fresh, .report), ("share-long-activity", long, .night, .activity)]
        for (name, data, style, layout) in cards {
            let png = try XCTUnwrap(StatsShareExport.png(StatsShareCard(data: data, style: style, layout: layout)))
            let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
            XCTAssertEqual(rep.pixelsWide, 1080, name)
            if let height = layout.height { XCTAssertEqual(rep.pixelsHigh, Int(height * 3), name) }
            try png.write(to: directory.appendingPathComponent("\(name).png"))
        }

        // 总览：每行一种风格（概要、活动、长图），再一行不同范围的活动排版。
        let (monthData, yearData, allData) = (month(), year(), allTime())
        let gallery = VStack(alignment: .leading, spacing: 24) {
            ForEach(StatsShareStyle.allCases) { style in
                HStack(alignment: .top, spacing: 24) {
                    ForEach(StatsShareLayout.allCases) { layout in StatsShareCard(data: monthData, style: style, layout: layout) }
                }
            }
            HStack(alignment: .top, spacing: 24) {
                StatsShareCard(data: yearData, style: .fresh, layout: .activity)
                StatsShareCard(data: allData, style: .paper, layout: .activity)
                StatsShareCard(data: long, style: .night, layout: .activity)
            }
        }
        .padding(24)
        .background(Color(white: 0.9))
        let png = try XCTUnwrap(StatsShareExport.png(gallery, scale: 1))
        let url = directory.appendingPathComponent("share-gallery.png")
        try png.write(to: url)
        print("SNAPSHOT \(url.path)")
    }
}
