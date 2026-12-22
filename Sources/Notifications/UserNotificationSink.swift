import Foundation
import UserNotifications

/// 系统通知中心里本应用用到的操作；测试中用内存实现代替。
protocol PendingNotificationCenter: AnyObject, Sendable {
    func pendingRequests(_ completion: @escaping @Sendable ([UNNotificationRequest]) -> Void)
    func remove(_ identifiers: [String])
    func add(_ request: UNNotificationRequest)
    /// 已经弹出、还留在通知中心里的提醒。
    func deliveredRequests(_ completion: @escaping @Sendable ([UNNotificationRequest]) -> Void)
    func removeDelivered(_ identifiers: [String])
}

final class SystemNotificationCenter: PendingNotificationCenter, @unchecked Sendable {
    static let shared = SystemNotificationCenter()
    private var center: UNUserNotificationCenter { .current() }

    func pendingRequests(_ completion: @escaping @Sendable ([UNNotificationRequest]) -> Void) {
        center.getPendingNotificationRequests { completion($0) }
    }

    func remove(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func add(_ request: UNNotificationRequest) { center.add(request) }

    func deliveredRequests(_ completion: @escaping @Sendable ([UNNotificationRequest]) -> Void) {
        center.getDeliveredNotifications { completion($0.map(\.request)) }
    }

    func removeDelivered(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}

/// 一次重算的结果。
struct NotificationPlan: Sendable {
    var reminders: [PlannedNotification]
    /// 习惯之后各次的提醒要逐日计算，放到真正写入系统时才在后台算一次。
    var habits: HabitReminders? = nil
    /// 判断已弹出的提醒是否过期；为 nil 时不动已弹出的。
    var delivered: DeliveredPolicy? = nil
}

/// 把 Core 算出的提醒同步到系统通知中心。只管理带 `deadliner.` 前缀的请求。
///
/// Core 每次数据库提交后都会重算，应用激活、定时刷新也会触发，短时间内常有多次：
/// - 合并：`coalesceDelay` 内的多次调用只按最后一次执行；
/// - 串行：上一次与系统通知中心的比对完成后才开始下一次，旧的计划不会晚到并覆盖新的；
/// - 只改有变化的：与已排的请求逐条比较（时间、标题、正文、类型），没变的不重新添加；
/// - 收回过期的：任务完成、改期、删除，习惯已打卡，或关掉这类提醒后，已弹出的也从通知中心移除。
final class UserNotificationSink: NotificationSink, @unchecked Sendable {
    static let prefix = "deadliner."

    private let center: PendingNotificationCenter
    private let coalesceDelay: TimeInterval
    private let queue = DispatchQueue(label: "com.deadliner.macos.notification-sink")
    // 以下状态只在 `queue` 上读写。
    private var latest: NotificationPlan?
    private var stopped = false
    private var flushScheduled = false
    private var inFlight = false
    private var onIdle: [@Sendable () -> Void] = []

    init(center: PendingNotificationCenter = SystemNotificationCenter.shared, coalesceDelay: TimeInterval = 0.5) {
        self.center = center
        self.coalesceDelay = coalesceDelay
    }

    func replaceAll(with plan: NotificationPlan) {
        queue.async { self.latest = plan; self.scheduleFlush() }
    }

    func removeAll() { replaceAll(with: NotificationPlan(reminders: [])) }

    /// 退出前调用：返回后不再读数据库（随后就会关闭）。
    func stop() {
        queue.sync { stopped = true; latest = nil }
    }

    /// 等所有已提交的计划都写入系统后回调（测试使用）。
    func whenIdle(_ completion: @escaping @Sendable () -> Void) {
        queue.async {
            if !self.inFlight && !self.flushScheduled && self.latest == nil { completion() } else { self.onIdle.append(completion) }
        }
    }

    private func scheduleFlush() {
        guard !flushScheduled, !inFlight, !stopped else { return }
        flushScheduled = true
        queue.asyncAfter(deadline: .now() + coalesceDelay) {
            self.flushScheduled = false
            self.flush()
        }
    }

    private func flush() {
        guard !inFlight, let plan = latest else { return }
        latest = nil
        inFlight = true
        let center = center
        center.pendingRequests { pending in
            // 请求对象创建后不再修改，只在比对时读取。
            nonisolated(unsafe) let pending = pending
            guard plan.delivered != nil else { return self.queue.async { self.apply(plan, pending: pending, delivered: []) } }
            center.deliveredRequests { delivered in
                nonisolated(unsafe) let delivered = delivered
                self.queue.async { self.apply(plan, pending: pending, delivered: delivered) }
            }
        }
    }

    private func apply(_ plan: NotificationPlan, pending: [UNNotificationRequest], delivered: [UNNotificationRequest]) {
        inFlight = false
        if !stopped {
            let now = Date()
            let desired = Self.requests(for: plan.reminders + (plan.habits?.upcoming(now: now) ?? []), now: now)
            let changes = Self.diff(pending: pending, desired: desired)
            center.remove(changes.remove)
            changes.add.forEach(center.add)
            let stale = Self.stale(delivered, plan: plan)
            center.removeDelivered(stale)
            Diagnostics.notifications.debug(
                "replan desired=\(desired.count, privacy: .public) added=\(changes.add.count, privacy: .public) removed=\(changes.remove.count, privacy: .public) retracted=\(stale.count, privacy: .public)")
        }
        if latest != nil {
            scheduleFlush()
        } else {
            let waiting = onIdle
            onIdle = []
            waiting.forEach { $0() }
        }
    }

    // MARK: - 计算（纯函数，便于测试）

    struct Changes {
        var remove: [String] = []
        var add: [UNNotificationRequest] = []
    }

    static func requests(for plan: [PlannedNotification], now: Date) -> [UNNotificationRequest] {
        NotificationQuota.select(plan.filter { $0.fireAt > now })
            .map { item in
                let content = UNMutableNotificationContent()
                content.title = item.title
                content.body = item.body
                content.sound = .default
                content.userInfo = item.info.userInfo
                // 合并提醒没有单一任务，不能提供点击后无效的完成、删除或稍后按钮。
                content.categoryIdentifier = item.ownerUid.isEmpty ? "" : TaskNotificationActions.category(forKind: item.kind)
                let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: item.fireAt)
                return UNNotificationRequest(identifier: item.id, content: content,
                                             trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
            }
    }

    static func diff(pending: [UNNotificationRequest], desired: [UNNotificationRequest]) -> Changes {
        let wanted = Set(desired.map(\.identifier))
        let existing = Dictionary(pending.filter { $0.identifier.hasPrefix(prefix) }.map { ($0.identifier, $0) },
                                  uniquingKeysWith: { first, _ in first })
        var changes = Changes()
        changes.remove = existing.keys.filter { !wanted.contains($0) }.sorted()
        changes.add = desired.filter { request in
            guard let current = existing[request.identifier] else { return true }
            return signature(current) != signature(request)
        }
        return changes
    }

    /// 已弹出的任务、习惯提醒（包括「稍后提醒」弹出的）中过期的。每日摘要、专注倒计时等其他通知不归这里管。
    static func stale(_ delivered: [UNNotificationRequest], plan: NotificationPlan) -> [String] {
        guard let policy = plan.delivered else { return [] }
        return delivered.filter { request in
            guard request.identifier.hasPrefix(prefix) || request.identifier.hasPrefix(TaskNotificationActions.snoozePrefix) else { return false }
            return policy.isStale(ReminderInfo(request.content.userInfo)) { plan.habits?.isOpen($0, on: $1) ?? true }
        }.map(\.identifier)
    }

    /// 判断两个请求是否相同：触发时间（到秒）、标题、正文、按钮类别、类型、所属任务和它的版本。
    static func signature(_ request: UNNotificationRequest) -> String {
        let c = (request.trigger as? UNCalendarNotificationTrigger)?.dateComponents
        let time = [c?.year, c?.month, c?.day, c?.hour, c?.minute, c?.second].map { $0.map(String.init) ?? "-" }.joined(separator: ".")
        let info = ReminderInfo(request.content.userInfo)
        let versions = info.versions.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ",")
        return [time, request.content.title, request.content.body, request.content.categoryIdentifier,
                info.kind, info.ownerUid, info.day ?? "", versions].joined(separator: "\u{1F}")
    }
}
