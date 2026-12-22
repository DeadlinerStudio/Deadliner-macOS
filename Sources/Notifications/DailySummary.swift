import Foundation
import UserNotifications

/// 设置保存的是本地钟表的时、分。夏令时切换日从午夜加经过分钟会提前或延后一小时。
enum LocalReminderTime {
    static func validated(_ minutes: Int) -> Int { (0..<1440).contains(minutes) ? minutes : 9 * 60 }

    static func on(_ day: Date, minutes: Int, calendar: Calendar) -> Date {
        let value = validated(minutes)
        return calendar.date(bySettingHour: value / 60, minute: value % 60, second: 0, of: day,
                             matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
            ?? calendar.startOfDay(for: day)
    }
}

/// 每日摘要通知（与安卓「每日摘要通知」相同）：每天固定时间推送一条任务概况——
/// 今天到期、已逾期、进行中各有多少。系统通知的内容在排程时就固定了，所以每次数据变化、
/// 应用激活和每 30 分钟都按最新任务重新排下一次（只排一条，替换旧的）。
enum DailySummary {
    static let enabledKey = "notifications.dailySummary"
    static let minutesKey = "notifications.dailySummaryMinutes"
    static let identifier = "daily-summary.next"
    static let kind = "DAILY_SUMMARY"

    struct Counts: Equatable {
        var dueToday = 0
        var overdue = 0
        var inProgress = 0
    }

    /// 下一次推送的时间：今天的设定时间还没到就是今天，否则是明天。
    static func nextFire(minutes: Int, now: Date, calendar: Calendar = .current) -> Date {
        let today = LocalReminderTime.on(now, minutes: minutes, calendar: calendar)
        if today > now { return today }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86400)
        return LocalReminderTime.on(tomorrow, minutes: minutes, calendar: calendar)
    }

    /// 按推送时刻统计进行中的任务（与安卓相同：已过截止为逾期，截止在当天为今天到期，其余为进行中）。
    static func counts(_ tasks: [TaskItem], at fire: Date, calendar: Calendar = .current) -> Counts {
        var counts = Counts()
        for task in tasks where task.state == .active {
            guard let due = task.dueAt else { counts.inProgress += 1; continue }
            if due < fire { counts.overdue += 1 }
            else if calendar.isDate(due, inSameDayAs: fire) { counts.dueToday += 1 }
            else { counts.inProgress += 1 }
        }
        return counts
    }

    static func title(_ counts: Counts) -> String {
        if counts.dueToday == 1 { return String(localized: "今日任务概览 - 1 个任务今日到期") }
        return counts.dueToday == 0 ? String(localized: "今日任务概览") : String(localized: "今日任务概览 - \(counts.dueToday) 个任务今日到期")
    }

    static func body(_ counts: Counts) -> String {
        String(localized: "🔥逾期 \(counts.overdue) ｜ ⌛️进行中 \(counts.inProgress)")
    }

    /// 设置：是否开启（需要同时开启通知）与推送时间（分钟，默认 9:00，与安卓相同）。
    static func settings(_ defaults: UserDefaults = .standard) -> (enabled: Bool, minutes: Int) {
        (defaults.bool(forKey: NotificationSettings.enabledKey) && defaults.bool(forKey: enabledKey),
         LocalReminderTime.validated(defaults.object(forKey: minutesKey) as? Int ?? 9 * 60))
    }

    /// 通知中心可以乱序回复。每个中心只接受最后发出的查询，关闭或改时间立即使旧计划失效。
    private final class Scheduling: @unchecked Sendable {
        private let lock = NSLock()
        private var pending: [ObjectIdentifier: UUID] = [:]
        func begin(_ center: PendingNotificationCenter) -> UUID {
            let id = UUID()
            lock.withLock { pending[ObjectIdentifier(center)] = id }
            return id
        }
        func cancel(_ center: PendingNotificationCenter) {
            lock.withLock { pending[ObjectIdentifier(center)] = nil }
        }
        func commit(_ id: UUID, center: PendingNotificationCenter, update: () -> Void) {
            lock.withLock {
                let key = ObjectIdentifier(center)
                guard pending[key] == id else { return }
                pending[key] = nil
                update()
            }
        }
    }
    private static let scheduling = Scheduling()
    static func cancelPending(center: PendingNotificationCenter = SystemNotificationCenter.shared) {
        scheduling.cancel(center)
    }

    /// 按当前任务重新排下一条摘要；关闭时移除。和已排的那条相同（时间与内容都没变）时不再重新添加，
    /// 关闭且本来就没有排时也不发出删除请求。
    static func schedule(tasks: [TaskItem], now: Date = Date(), defaults: UserDefaults = .standard,
                         center: PendingNotificationCenter = SystemNotificationCenter.shared) {
        nonisolated(unsafe) let request = self.request(tasks: tasks, now: now, defaults: defaults)
        let id = scheduling.begin(center)
        center.pendingRequests { pending in
            scheduling.commit(id, center: center) {
                let current = pending.first { $0.identifier == identifier }
                guard let request else {
                    if current != nil {
                        center.remove([identifier])
                        center.removeDelivered([identifier])
                    }
                    return
                }
                if let current, UserNotificationSink.signature(current) == UserNotificationSink.signature(request) { return }
                center.add(request)
            }
        }
    }

    /// 要排的摘要请求；关闭时为 nil。
    static func request(tasks: [TaskItem], now: Date = Date(), defaults: UserDefaults = .standard) -> UNNotificationRequest? {
        let setting = settings(defaults)
        guard setting.enabled else { return nil }
        let fire = nextFire(minutes: setting.minutes, now: now)
        let counts = counts(tasks, at: fire)
        let content = UNMutableNotificationContent()
        content.title = title(counts)
        content.body = body(counts)
        content.sound = .default
        content.userInfo = ["ownerUid": "", "kind": kind]
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
        return UNNotificationRequest(identifier: identifier, content: content,
                                     trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
    }
}
