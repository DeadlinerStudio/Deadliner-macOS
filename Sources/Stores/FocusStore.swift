import Foundation
import Observation
import Shared
import SwiftUI

/// 专注统计与记录。记录由计时窗（`FocusTimerStore`）产生，这里可以把时长改短或删除记录。
/// 汇总（今天 / 本周 / 本月 / 累计与最近 7 天）每次写入后刷新，菜单栏、「今天」页和专注页都用它；
/// 全部记录和时间投入由 Core 在后台线程一次读出，只有正在显示记录的界面才会触发读取。
@MainActor
@Observable
final class FocusStore {
    struct Summary: Equatable {
        var totalSeconds: Int
        var sessionCount: Int
        var taskSeconds = 0
        var habitSeconds = 0

        init(totalSeconds: Int, sessionCount: Int, taskSeconds: Int = 0, habitSeconds: Int = 0) {
            self.totalSeconds = totalSeconds
            self.sessionCount = sessionCount
            self.taskSeconds = taskSeconds
            self.habitSeconds = habitSeconds
        }

        init(core summary: FocusStatisticsSummary) {
            self.init(totalSeconds: Int(summary.totalDurationSeconds), sessionCount: Int(summary.sessionCount),
                      taskSeconds: Int(summary.durationByTarget?.taskDurationSeconds ?? 0),
                      habitSeconds: Int(summary.durationByTarget?.habitDurationSeconds ?? 0))
        }
    }

    /// 专注的目标：一个任务或一个习惯。
    struct Target: Hashable, Sendable {
        let id: String
        let isHabit: Bool

        var core: FocusTargetRef { FocusTargetRef(kind: isHabit ? .habit : .task, uid: id) }
    }

    /// 目标现在的状态（与 Core 的 FocusManagedTargetStatus 对应）。
    enum TargetStatus: String, Sendable {
        case active = "ACTIVE", completed = "COMPLETED", archived = "ARCHIVED", abandoned = "ABANDONED", deleted = "DELETED"
    }

    struct Session: Identifiable, Equatable, Sendable {
        let id: String
        let target: Target
        /// 目标现在的名称；目标已删除时是计时时的名称。
        var title: String
        /// 计时时的名称。
        var originalTitle: String
        var status = TargetStatus.active
        var isCountdown: Bool
        var startedAt: Date?
        var endedAt: Date?
        var durationSeconds: Int
        /// 时长最多可以改成多少秒。
        var maximumSeconds: Int
        var completionKind: String
        /// 习惯专注归属的日期（`yyyy-MM-dd`）和当时打卡的数量；没有打卡时数量为 nil。
        var habitDate: String?
        var habitAmount: Int?
        /// 所专注的任务的完成时机（任务已完成时）。
        var timing: CompletionTiming?
    }

    /// 一天的记录。总时长和次数是这一天全部记录的，不受分页影响。
    struct Day: Identifiable, Equatable, Sendable {
        let date: String
        let seconds: Int
        let count: Int
        var sessions: [Session]
        var id: String { date }
    }

    /// 从最近一条开始的一段记录；`count` 与 `seconds` 是全部记录的。
    struct History: Equatable, Sendable {
        var days: [Day]
        let count: Int
        let seconds: Int
        let todaySeconds: Int
        let hasMore: Bool
        var shownCount: Int { days.reduce(0) { $0 + $1.sessions.count } }
    }

    /// 全部时间里，每个目标和每个分类各投入了多少（都已按时长从多到少排好）。
    struct Allocation: Equatable {
        struct Item: Identifiable, Equatable {
            let id: String
            let title: String
            let seconds: Int
            let count: Int
            /// 按分类统计时为 nil。
            var target: Target?
            var isDeleted = false
            var category: CategoryItem?
        }

        let totalSeconds: Int
        let targets: [Item]
        let categories: [Item]
    }

    /// 可以开始专注的任务或习惯。
    struct StartTarget: Identifiable, Equatable {
        let id: Target
        let title: String
    }

    /// 每次多显示的条数。
    static let pageSize = 50

    private(set) var today = Summary(totalSeconds: 0, sessionCount: 0)
    private(set) var thisWeek = Summary(totalSeconds: 0, sessionCount: 0)
    private(set) var thisMonth = Summary(totalSeconds: 0, sessionCount: 0)
    private(set) var allTime = Summary(totalSeconds: 0, sessionCount: 0)
    /// 最近 7 天每天的专注时长（Core overview.daily）。
    private(set) var recentDays: [OverviewStore.FocusPoint] = []
    /// 每次刷新加 1。显示记录的界面把它放进 `.task(id:)`，数据变化后重新取自己要的部分。
    private(set) var version = 0
    /// 最近一次读取记录失败的原因；读到后清空。
    private(set) var loadError: String?

    /// Core 一次读出的全部记录与统计。都是不可变的数据类，可以在后台线程分页和转换。
    private struct Snapshot: @unchecked Sendable {
        let core: FocusManagementSnapshot
    }

    @ObservationIgnored private let database: DeadlinerDatabase
    @ObservationIgnored private let didCorrect: () -> Void
    @ObservationIgnored private var bridge: IosOverviewStateBridge?
    @ObservationIgnored private var stopped = false
    /// 当前版本的快照：几个界面同时需要时只读一次，翻页也不再读数据库。
    @ObservationIgnored private var load: (version: Int, task: _Concurrency.Task<Snapshot?, Never>)?
    @ObservationIgnored private var reading: [Int: CheckedContinuation<Snapshot?, Never>] = [:]
    /// 当前快照里已经查过的任务完成时机。
    @ObservationIgnored private var timings: [String: CompletionTiming?] = [:]

    /// `didCorrect`：调整或删除了一条记录，让其他显示专注时长的界面刷新。
    init(database: DeadlinerDatabase, didCorrect: @escaping () -> Void = {}) {
        self.database = database
        self.didCorrect = didCorrect
    }

    /// 退出前调用。正在后台读记录时等它读完（记录多、机器慢时可能要一两秒，最多等 3 秒），避免查询落在已关闭的数据库上。
    func stop() {
        let deadline = Date().addingTimeInterval(3)
        while !reading.isEmpty, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        stopped = true
        reading.keys.forEach { finish($0, nil) }
        let old = bridge
        bridge = nil
        old?.close()
    }

    /// 更新汇总，并让正在显示记录的界面重新读取。
    func refresh() {
        let overview = database.focusStatistics.overview()
        today = Summary(core: overview.today)
        thisWeek = Summary(core: overview.thisWeek)
        thisMonth = Summary(core: overview.thisMonth.summary)
        allTime = Summary(core: overview.allTime)
        recentDays = overview.daily.suffix(7).map(OverviewStore.FocusPoint.init(core:))
        version += 1
    }

    // MARK: - 记录

    /// 最近 `limit` 条记录；`target` 不为 nil 时只看这个任务或习惯。读取失败时返回 nil，原因在 `loadError`。
    func history(limit: Int, target: Target? = nil) async -> History? {
        guard let snapshot = await snapshot() else { return nil }
        var history = await _Concurrency.Task.detached(priority: .userInitiated) {
            History(core: snapshot.core.historyPage(limit: Int32(clamping: limit), target: target?.core), today: snapshot.core.asOfDate)
        }.value
        guard !stopped else { return nil }
        for day in history.days.indices {
            for index in history.days[day].sessions.indices {
                history.days[day].sessions[index].timing = timing(history.days[day].sessions[index])
            }
        }
        return history
    }

    /// 一条记录的最新内容；已被删除或读取失败时返回 nil。
    func session(_ id: String) async -> Session? {
        guard let snapshot = await snapshot() else { return nil }
        return await _Concurrency.Task.detached(priority: .userInitiated) {
            snapshot.core.records.first { $0.session.uid == id }.map(Session.init(core:))
        }.value
    }

    /// 可以开始专注的任务和习惯，顺序与 Core 相同。读取失败时返回 nil，原因在 `loadError`。
    func startTargets() async -> [StartTarget]? {
        await snapshot()?.core.startTargets.map { StartTarget(id: Target(core: $0.target), title: $0.title) }
    }

    func allocation() async -> Allocation? {
        guard let snapshot = await snapshot(), !stopped else { return nil }
        let categories = Dictionary(database.categories.list().map { ($0.uid, CategoryItem(core: $0)) }, uniquingKeysWith: { first, _ in first })
        return Allocation(core: snapshot.core.allTime, categories: categories)
    }

    /// 读取失败后重试。
    func retry() {
        load = nil
        version += 1
    }

    private func snapshot() async -> Snapshot? {
        guard !stopped else { return nil }
        if load?.version != version {
            let version = version
            timings = [:]
            load = (version, _Concurrency.Task { await read(version) })
        }
        return await load?.task.value
    }

    private func read(_ version: Int) async -> Snapshot? {
        guard let bridge = openBridge() else { return nil }
        return await withCheckedContinuation { continuation in
            reading[version] = continuation
            bridge.loadFocusManagementSnapshot { [weak self] core in
                MainActor.assumeIsolated {
                    self?.loadError = nil
                    self?.finish(version, Snapshot(core: core))
                }
            } onError: { [weak self] message in
                MainActor.assumeIsolated {
                    self?.loadError = message
                    self?.finish(version, nil)
                }
            }
        }
    }

    private func finish(_ version: Int, _ snapshot: Snapshot?) {
        reading.removeValue(forKey: version)?.resume(returning: snapshot)
    }

    private func openBridge() -> IosOverviewStateBridge? {
        if bridge == nil, !stopped { bridge = IosOverviewStateBridge(database: database) }
        return bridge
    }

    private func timing(_ session: Session) -> CompletionTiming? {
        guard !session.target.isHabit, session.status == .completed || session.status == .archived else { return nil }
        if let known = timings[session.target.id] { return known }
        let timing = database.tasks.find(uid: session.target.id).flatMap { CompletionTiming.of(TaskItem(core: $0)) }
        timings[session.target.id] = .some(timing)
        return timing
    }

    // MARK: - 更正

    /// 调整一条专注记录的时长（Core 只允许改短）。`completion` 在主线程回调，失败时带说明。
    func adjust(_ session: Session, seconds: Int, completion: @escaping (String?) -> Void) {
        mutate(session, seconds: KotlinLong(value: Int64(seconds)), completion: completion)
    }

    /// 删除一条专注记录（软删除，会同步到其他设备）。
    func delete(_ session: Session, completion: @escaping (String?) -> Void) {
        mutate(session, seconds: nil, completion: completion)
    }

    private func mutate(_ session: Session, seconds: KotlinLong?, completion: @escaping (String?) -> Void) {
        guard let bridge = openBridge() else { return }
        // 界面显示之后，这条记录可能又被同步改过：以数据库里现在的为准，不覆盖别处的更正。
        guard let current = database.focusSessions.find(uid: session.id), !current.isDeleted else {
            refresh()
            return completion(String(localized: "这条记录已在别处删除"))
        }
        guard Int(current.durationSeconds) == session.durationSeconds else {
            refresh()
            return completion(String(localized: "这条记录的时长刚在别处改过，请确认后重试"))
        }
        bridge.mutateFocusSession(sessionUid: session.id, durationSeconds: seconds) { [weak self, weak bridge] outcome, error in
            MainActor.assumeIsolated {
                guard let self, let bridge, self.bridge === bridge else { return }
                self.refresh()
                self.didCorrect()
                switch outcome.name {
                case "APPLIED", "NO_OP": completion(nil)
                case "INVALID_DURATION": completion(String(localized: "时长只能改短，且不能为 0"))
                case "TIMER_NOT_FOUND": completion(String(localized: "这条记录已在别处删除"))
                default: completion(error ?? String(localized: "操作失败（\(outcome.name)）"))
                }
            }
        }
    }
}

// MARK: - 从 Core 转换

private extension FocusStore.Target {
    init(core ref: FocusTargetRef) {
        self.init(id: ref.uid, isHabit: ref.kind.name == "HABIT")
    }
}

private extension FocusStore.Session {
    init(core record: FocusManagementRecord) {
        let session = record.session
        self.init(
            id: session.uid,
            target: .init(core: session.boundTarget),
            title: record.title,
            originalTitle: session.targetTitleSnapshot,
            status: FocusStore.TargetStatus(rawValue: record.targetStatus.name) ?? .deleted,
            isCountdown: session.mode.name == "COUNTDOWN",
            startedAt: CoreDates.parseInstant(session.startedAt),
            endedAt: CoreDates.parseInstant(session.endedAt),
            durationSeconds: Int(session.durationSeconds),
            maximumSeconds: Int(record.maximumAdjustmentSeconds),
            completionKind: session.completionKind.name,
            habitDate: session.habitOccurredOn,
            habitAmount: session.habitRecordedAmount.map { Int(truncating: $0) }
        )
    }
}

private extension FocusStore.History {
    init(core page: FocusManagementHistoryPage, today: String) {
        days = page.days.map {
            .init(date: $0.date, seconds: Int($0.durationSeconds), count: Int($0.sessionCount), sessions: $0.records.map(FocusStore.Session.init(core:)))
        }
        count = Int(page.totalCount)
        seconds = Int(page.totalSeconds)
        todaySeconds = days.first { $0.date == today }?.seconds ?? 0
        hasMore = page.hasMore
    }
}

private extension FocusStore.Allocation {
    init(core statistics: FocusStatisticsSnapshot, categories known: [String: CategoryItem]) {
        totalSeconds = Int(statistics.summary.totalDurationSeconds)
        targets = statistics.targets.map {
            let target = FocusStore.Target(core: $0.target)
            return Item(id: "\(target.isHabit)-\(target.id)", title: $0.title, seconds: Int($0.durationSeconds), count: Int($0.sessionCount),
                        target: target, isDeleted: !$0.isAvailable)
        }
        categories = statistics.categories.map {
            Item(id: $0.categoryUid ?? "", title: $0.categoryTitle ?? String(localized: "未分类"), seconds: Int($0.durationSeconds),
                 count: Int($0.sessionCount), category: $0.categoryUid.flatMap { known[$0] })
        }
    }
}

extension EnvironmentValues {
    /// 专注统计与记录（任务、习惯窗口里的专注区使用）；测试与预览中为 nil。
    @Entry var focusStore: FocusStore?
}
