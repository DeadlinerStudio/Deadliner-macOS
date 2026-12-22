import XCTest
import Shared
@testable import DeadlinerTestHost

/// Lifi 的习惯工具：回传给模型的周期字段由新的 schedule / goal 推出；按关键词读取习惯时不把空描述当成文字。
@MainActor
final class LifiHabitToolTests: XCTestCase {
    private func call(kind: String, window: String, target: Int32, algorithm: Bool = false) -> ToolCall.CreateHabit {
        let schedule = HabitSchedule(kind: HabitScheduleKind.entries.first { $0.name == kind }!, startOn: "2026-12-01", endOn: nil,
                                     weekdaysMask: kind == "WEEKLY_DAYS" ? KotlinInt(int: 0b111_1111) : nil,
                                     algorithmKey: algorithm ? HabitAlgorithms.shared.EBBINGHAUS_CLASSIC_V1 : nil)
        let goal = HabitGoal(window: HabitGoalWindow.entries.first { $0.name == window }!, targetCount: target)
        return ToolCall.CreateHabit(name: "示例习惯", schedule: schedule, goal: goal, tracking: HabitTracking(mode: HabitTrackingMode.checkOff, unit: nil, defaultIncrement: 1), reminder: nil,
                                    compatibilityWarning: nil, agent: nil, reason: nil, executionMode: nil)
    }

    func testLegacyPeriodMatchesCoreRules() {
        XCTAssertEqual(LifiToolExecutor.period(call(kind: "WEEKLY_DAYS", window: "SCHEDULED_DAY", target: 1)), "DAILY")
        XCTAssertEqual(LifiToolExecutor.period(call(kind: "WEEKLY_DAYS", window: "WEEK", target: 3)), "WEEKLY")
        XCTAssertEqual(LifiToolExecutor.period(call(kind: "WEEKLY_DAYS", window: "MONTH", target: 8)), "MONTHLY")
        XCTAssertEqual(LifiToolExecutor.period(call(kind: "ONCE", window: "SCHEDULED_DAY", target: 1)), "ONCE")
        XCTAssertEqual(LifiToolExecutor.period(call(kind: "ALGORITHM", window: "SCHEDULED_DAY", target: 1, algorithm: true)), "EBBINGHAUS")
    }

    /// 确认时看到的目标要与保存的一致：单位、哪几天、一次性日期都要写出来。
    func testHabitSummaryMatchesWhatWillBeSaved() {
        var draft = HabitDraft(name: "阅读")
        XCTAssertEqual(LifiAssistantView.habitSummary(draft), localizedExpectation("每个执行日 1 次", "Every scheduled day 1 times"))
        draft.trackingMode = .quantity
        draft.targetCount = 20
        draft.unit = localizedExpectation("分钟", "min")
        XCTAssertEqual(LifiAssistantView.habitSummary(draft), localizedExpectation("每个执行日 20 分钟", "Every scheduled day 20 min"))
        draft.weekdaysMask = 0b10101
        XCTAssertEqual(LifiAssistantView.habitSummary(draft), localizedExpectation("每个执行日 20 分钟 · 每周一、三、五", "Every scheduled day 20 min · Weekly Mon, Wed, Fri"))
        draft.unit = " "
        XCTAssertTrue(LifiAssistantView.habitSummary(draft).hasPrefix(localizedExpectation("每个执行日 20 次 · ", "Every scheduled day 20 times · ")))
        draft.scheduleKind = .algorithm
        XCTAssertTrue(LifiAssistantView.habitSummary(draft).hasSuffix(localizedExpectation("复习计划", "Review plan")))
        // 起止日期会一起保存；年份写错也要看得出来。
        draft.startOn = Calendar.current.date(from: DateComponents(year: 2031, month: 1, day: 5))!
        draft.endOn = Calendar.current.date(from: DateComponents(year: 2031, month: 1, day: 31))!
        XCTAssertTrue(LifiAssistantView.habitSummary(draft).hasSuffix(localizedExpectation("复习计划 · 2031年1月5日开始 · 2031年1月31日结束",
                                                                                         "Review plan · starts Jan 5, 2031 · ends Jan 31, 2031")))
        draft.scheduleKind = .once
        XCTAssertTrue(LifiAssistantView.habitSummary(draft).hasSuffix(localizedExpectation("一次 2031年1月5日", "Once Jan 5, 2031")))
    }

    func testCreateHabitPayloadAndKeywordSearch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lifi-habit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = MacCoreContainer(databaseURL: directory.appendingPathComponent(MacCoreContainer.databaseFileName), deviceId: "lifi-habit")
        defer { container.close() }
        let executor = LifiToolExecutor(database: container.database) {}

        let created = executor.execute(call(kind: "WEEKLY_DAYS", window: "LIFETIME", target: 30))
        XCTAssertTrue(created.json.contains("\"goalType\":\"TOTAL\""))
        XCTAssertTrue(created.json.contains("\"totalTarget\":30"))
        XCTAssertTrue(created.json.contains("\"timesPerPeriod\":30"))

        var draft = HabitDraft()
        draft.name = "示例：没有描述的习惯"
        _ = try HabitCommands(database: container.database) {}.save(draft)
        let read = { (word: String) in executor.execute(ToolCall.ReadHabits(keywords: [word], agent: nil, reason: nil, executionMode: nil)).json }
        XCTAssertTrue(read("没有描述").contains("\"count\":1"))
        XCTAssertTrue(read("nil").contains("\"count\":0"), "空描述不应被当成「nil」文字")
        XCTAssertTrue(read("optional").contains("\"count\":0"))
    }
}
