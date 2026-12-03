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
