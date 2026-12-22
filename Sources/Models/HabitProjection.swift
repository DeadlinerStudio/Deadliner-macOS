import Foundation
import Shared

/// 今天要不要打卡，用于「全部习惯」的分组。状态和原因都来自 Core 的 `HabitScheduleUiState`。
enum HabitTodayGroup: String, CaseIterable, Identifiable {
    case due, notToday, notStarted, ended
    var id: String { rawValue }

    var title: String {
        switch self {
        case .due: String(localized: "今天要打卡")
        case .notToday: String(localized: "今天不用打卡")
        case .notStarted: String(localized: "尚未开始")
        case .ended: String(localized: "已结束")
        }
    }

    static func of(_ habit: HabitItem) -> HabitTodayGroup {
        if habit.isDue { return .due }
        switch habit.dueReason {
        case "BEFORE_START": return .notStarted
        case "AFTER_END": return .ended
        // 只打一次的习惯过了那天、复习计划走完后，Core 给的原因仍是「今天不需复习」，但不会再有下一次。
        case "ALGORITHM_NOT_DUE": return habit.daysUntil == nil ? .ended : .notToday
        default: return .notToday
        }
    }
}

/// 用 Core 的计算得出习惯页没有直接给的两样东西：所有进行中的习惯今天的状态，以及按分类筛选后的一周完成度。
struct HabitProjection {
    var today: [HabitItem]
    /// 没有按分类筛选时为 nil，直接用 Core 的一周概览。
    var week: [HabitDay]?

    static func make(habits: [Habit_], records: [HabitRecord], today: String, week: [String] = [],
                     filter: CategoryFilter = CategoryFilter(), known: Set<String> = []) -> HabitProjection {
        let active = habits.filter { !$0.isDeleted && $0.status == HabitStatus.active }
        guard let date = localDate(today) else { return HabitProjection(today: [], week: nil) }
        let statuses = HabitPresentationEngine.shared.statuses(habits: active, records: records, rawDate: today, today: date)
        let shown = filter.isActive ? active.filter { filter.matches($0.categoryUid, known: known) } : []
        return HabitProjection(
            today: statuses.map(HabitItem.init(core:)),
            week: !filter.isActive ? nil : week.compactMap { raw in
                localDate(raw).map {
                    let day = HabitProgressEngine.shared.dayOverview(habits: shown, records: records, on: $0)
                    return HabitDay(date: raw, completed: Int(day.completedHabitCount), total: Int(day.dueHabitCount), fraction: day.completionFraction)
                }
            }
        )
    }

    /// `yyyy-MM-dd` → Core 的日期。不存在的日期返回 nil（直接交给 Kotlin 会抛出异常而崩溃）。
    static func localDate(_ raw: String) -> Kotlinx_datetimeLocalDate? {
        let parts = raw.split(separator: "-").compactMap { Int32($0) }
        guard parts.count == 3, HabitDates.date(raw) != nil else { return nil }
        return Kotlinx_datetimeLocalDate(year: parts[0], month: parts[1], day: parts[2])
    }
}
