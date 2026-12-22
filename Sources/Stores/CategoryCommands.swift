import Foundation
import Shared

enum CategoryCommandError: LocalizedError {
    case emptyName
    case notFound

    var errorDescription: String? {
        switch self {
        case .emptyName: String(localized: "分类名称不能为空")
        case .notFound: String(localized: "分类不存在，可能已在其他设备上删除")
        }
    }
}

/// 分类的写入命令。名称、图标、颜色的校验与回退由 Core 的 `CategoryMutation` 负责，
/// 排序值的计算与鸿蒙端一致（现有最大值 + 10）。
@MainActor
final class CategoryCommands {
    /// 可选图标，与 Core `CategoryMutation` 支持的语义 ID 一致。
    nonisolated static let iconKeys = [
        "folder", "inbox_tray", "briefcase", "office_building", "book", "education", "edit", "home",
        "shopping", "dining", "coffee", "health", "medical", "running", "fitness", "payment_card",
        "cash", "analytics", "group", "family", "creativity", "camera", "music", "reading", "inspiration",
        "calendar", "time", "flag", "idea", "travel", "flight", "gaming", "tools", "construction", "nature", "tag",
    ]

    /// 可选颜色：Core 预设分类使用的颜色。
    nonisolated static let colors = ["#3B82F6", "#8B5CF6", "#10B981", "#EF4444", "#F59E0B", "#EC4899", "#06B6D4", "#6366F1"]

    private let database: DeadlinerDatabase
    private let didChange: () -> Void

    init(database: DeadlinerDatabase, didChange: @escaping () -> Void) {
        self.database = database
        self.didChange = didChange
    }

    func list() -> [CategoryItem] {
        database.categories.list().filter { !$0.isDeleted }.map(CategoryItem.init(core:)).sorted { $0.sortOrder < $1.sortOrder }
    }

    @discardableResult
    func create(name: String, iconKey: String, colorHex: String) throws -> String {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CategoryCommandError.emptyName }
        let existing = database.categories.list().filter { !$0.isDeleted }
        let nextSortOrder = (existing.map { Int($0.sortOrder) }.max() ?? 0) + 10
        let request = CategoryMutationRequest(uid: nil, name: name, iconKey: iconKey, colorHex: colorHex)
        let category = CategoryMutation.shared.create(
            request: request, uid: PlatformIdentity.shared.doNewId(), sortOrder: Int32(clamping: nextSortOrder), now: CoreClock.now()
        )
        database.categories.create(category: category)
        didChange()
        return category.uid
    }

    func update(id: String, name: String, iconKey: String, colorHex: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CategoryCommandError.emptyName }
        guard let existing = database.categories.find(uid: id), !existing.isDeleted else { throw CategoryCommandError.notFound }
        let request = CategoryMutationRequest(uid: id, name: name, iconKey: iconKey, colorHex: colorHex)
        database.categories.update(category: CategoryMutation.shared.update(existing: existing, request: request, now: CoreClock.now()))
        didChange()
    }

    func delete(id: String) throws {
        guard database.categories.find(uid: id)?.isDeleted == false else { throw CategoryCommandError.notFound }
        database.categories.softDelete(uid: id, updatedAt: CoreClock.now())
        didChange()
    }

    /// 一个分类里的内容（与 iOS 的分类详情相同）：任务（包括已完成和归档的）、今天的习惯状态，以及已归档的习惯。
    struct Contents: Equatable {
        var tasks: [TaskItem] = []
        var habits: [HabitItem] = []
        var archivedHabits: [HabitItem] = []
        var isEmpty: Bool { tasks.isEmpty && habits.isEmpty && archivedHabits.isEmpty }
    }

    /// 所有分类的内容；键为分类 ID，nil 表示未分类。一次读完，列表里不必每个分类各读一遍数据库。
    func contents(now: Date = Date()) -> [String?: Contents] {
        let known = Set(list().map(\.id))
        // 分类已删除的任务和习惯按「未分类」显示（与任务页的筛选一致）。
        func key(_ uid: String?) -> String? { uid.flatMap { known.contains($0) ? $0 : nil } }
        var result: [String?: Contents] = [:]
        for task in TaskListStore.sorted(database.tasks.list().filter { !$0.isDeleted }.map(TaskItem.init(core:)), by: .dueDate) {
            result[key(task.categoryId), default: Contents()].tasks.append(task)
        }
        let day = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: now)
        let today = Kotlinx_datetimeLocalDate(year: Int32(day.year!), month: Int32(day.month!), day: Int32(day.day!))
        for status in HabitPresentationEngine.shared.statuses(habits: database.habits.list().filter { !$0.isDeleted },
                                                              records: database.habits.allRecords(), rawDate: HabitDates.string(now), today: today) {
            let list: WritableKeyPath<Contents, [HabitItem]> = status.habit.status == HabitStatus.archived ? \.archivedHabits : \.habits
            result[key(status.habit.categoryUid), default: Contents()][keyPath: list].append(HabitItem(core: status))
        }
        return result
    }

    func contents(of id: String?) -> Contents { contents()[id] ?? Contents() }

    /// 已删除的预设分类重新加回来（Core `restorePresets`）。
    func restorePresets() {
        _ = database.categories.restorePresets()
        didChange()
    }
}
