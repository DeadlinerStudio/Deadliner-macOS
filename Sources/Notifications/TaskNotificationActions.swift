import Foundation
import UserNotifications

/// 提醒上的操作按钮（与安卓相同）。任务：完成、稍后提醒、删除；习惯：打卡、忽略。
enum TaskNotificationActions {
    static let categoryId = "deadliner.task"
    static let complete = "deadliner.action.complete"
    static let later = "deadliner.action.later"
    static let delete = "deadliner.action.delete"
    static let habitCategoryId = "deadliner.habit"
    static let checkIn = "deadliner.action.checkIn"
    static let ignore = "deadliner.action.ignore"
    /// 「稍后提醒」排出的通知，不归 `UserNotificationSink` 管理（它只管 `deadliner.` 开头的请求）。
    static let snoozePrefix = "snooze."

    enum Action: Equatable { case complete, later, delete, checkIn, ignore }

    static func action(for identifier: String) -> Action? {
        switch identifier {
        case complete: .complete
        case later: .later
        case delete: .delete
        case checkIn: .checkIn
        case ignore: .ignore
        default: nil
        }
    }

    /// 任务和习惯提醒带按钮；每日摘要没有。
    static func category(forKind kind: String) -> String {
        kind.hasPrefix("TASK") ? categoryId : kind.hasPrefix("HABIT") ? habitCategoryId : ""
    }

    static func register(on center: UNUserNotificationCenter = .current()) {
        let actions = [
            UNNotificationAction(identifier: complete, title: String(localized: "完成"), options: []),
            UNNotificationAction(identifier: later, title: String(localized: "稍后提醒"), options: []),
            UNNotificationAction(identifier: delete, title: String(localized: "删除"), options: [.destructive]),
        ]
        let habitActions = [
            UNNotificationAction(identifier: checkIn, title: String(localized: "打卡"), options: []),
            UNNotificationAction(identifier: ignore, title: String(localized: "忽略"), options: []),
        ]
        center.setNotificationCategories([
            UNNotificationCategory(identifier: categoryId, actions: actions, intentIdentifiers: []),
            UNNotificationCategory(identifier: habitCategoryId, actions: habitActions, intentIdentifiers: []),
        ])
    }

    /// 稍后提醒的间隔（与安卓相同）：剩余时间的一半，至少 1 小时；已经过了截止时间时为 1 小时。
    static func laterDelayHours(dueAt: Date?, now: Date = Date()) -> Int {
        guard let dueAt else { return 1 }
        let remaining = Int(dueAt.timeIntervalSince(now) / 3600)
        return max(1, remaining / 2)
    }

    static func snoozeId(_ uid: String) -> String { snoozePrefix + uid }
}
