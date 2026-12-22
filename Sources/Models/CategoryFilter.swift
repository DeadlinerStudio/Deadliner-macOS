import Foundation

/// 分类筛选：可以同时选多个分类，也可以加上「未分类」。什么都没选就是全部。
struct CategoryFilter: Equatable {
    static let uncategorized = "__uncategorized"
    var selected: Set<String> = []

    var isActive: Bool { !selected.isEmpty }

    /// 分类已被删除的内容按「未分类」算（与分类详情一致）。
    func matches(_ categoryId: String?, known: Set<String>) -> Bool {
        guard isActive else { return true }
        return selected.contains(categoryId.flatMap { known.contains($0) ? $0 : nil } ?? Self.uncategorized)
    }

    /// 去掉已经不存在的分类，不留下看不见的筛选条件。
    func pruned(known: Set<String>) -> CategoryFilter {
        CategoryFilter(selected: selected.intersection(known.union([Self.uncategorized])))
    }

    mutating func set(_ id: String, _ on: Bool) {
        if on { selected.insert(id) } else { selected.remove(id) }
    }
}

extension CategoryFilter {
    init(_ defaults: UserDefaults?, key: String) { selected = Set(defaults?.stringArray(forKey: key) ?? []) }

    func save(to defaults: UserDefaults?, key: String) { defaults?.set(selected.sorted(), forKey: key) }
}

extension UserDefaults {
    /// 记住各页的筛选和范围。测试中为 nil：测试共用一份偏好，上一个测试的选择会影响下一个。
    @MainActor static var pageChoices: UserDefaults? { AppDelegate.isRunningTests ? nil : .standard }
}
