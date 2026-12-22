import Foundation
import Observation

/// 「搜索」页的关键词和范围，切换页面后还在，退出应用后清空。
@MainActor
@Observable
final class SearchStore {
    enum Scope: String, CaseIterable, Identifiable {
        case all, active, archive
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: String(localized: "全部")
            case .active: String(localized: "清单")
            case .archive: String(localized: "归档")
            }
        }
    }

    var query = ""
    var scope: Scope = .all
}

/// 在各页面已经读入内存的内容里查找，不读数据库，因此可以边输入边更新。
struct SearchResults: Equatable {
    var ideas: [CaptureStore.Idea] = []
    var tasks: [TaskItem] = []
    var habits: [HabitItem] = []
    var archivedTasks: [TaskItem] = []
    var archivedHabits: [ArchiveStore.ArchivedHabit] = []

    var count: Int { ideas.count + tasks.count + habits.count + archivedTasks.count + archivedHabits.count }

    /// 「清单」是还没归档的内容，「归档」是归档的任务和习惯。
    func limited(to scope: SearchStore.Scope) -> SearchResults {
        switch scope {
        case .all: self
        case .active: SearchResults(ideas: ideas, tasks: tasks, habits: habits)
        case .archive: SearchResults(archivedTasks: archivedTasks, archivedHabits: archivedHabits)
        }
    }

    /// 关键词按空白（包括全角空格）拆开。
    static func words(_ query: String) -> [String] { query.split(whereSeparator: \.isWhitespace).map(String.init) }

    /// 每个词都要在标题或备注里出现，不区分大小写和重音；标题里就能找全的排在前面，其余保持原来的顺序。
    static func find(_ query: String, ideas: [CaptureStore.Idea], tasks: [TaskItem], habits: [HabitItem],
                     archivedTasks: [TaskItem], archivedHabits: [ArchiveStore.ArchivedHabit]) -> SearchResults {
        let words = words(query)
        guard !words.isEmpty else { return SearchResults() }
        func search<Item>(_ items: [Item], title: (Item) -> String, note: (Item) -> String) -> [Item] {
            var inTitle: [Item] = [], others: [Item] = []
            for item in items {
                let rest = words.filter { !title(item).localizedStandardContains($0) }
                if rest.isEmpty { inTitle.append(item); continue }
                let note = note(item)
                if !note.isEmpty, rest.allSatisfy({ note.localizedStandardContains($0) }) { others.append(item) }
            }
            return inTitle + others
        }
        return SearchResults(
            ideas: search(ideas, title: \.text, note: { _ in "" }),
            tasks: search(tasks, title: \.title, note: \.note),
            habits: search(habits, title: \.name, note: \.note),
            archivedTasks: search(archivedTasks, title: \.title, note: \.note),
            archivedHabits: search(archivedHabits, title: \.name, note: \.note)
        )
    }
}
