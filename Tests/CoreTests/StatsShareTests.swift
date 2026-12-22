import SwiftUI
import XCTest
@testable import DeadlinerTestHost

/// 任务统计分享卡片：数据推算、可勾选的内容，以及各排版、风格、配色的渲染（只用占位数据）。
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

    /// 一学期 9 门课的专注时长（分钟）。
    private static let courses: [(String, Int)] = [("高等数学", 620), ("线性代数", 480), ("大学物理", 455), ("程序设计", 390), ("数据结构", 300),
                                                   ("大学英语", 240), ("概率论", 180), ("思想政治", 95), ("体育", 40)]

    private func focus(_ categories: [(String, Int)] = courses) -> OverviewStore.FocusRange {
        let items = categories.map { (title: $0.0, seconds: $0.1 * 60) }
        return OverviewStore.FocusRange(totalSeconds: items.reduce(0) { $0 + $1.seconds }, sessions: 64, activeDays: 21, categories: items)
    }

    private func month(focus: OverviewStore.FocusRange? = nil) -> StatsShareData {
        let pattern = [0, 2, 1, 3, 0, 4, 2, 1, 0, 5, 3, 2, 1, 0, 2, 6, 3, 1, 2, 0, 1, 2, 3, 4, 0, 1, 2, 2, 3, 1]
        return .range(scope: .selectedMonth, start: date(2026, 11, 1), end: date(2026, 11, 30), review: review(days(date(2026, 11, 1), date(2026, 11, 30)) { pattern[$0] }),
                      distribution: distribution, periods: periods, timing: timing, focus: focus ?? self.focus(), now: now)
    }

    private func year() -> StatsShareData {
        // 12 月 31 日之前都在范围内，今天（12 月 7 日）之后是未来。
        .range(scope: .thisYear, start: date(2026, 1, 1), end: date(2026, 12, 31),
               review: review(days(date(2026, 1, 1), date(2026, 12, 31)) { ($0 * 7 % 11) % 5 == 0 ? 0 : ($0 * 7 % 11) % 5 }),
               distribution: distribution, periods: periods, timing: timing,
               focus: focus([("工作", 3200), ("学习", 2100), ("阅读", 900), ("运动", 400)]), now: now)
    }

    private func long() -> StatsShareData {
        .range(scope: .custom, start: date(2024, 3, 1), end: date(2026, 11, 30),
               review: review(days(date(2024, 3, 1), date(2026, 11, 30)) { ($0 * 5 % 13) % 4 }),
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
        XCTAssertEqual(StatsShareData.title(scope: .selectedMonth, start: date(2026, 11, 1), end: date(2026, 11, 30), now: now), localizedExpectation("2026年11月", "November 2026"))
        XCTAssertEqual(StatsShareData.title(scope: .thisYear, start: date(2026, 1, 1), end: date(2026, 12, 7), now: now), localizedExpectation("2026年", "2026"))
        XCTAssertEqual(StatsShareData.title(scope: .last30Days, start: date(2026, 11, 8), end: date(2026, 12, 7), now: now), localizedExpectation("近 30 天", "Last 30 days"))
        XCTAssertEqual(StatsShareData.title(scope: .custom, start: date(2026, 5, 1), end: date(2026, 6, 2), now: now), localizedExpectation("5月1日 – 6月2日", "May 1 – Jun 2"))
        XCTAssertEqual(StatsShareData.title(scope: .custom, start: date(2025, 12, 20), end: date(2026, 1, 3), now: now), localizedExpectation("2025年12月20日 – 2026年1月3日", "Dec 20, 2025 – Jan 3, 2026"))
        XCTAssertEqual(StatsShareData.span(date(2026, 11, 1), date(2026, 11, 30)), localizedExpectation("2026年11月1日 – 11月30日", "Nov 1, 2026 – Nov 30"))
        XCTAssertEqual(StatsShareData.span(date(2025, 12, 1), date(2026, 1, 31)), localizedExpectation("2025年12月1日 – 2026年1月31日", "Dec 1, 2025 – Jan 31, 2026"))
        XCTAssertEqual(month().span, localizedExpectation("2026年11月1日 – 11月30日", "Nov 1, 2026 – Nov 30"))
        XCTAssertEqual(allTime().span, localizedExpectation("截至 2026年12月7日", "As of Dec 7, 2026"))
        XCTAssertEqual(month().generated, localizedExpectation("生成于 2026年12月7日", "Generated Dec 7, 2026"))
    }

    func testDerivedNumbersOnlyCountDaysUpToToday() {
        let data = month()
        XCTAssertEqual(data.completed, 57)        // 按完成日期，与完成活动一致
        XCTAssertEqual(data.activeDays, 24)
        XCTAssertEqual(data.longestStreak, 5)     // 11月15日～19日、26日～30日
        XCTAssertEqual(data.bestDay?.completed, 6)
        XCTAssertEqual(data.bestDay?.date, "2026-11-16")
        XCTAssertEqual(data.dailyAverage, 57.0 / 30, accuracy: 1e-9)
        XCTAssertEqual(data.completionRateDelta, "+9%")
        XCTAssertEqual(data.overdueDelta, "-2")
        XCTAssertEqual(data.comparisonLabel, localizedExpectation("较前一时段", "vs. the previous period"))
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
        XCTAssertTrue(all.focusSlices.isEmpty)
    }

    func testActivityShapeFollowsTheLengthOfTheRange() {
        XCTAssertEqual(month().activityShape, .calendar)
        XCTAssertEqual(year().activityShape, .monthRows)
        XCTAssertEqual(allTime().activityShape, .monthBars)
        XCTAssertEqual(long().activityShape, .yearRows)
        XCTAssertEqual(long().span, localizedExpectation("共 1,005 天", "1,005 days"))
        XCTAssertFalse(StatsShareActivity.weekly(month()))
        XCTAssertTrue(StatsShareActivity.weekly(year()))
        XCTAssertEqual(StatsShareData.level(0, peak: 8), 0)
        XCTAssertEqual(StatsShareData.level(1, peak: 8), 0.25)
        XCTAssertEqual(StatsShareData.level(3, peak: 8), 0.5)
        XCTAssertEqual(StatsShareData.level(8, peak: 8), 1)
    }

    /// 9 门课都单独显示；超过 12 类时，第 12 类起合并成「其他」。
    func testFocusCategoriesShowUpToTwelve() {
        let slices = month().focusSlices
        XCTAssertEqual(slices.map(\.title), Self.courses.map(\.0))
        XCTAssertFalse(slices.contains { $0.isOther })

        let many = (1...15).map { ("分类\($0)", 100 - $0) }
        let shown = focus(many).shownCategories
        XCTAssertEqual(shown.count, OverviewStore.FocusRange.categoryLimit)
        XCTAssertEqual(shown.prefix(11).map(\.title), many.prefix(11).map(\.0))
        XCTAssertEqual(shown.last?.title, localizedExpectation("其他", "Other"))
        XCTAssertEqual(shown.last?.isOther, true)
        XCTAssertEqual(shown.last?.seconds, many.dropFirst(11).reduce(0) { $0 + $1.1 * 60 })
        XCTAssertEqual(shown.reduce(0) { $0 + $1.seconds }, many.reduce(0) { $0 + $1.1 * 60 })

        // 用户自己有一个叫「其他」的分类时，与合并出来的「其他」不冲突。
        let named = month(focus: focus([("其他", 50)] + many)).focusSlices
        XCTAssertEqual(Set(named.map(\.id)).count, named.count)

        let ranges = StatsShareDonut.ranges(slices)
        XCTAssertEqual(ranges.first?.start, 0)
        XCTAssertEqual(ranges.last?.end ?? 0, 1, accuracy: 1e-9)
    }

    // MARK: 内容

    func testMetricsFollowSelectionAvailabilityAndCapacity() {
        let picked = StatsShareOptions(items: [.focusTime, .total, .bestMonth, .overdue, .activeDays])
        // 按固定顺序；全部时间才有的「最多的一月」去掉；概要最多 3 个。
        XCTAssertEqual(StatsShareCard.metrics(month(), layout: .summary, options: picked).map(\.item), [.total, .overdue, .activeDays])
        XCTAssertEqual(StatsShareCard.metrics(month(), layout: .report, options: picked).map(\.item), [.total, .overdue, .activeDays, .focusTime])
        XCTAssertEqual(StatsShareCard.metrics(allTime(), layout: .activity, options: picked).map(\.item), [.total, .overdue, .bestMonth])

        let rate = StatsShareOptions(items: [.completionRate, .overdue, .bestDay])
        let metrics = StatsShareCard.metrics(month(), layout: .summary, options: rate)
        XCTAssertEqual(metrics.map(\.delta), ["+9%", "-2", nil])
        XCTAssertEqual(metrics.map(\.deltaGood), [true, true, true])
        XCTAssertEqual(metrics[2].value, localizedExpectation("6 项", "6 items"))
        XCTAssertEqual(metrics[2].note, localizedExpectation("11月16日", "Nov 16"))
        var off = rate
        off.comparison = false
        XCTAssertEqual(StatsShareCard.metrics(month(), layout: .summary, options: off).map(\.delta), [nil, nil, nil])
        XCTAssertEqual(StatsShareCard.metrics(allTime(), layout: .summary, options: rate).map(\.delta), [nil, nil])
    }

    func testDefaultsAreAvailableAndFit() {
        for layout in StatsShareLayout.allCases {
            for allTime in [false, true] {
                let items = StatsShareItem.defaults(for: layout, allTime: allTime)
                XCTAssertTrue(items.allSatisfy { $0.isAvailable(allTime: allTime) }, "\(layout) \(allTime)")
                if let capacity = layout.capacity { XCTAssertLessThanOrEqual(items.count, capacity) }
                XCTAssertEqual(Set(items).count, items.count)
            }
        }
        XCTAssertFalse(StatsShareSection.focusCategories.isAvailable(allTime: true))
        XCTAssertEqual(StatsShareItem.Group.allCases.flatMap(\.items), StatsShareItem.allCases)
    }

    func testSettingsRoundTrip() {
        let items: [StatsShareItem] = [.overdue, .total, .focusTime]
        let encoded = StatsShareSettings.encode(items)
        XCTAssertEqual(encoded, "overdue,total,focusTime")
        // 解出来按固定顺序；不认识的值忽略。
        XCTAssertEqual(StatsShareSettings.decode(encoded + ",unknown") as [StatsShareItem]?, [.total, .overdue, .focusTime])
        XCTAssertEqual(StatsShareSettings.decode("") as [StatsShareItem]?, [])
        XCTAssertNil(StatsShareSettings.decode(nil) as [StatsShareItem]?)
        XCTAssertEqual(StatsShareSettings.itemsKey(.summary, allTime: true), "overview.share.items.summary.all")
    }

    // MARK: 渲染

    private func pngSize(_ view: some View, scale: CGFloat = 1) throws -> CGSize {
        let png = try XCTUnwrap(StatsShareExport.png(view, scale: scale))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
        return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
    }

    /// 固定比例的排版（概要、活动）：每种风格、每种范围、最占地方的数字组合，内容本来的高度都不超过卡片。
    func testFixedLayoutsFitTheirHeight() throws {
        let ranges = [("month", month()), ("year", year()), ("long", long()), ("all", allTime())]
        let heavy: [[StatsShareItem]] = [[.completionRate, .overdue, .bestDay], [.averageTime, .busiestPeriod, .bestDay],
                                         [.completionRate, .bestMonth, .monthlyAverage], [.focusTime, .focusSessions, .dailyAverage]]
        var report: [String] = []
        for style in StatsShareStyle.allCases {
            for layout in [StatsShareLayout.summary, .activity] {
                var worst: CGFloat = 0
                var worstPNG: Data?
                for (name, data) in ranges {
                    for items in heavy {
                        let card = StatsShareCard(data: data, layout: layout, style: style, palette: .fresh,
                                                  options: StatsShareOptions(items: items), natural: true)
                        let png = try XCTUnwrap(StatsShareExport.png(card, scale: 1))
                        let height = CGFloat(try XCTUnwrap(NSBitmapImageRep(data: png)).pixelsHigh)
                        if height > worst { (worst, worstPNG) = (height, png) }
                        XCTAssertLessThanOrEqual(height, layout.height!, "\(style) \(layout) \(name) \(items)")
                    }
                }
                // 最高的一张留着，超出时可以看是哪里占了地方。
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-snapshots", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try worstPNG?.write(to: directory.appendingPathComponent("share-natural-\(style.rawValue)-\(layout.rawValue).png"))
                report.append("\(style.rawValue)-\(layout.rawValue): \(Int(worst))/\(Int(layout.height!))")
            }
        }
        print("NATURAL " + report.joined(separator: ", "))
    }

    /// 导出 1080 像素宽；固定排版的高度是 3 倍。另拼几张总览图：风格 × 配色、风格 × 排版、各种范围。
    func testRenderGalleries() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let (monthData, yearData, allData, longData) = (month(), year(), allTime(), long())
        let fewCategories = month(focus: focus([("工作", 900), ("学习", 600), ("阅读", 240), ("运动", 120)]))

        for layout in StatsShareLayout.allCases {
            let size = try pngSize(StatsShareCard(data: monthData, layout: layout, style: .cards, palette: .fresh,
                                                  options: .defaults(for: layout, allTime: false)), scale: StatsShareCard.exportScale)
            XCTAssertEqual(size.width, 1080)
            if let height = layout.height { XCTAssertEqual(size.height, height * 3) }
        }

        func save(_ view: some View, _ name: String) throws {
            let png = try XCTUnwrap(StatsShareExport.png(view.padding(24).background(Color(white: 0.88)), scale: 1))
            let url = directory.appendingPathComponent(name)
            try png.write(to: url)
            print("SNAPSHOT \(url.path)")
        }

        // 风格 × 配色（概要）。
        let summaryOptions = StatsShareOptions(items: [.completionRate, .overdue, .bestDay])
        try save(VStack(alignment: .leading, spacing: 20) {
            ForEach(StatsShareStyle.allCases) { style in
                HStack(alignment: .top, spacing: 20) {
                    ForEach(StatsSharePalette.allCases) { palette in
                        StatsShareCard(data: monthData, layout: .summary, style: style, palette: palette, options: summaryOptions)
                    }
                }
            }
        }, "share-styles-palettes.png")

        // 风格 × 排版：概要、活动、长图（9 门课）、长图（4 类）。
        let reportOptions = StatsShareOptions(items: StatsShareItem.defaults(for: .report, allTime: false) + [.bestDay])
        let pairs: [(StatsShareStyle, StatsSharePalette)] = [(.cards, .fresh), (.minimal, .ink), (.editorial, .paper), (.receipt, .sunset)]
        try save(HStack(alignment: .top, spacing: 20) {
            ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                VStack(spacing: 20) {
                    StatsShareCard(data: monthData, layout: .summary, style: pair.0, palette: pair.1, options: .defaults(for: .summary, allTime: false))
                    StatsShareCard(data: monthData, layout: .activity, style: pair.0, palette: pair.1, options: .defaults(for: .activity, allTime: false))
                }
            }
        }, "share-styles-layouts.png")
        try save(HStack(alignment: .top, spacing: 20) {
            ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                StatsShareCard(data: monthData, layout: .report, style: pair.0, palette: pair.1, options: reportOptions)
            }
        }, "share-styles-report.png")
        try save(HStack(alignment: .top, spacing: 20) {
            StatsShareCard(data: fewCategories, layout: .report, style: .cards, palette: .night, options: reportOptions)
            StatsShareCard(data: monthData, layout: .report, style: .cards, palette: .forest, options: reportOptions)
            StatsShareCard(data: monthData, layout: .report, style: .minimal, palette: .vivid, options: reportOptions)
            StatsShareCard(data: monthData, layout: .report, style: .editorial, palette: .night, options: reportOptions)
        }, "share-report-palettes.png")

        // 各种范围（活动排版）与全部时间。
        try save(VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 20) {
                ForEach(StatsShareStyle.allCases) { style in
                    StatsShareCard(data: yearData, layout: .activity, style: style, palette: .forest, options: .defaults(for: .activity, allTime: false))
                }
            }
            HStack(alignment: .top, spacing: 20) {
                ForEach(StatsShareStyle.allCases) { style in
                    StatsShareCard(data: longData, layout: .activity, style: style, palette: .night, options: .defaults(for: .activity, allTime: false))
                }
            }
            HStack(alignment: .top, spacing: 20) {
                ForEach(StatsShareStyle.allCases) { style in
                    StatsShareCard(data: allData, layout: .activity, style: style, palette: .paper, options: .defaults(for: .activity, allTime: true))
                }
            }
        }, "share-ranges.png")
        try save(HStack(alignment: .top, spacing: 20) {
            ForEach(StatsShareStyle.allCases) { style in
                StatsShareCard(data: allData, layout: .report, style: style, palette: .fresh, options: .defaults(for: .report, allTime: true))
            }
        }, "share-alltime-report.png")
    }
}
