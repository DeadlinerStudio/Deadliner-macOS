import AppKit
import Shared
import UserNotifications

/// 把 Core 的通知编排接到系统通知中心：数据库提交（包括同步合并）后 Core 自动重新计算提醒；
/// 另外在应用激活、通知送达和每 30 分钟时刷新一次，排上习惯的下一次提醒。
@MainActor
final class NotificationController: NSObject, UNUserNotificationCenterDelegate {
    private let database: DeadlinerDatabase
    private let center: PendingNotificationCenter
    private let sink: UserNotificationSink
    private let open: (ReminderInfo) -> Void
    /// 通知按钮「完成」「删除」「打卡」交给任务、习惯命令执行（由 AppDelegate 提供）。
    var perform: ((_ action: TaskNotificationActions.Action, _ reminder: ReminderInfo) -> Void)?
    private var timer: Timer?
    private var summaryWork: DispatchWorkItem?
    private var stopped = false
    private var snoozeGeneration = 0

    init(database: DeadlinerDatabase, center: PendingNotificationCenter = SystemNotificationCenter.shared,
         open: @escaping (ReminderInfo) -> Void) {
        self.database = database
        self.center = center
        sink = UserNotificationSink(center: center)
        self.open = open
        super.init()
    }

    func start() {
        guard !stopped, timer == nil else { return }
        UNUserNotificationCenter.current().delegate = self
        TaskNotificationActions.register()
        _ = database.configureNotificationUpdates(
            gateway: MacNotificationGateway(sink: sink, taskReminders: { NotificationSettings.taskReminders() },
                                            habits: HabitReminders(database: database)),
            policyProvider: Self.policyProvider,
            interactionsProvider: Self.interactionsProvider
        )
        timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    // Core 会在任意线程调用这两个回调（例如同步合并在后台线程提交后），
    // 所以它们必须是非隔离的；写在本类的方法里会被当作主线程专用，在后台调用时 Swift 会直接终止应用。
    nonisolated static let policyProvider: @Sendable () -> NotificationPolicy = { NotificationSettings.policy() }
    nonisolated static let interactionsProvider: @Sendable () -> NotificationInteractionState = {
        NotificationInteractionState(taskResults: [], dismissedHabitOccurrences: [])
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        if timer != nil, UNUserNotificationCenter.current().delegate === self {
            UNUserNotificationCenter.current().delegate = nil
        }
        DailySummary.cancelPending(center: center)
        sink.stop()
        timer?.invalidate()
        timer = nil
        summaryWork?.cancel()
    }

    /// 设置变化后传 `force: true`。
    func refresh(force: Bool = false) {
        guard !stopped else { return }
        database.triggerNotificationInfoUpdate(force: force)
        scheduleDailySummary()
    }

    /// 按当前任务重新排下一条每日摘要（数据变化后由 AppModel 调用）。
    /// 写入、激活、刷新常在同一瞬间先后触发，0.5 秒内的多次只执行最后一次。
    func scheduleDailySummary() {
        guard !stopped else { return }
        summaryWork?.cancel()
        DailySummary.cancelPending(center: center)
        snoozeGeneration &+= 1
        let work = DispatchWorkItem { [weak self] in
            guard let self, !stopped else { return }
            DailySummary.schedule(tasks: self.database.tasks.list().filter { !$0.isDeleted }.map(TaskItem.init(core:)), center: self.center)
            self.pruneSnoozes(enabled: UserDefaults.standard.bool(forKey: NotificationSettings.enabledKey))
        }
        summaryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// 打开通知开关时请求系统授权；返回是否已获授权。
    static func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    static func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        await MainActor.run { refresh() }
        return [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let action = TaskNotificationActions.action(for: response.actionIdentifier)
        nonisolated(unsafe) let content = response.notification.request.content
        await MainActor.run { handle(action, content: content) }
    }

    /// 点了提醒上的按钮（`action`）或提醒本身（nil）。系统会自己收回被点的那条提醒。
    func handle(_ action: TaskNotificationActions.Action?, content: UNNotificationContent) {
        guard !stopped else { return }
        let info = ReminderInfo(content.userInfo)
        switch action {
        case .complete?, .delete?, .checkIn?:
            if let action, !info.ownerUid.isEmpty { perform?(action, info) }
            refresh()
        case .later?:
            if UserDefaults.standard.bool(forKey: NotificationSettings.enabledKey) { snooze(info.ownerUid, content: content) }
        case .ignore?:
            // 只是不再显示这一次：每个习惯每天只提醒一次，不需要另外记下来。
            refresh()
        case nil:
            refresh()
            open(info)
        }
    }

    // MARK: - 稍后提醒

    /// 按剩余时间的一半（至少 1 小时）再提醒一次；任务完成、放弃或删除后自动取消。
    func snooze(_ uid: String, content original: UNNotificationContent, now: Date = Date(),
                center: PendingNotificationCenter? = nil) {
        guard !stopped, !uid.isEmpty, let task = database.tasks.find(uid: uid), !task.isDeleted, task.state == .active else { return }
        let hours = TaskNotificationActions.laterDelayHours(dueAt: CoreDates.parseLocal(task.dueAt), now: now)
        guard let content = original.mutableCopy() as? UNMutableNotificationContent else { return }
        content.categoryIdentifier = TaskNotificationActions.categoryId
        // 等待期间改了任务也照常提醒，所以不带版本；弹出后只在任务结束时收回。
        var info = ReminderInfo(original.userInfo)
        info.versions = [uid: ""]
        content.userInfo = info.userInfo
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(hours * 3600), repeats: false)
        (center ?? self.center).add(UNNotificationRequest(identifier: TaskNotificationActions.snoozeId(uid), content: content, trigger: trigger))
        Diagnostics.notifications.info("snoozed task reminder hours=\(hours, privacy: .public)")
    }

    /// 去掉已经不需要的「稍后提醒」（任务已不在进行中或已删除）。
    func pruneSnoozes(center: PendingNotificationCenter? = nil, enabled: Bool = true) {
        guard !stopped else { return }
        let center = center ?? self.center
        snoozeGeneration &+= 1
        let request = snoozeGeneration
        center.pendingRequests { [weak self] pending in
            let ids = pending.map(\.identifier).filter { $0.hasPrefix(TaskNotificationActions.snoozePrefix) }
            guard !ids.isEmpty else { return }
            DispatchQueue.main.async {
                guard let self, !self.stopped, request == self.snoozeGeneration else { return }
                guard enabled else { center.remove(ids); return }
                let database = self.database
                let stale = ids.filter { id in
                    let uid = String(id.dropFirst(TaskNotificationActions.snoozePrefix.count))
                    guard let task = database.tasks.find(uid: uid), !task.isDeleted else { return true }
                    return task.state != .active
                }
                center.remove(stale)
            }
        }
    }
}
