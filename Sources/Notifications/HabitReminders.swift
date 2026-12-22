import Foundation
import Shared

/// 习惯之后各次的提醒，由 Core 的 `HabitReminderPlanner` 逐日计算（与 iOS 相同）：
/// 已打卡的日期、归档或删除的习惯、不需要打卡的日子都不在其中。一次排好之后几周的，退出应用后仍会照常提醒。
struct HabitReminders: @unchecked Sendable {
    /// 与 iOS 相同：只看之后 64 天。
    static let horizonDays: Int32 = 64
    static let kind = "HABIT_DUE"

    let database: DeadlinerDatabase

    func upcoming(now: Date = Date(), timeZone: TimeZone = .current) -> [PlannedNotification] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.dateComponents([.year, .month, .day], from: now)
        let from = Kotlinx_datetimeLocalDate(year: Int32(today.year!), month: Int32(today.month!), day: Int32(today.day!))
        return database.habits.list().filter { $0.reminder?.isEnabled == true }.flatMap { habit in
            plan(habit, from: from, days: Self.horizonDays).compactMap { local -> PlannedNotification? in
                // `yyyy-MM-ddTHH:mm`，本地时间。
                let parts = local.split(whereSeparator: { "-T:".contains($0) }).compactMap { Int($0) }
                guard parts.count >= 5,
                      let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
                let fire = LocalReminderTime.on(date, minutes: parts[3] * 60 + parts[4], calendar: calendar)
                guard fire > now else { return nil }
                let day = String(local.prefix(10))
                return PlannedNotification(id: "deadliner.\(Self.kind):\(habit.uid):\(day)", ownerUid: habit.uid, kind: Self.kind,
                                           title: habit.name, body: String(localized: "该打卡了"), fireAt: fire,
                                           versions: [habit.uid: habit.updatedAt], day: day)
            }
        }
    }

    /// 这一天是否还需要打卡。
    func isOpen(_ uid: String, on day: String) -> Bool {
        guard let habit = database.habits.find(uid: uid), let date = HabitProjection.localDate(day) else { return false }
        return !plan(habit, from: date, days: 0).isEmpty
    }

    private func plan(_ habit: Habit_, from: Kotlinx_datetimeLocalDate, days: Int32) -> [String] {
        HabitReminderPlanner.shared.plan(habit: habit, records: database.habits.records(habitUid: habit.uid),
                                         from: from, horizonDays: days)
    }
}

/// 系统对每个应用待发送的通知约有 64 条的上限。留 4 条给每日摘要、专注倒计时和「稍后提醒」，其余由任务和习惯分配：
/// - 最近的 30 条任务提醒和每个习惯的下一次（最多 12 个习惯）总是排上，谁也不会把对方全部挤掉；
/// - 剩余的不分任务和习惯，按时间从近到远排，几个月后的任务不会占掉近几周的习惯提醒；习惯合计最多 48 次，与 iOS 相同。
/// 应用在运行时，每次重算都会把后面的补上。
enum NotificationQuota {
    static let total = 60
    static let taskReserve = 30
    static let habitReserve = 12
    static let habitLimit = 48

    static func select(_ items: [PlannedNotification]) -> [PlannedNotification] {
        let sorted = items.sorted { ($0.fireAt, $0.id) < ($1.fireAt, $1.id) }
        func isHabit(_ item: PlannedNotification) -> Bool { item.kind.hasPrefix("HABIT_") }
        var seen: Set<String> = []
        let next = sorted.filter { isHabit($0) && seen.insert($0.ownerUid).inserted }.prefix(habitReserve)
        var kept = Set((sorted.filter { !isHabit($0) }.prefix(taskReserve) + next).map(\.id))
        var habits = next.count
        for item in sorted where kept.count < total && !kept.contains(item.id) {
            if isHabit(item) {
                guard habits < habitLimit else { continue }
                habits += 1
            }
            kept.insert(item.id)
        }
        return sorted.filter { kept.contains($0.id) }
    }
}
