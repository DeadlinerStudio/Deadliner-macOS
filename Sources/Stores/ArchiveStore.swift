import Foundation
import Observation
import Shared

/// 归档页：已归档 / 放弃后归档的任务（Core `TaskStateMachine.isVisibleInArchive`），以及已归档的习惯。
@MainActor
@Observable
final class ArchiveStore {
    struct ArchivedHabit: Identifiable, Equatable {
        let id: String
        var name: String
        var colorHex: String?
        var categoryId: String?
        var note = ""
        /// 归档是最后一次状态变化，以最后修改时间为准。
        var archivedAt: Date?
    }

    /// 归档页列出多久以内归档的任务。只影响显示，更早的任务一直保存在数据里并随同步保留。
    enum Range: String, CaseIterable, Identifiable {
        case recent, all
        var id: String { rawValue }
        var title: String {
            switch self {
            case .recent: String(localized: "最近 \(ArchiveStore.recentDays) 天")
            case .all: String(localized: "全部")
            }
        }
    }

    /// 归档过的全部任务，新的在前。
    private(set) var allTasks: [TaskItem] = []
    private var recentTasks: [TaskItem] = []
    /// 当前范围内的任务。
    var tasks: [TaskItem] { range == .all ? allTasks : recentTasks }
    private(set) var range: Range
    private(set) var habits: [ArchivedHabit] = []
    private(set) var categories: [String: CategoryItem] = [:]
    var searchText = ""

    /// 按搜索词过滤后的归档任务与习惯。
    var visibleTasks: [TaskItem] { tasks.filter { Self.matches($0, searchText) } }
    var visibleHabits: [ArchivedHabit] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? habits : habits.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    /// 当前范围之外（更早归档）还有多少个任务；有搜索词时只数匹配的。
    var olderCount: Int { range == .all ? 0 : allTasks.filter { Self.matches($0, searchText) }.count - visibleTasks.count }

    /// 任务页搜索时，归档中匹配的任务数，不受归档页的范围限制。
    func taskMatchCount(_ query: String) -> Int {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : allTasks.filter { Self.matches($0, query) }.count
    }

    /// 用户选择的范围，会一直记住。
    func select(_ range: Range) {
        self.range = range
        defaults?.set(range.rawValue, forKey: Self.rangeKey)
    }

    /// 只在这次查看归档时列出全部，不改变记住的选择。
    func showAllForNow() { range = .all }

    /// 从任务页的「归档中还有 N 个匹配」跳来：有更早归档的匹配时直接列出全部，看到的数量与提示一致。
    func showMatches(_ query: String) {
        searchText = query
        if olderCount > 0 { showAllForNow() }
    }

    /// 离开归档页时回到记住的范围。
    func endVisit() { range = Self.savedRange(defaults) }

    private static func savedRange(_ defaults: UserDefaults?) -> Range {
        defaults?.string(forKey: rangeKey).flatMap(Range.init) ?? .recent
    }

    private static func matches(_ task: TaskItem, _ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || task.title.localizedCaseInsensitiveContains(query) || task.note.localizedCaseInsensitiveContains(query)
    }

    @ObservationIgnored private let database: DeadlinerDatabase
    let writes: CoreWriteScope
    @ObservationIgnored private let didChange: () -> Void
    @ObservationIgnored private let defaults: UserDefaults?
    static let rangeKey = "archive.range"
    nonisolated static let recentDays = 30

    init(database: DeadlinerDatabase, writes: CoreWriteScope = CoreWriteScope(), defaults: UserDefaults? = .pageChoices,
         didChange: @escaping () -> Void = {}) {
        self.database = database
        self.writes = writes
        self.defaults = defaults
        self.didChange = didChange
        range = Self.savedRange(defaults)
    }

    func refresh(now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(Self.recentDays) * 86400)
        allTasks = database.tasks.list()
            .filter { !$0.isDeleted && TaskStateMachine.shared.isVisibleInArchive(state: $0.state) }
            .map(TaskItem.init(core:))
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        // 归档时间以最后修改时间为准（归档是最后一次状态变化）。
        recentTasks = allTasks.filter { ($0.updatedAt ?? $0.completedAt ?? .distantPast) >= cutoff }
        habits = database.habits.list()
            .filter { !$0.isDeleted && $0.status.name == "ARCHIVED" }
            .map { ArchivedHabit(id: $0.uid, name: $0.name, colorHex: $0.color.map { HabitItem.hex(fromArgb: $0.intValue) }, categoryId: $0.categoryUid,
                                  note: $0.description_ ?? "", archivedAt: CoreDates.parseLocal($0.updatedAt)) }
        categories = Dictionary(
            database.categories.list().filter { !$0.isDeleted }.map { ($0.uid, CategoryItem(core: $0)) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// 恢复已归档的习惯（Core `applyStatusAction(RESTORE)`）。
    func restoreHabit(_ id: String) throws {
        try writes.checked { [self] in
            guard isArchived(id) else { throw TaskCommandError.invalidTransition }
            let outcome = database.habits.applyStatusAction(uid: id, action: HabitStatusAction.restore, occurredAt: CoreClock.now()).outcome
            guard ["APPLIED", "NO_OP"].contains(outcome.name) else { throw TaskCommandError.invalidTransition }
        }
        didChange()
    }

    @discardableResult
    func deleteHabit(_ id: String) -> Bool {
        let deleted = writes.perform { [self] in
            guard isArchived(id), writes.activeTimer?.habit_uid != id else { return false }
            database.habits.delete(uid: id, updatedAt: CoreClock.now())
            return true
        }
        guard deleted else { refresh(); return false }
        didChange()
        return true
    }

    private func isArchived(_ id: String) -> Bool {
        guard let habit = database.habits.find(uid: id) else { return false }
        return !habit.isDeleted && habit.status == HabitStatus.archived
    }
}
