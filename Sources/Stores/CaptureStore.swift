import Foundation
import Observation
import Shared

/// 灵感（Capture）：与 iOS 端相同，直接读写 Core 的 `CaptureRepository`（随同步到各端）。
/// Core 的 `CaptureViewModel` 需要 Kotlin 协程作用域，Swift 无法构造，因此合并按它的规则实现：
/// 按创建时间排序、去掉首尾空白，用 `\n\n---\n\n` 连接，新建一条后删除原来的几条。
@MainActor
@Observable
final class CaptureStore {
    struct Idea: Identifiable, Equatable {
        let id: String
        var text: String
        var createdAt: Date?
        var updatedAt: Date?
    }

    private(set) var items: [Idea] = []
    var searchText = ""
    /// 还没保存的文字。灵感页、「今天」页和「记灵感」小窗写的是同一份：换个地方可以接着写，
    /// 切换页面或关掉小窗都不会丢，在任何一处保存后才清空。
    var draft = ""

    /// 与 Core `CaptureViewModel` 相同的合并分隔符。
    static let mergeSeparator = "\n\n---\n\n"

    @ObservationIgnored private let database: DeadlinerDatabase
    let writes: CoreWriteScope
    @ObservationIgnored private let didChange: () -> Void

    init(database: DeadlinerDatabase, writes: CoreWriteScope = CoreWriteScope(), didChange: @escaping () -> Void = {}) {
        self.database = database
        self.writes = writes
        self.didChange = didChange
    }

    var visibleItems: [Idea] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? items : items.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    /// 未整理、未删除的灵感，新的在前。iPhone 写的时间不带时区，按本地时间读取。
    func refresh() {
        items = database.captures.listUnconsumed()
            .filter { !$0.isDeleted }
            .map { Idea(id: $0.uid, text: $0.text, createdAt: CoreDates.parseLocal($0.createdAt), updatedAt: CoreDates.parseLocal($0.updatedAt)) }
            .sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }

    @discardableResult
    func create(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let now = CoreClock.now()
        let uid = PlatformIdentity.shared.doNewId()
        database.captures.create(item: CaptureItem(uid: uid, text: trimmed, source: CaptureSource.manual, createdAt: now,
                                                   updatedAt: now, isConsumed: false, isDeleted: false))
        changed()
        return uid
    }

    /// 保存草稿。只有空白时不保存，也不清掉。
    @discardableResult
    func saveDraft() -> Bool {
        guard create(draft) != nil else { return false }
        draft = ""
        return true
    }

    /// 编辑窗口打开后如果另一端也改过正文，留给用户决定是否另存，不覆盖任一版本。
    @discardableResult
    func update(_ id: String, text: String, expectedText: String? = nil) -> Bool {
        writes.perform { [self] in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            if let expectedText, trimmed == expectedText.trimmingCharacters(in: .whitespacesAndNewlines) {
                refresh()
                return true
            }
            guard let item = database.captures.find(uid: id), !item.isDeleted, !item.isConsumed,
                  expectedText == nil || item.text == expectedText || item.text == trimmed else { refresh(); return false }
            if item.text == trimmed { refresh(); return true }
            database.captures.update(item: item.doCopy(uid: item.uid, text: trimmed, source: item.source, createdAt: item.createdAt,
                                                       updatedAt: CoreClock.now(), isConsumed: item.isConsumed, isDeleted: item.isDeleted))
            changed()
            return true
        }
    }

    @discardableResult
    func delete(_ ids: [String], expected: [String: String]? = nil) -> Bool {
        writes.perform { [self] in
            let now = CoreClock.now()
            var allMatched = true
            for id in Set(ids) {
                guard let item = database.captures.find(uid: id), !item.isDeleted, !item.isConsumed else { continue }
                if let expected, expected[id] != item.text { allMatched = false; continue }
                database.captures.delete(uid: id, updatedAt: now)
            }
            changed()
            return allMatched
        }
    }

    /// 整理成任务或习惯后标记为已整理，从列表中移除（与 Core `markConsumed` 相同）。
    @discardableResult
    func markConsumed(_ id: String, expectedText: String? = nil) -> Bool {
        writes.perform { [self] in
            guard let item = database.captures.find(uid: id), !item.isDeleted, !item.isConsumed else { refresh(); return true }
            guard expectedText == nil || item.text == expectedText else { refresh(); return false }
            database.captures.update(item: item.doCopy(uid: item.uid, text: item.text, source: item.source, createdAt: item.createdAt,
                                                       updatedAt: CoreClock.now(), isConsumed: true, isDeleted: item.isDeleted))
            changed()
            return true
        }
    }

    /// 一起整理的几条灵感：都标记为已整理。期间改过正文的保留在列表里，并返回 false。
    @discardableResult
    func markConsumed(_ ideas: [Idea]) -> Bool {
        writes.perform { [self] in ideas.map { markConsumed($0.id, expectedText: $0.text) }.allSatisfy { $0 } }
    }

    /// 仅在用户打开历史列表时读取。已整理不等于转化失败，不自动还原或重新创建任务。
    func organizedIdeas() -> [Idea] {
        database.captures.list().filter { $0.isConsumed && !$0.isDeleted }
            .map { Idea(id: $0.uid, text: $0.text, createdAt: CoreDates.parseLocal($0.createdAt),
                        updatedAt: CoreDates.parseLocal($0.updatedAt)) }
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
    }

    /// 保留来源、原始时间和标识。拒绝覆盖另一窗口已经处理或改动的版本。
    @discardableResult
    func restore(_ idea: Idea) -> Bool {
        writes.perform { [self] in
            guard let item = database.captures.find(uid: idea.id), item.isConsumed, !item.isDeleted,
                  item.text == idea.text, CoreDates.parseLocal(item.updatedAt) == idea.updatedAt else {
                refresh()
                return false
            }
            database.captures.update(item: item.doCopy(uid: item.uid, text: item.text, source: item.source,
                                                       createdAt: item.createdAt, updatedAt: CoreClock.now(),
                                                       isConsumed: false, isDeleted: false))
            changed()
            return true
        }
    }

    /// 取回选中灵感的最新内容，按创建时间排列，忽略已删除和已整理的。列表可能早于其他窗口或同步写入。
    func latest(_ ids: Set<String>) -> [Idea] {
        refresh()
        return items.filter { ids.contains($0.id) }.sorted { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
    }

    /// 合并后的文字。只有一条时就是它的原文。
    static func mergedText(_ ideas: [Idea]) -> String {
        ideas.count == 1 ? ideas[0].text
            : ideas.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: mergeSeparator)
    }

    /// 合并选中的灵感，返回新灵感的 ID 和文字。只选一条时不合并，直接返回它。
    func merge(_ ids: Set<String>) -> (id: String, text: String)? {
        writes.perform { [self] in
            let selected = latest(ids)
            guard let first = selected.first else { return nil }
            if selected.count == 1 { return (first.id, first.text) }
            let text = Self.mergedText(selected)
            guard let uid = create(text) else { return nil }
            delete(selected.map(\.id), expected: Dictionary(uniqueKeysWithValues: selected.map { ($0.id, $0.text) }))
            return (uid, text)
        }
    }

    /// 把灵感拆成标题（第一行，最多 60 个字）和备注（其余部分），用于预填编辑器。
    static func titleAndNote(_ text: String) -> (title: String, note: String) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let firstIndex = lines.firstIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty && $0 != "---" } ?? 0
        let first = lines.isEmpty ? "" : lines[firstIndex].trimmingCharacters(in: .whitespaces)
        let title = first.count > 60 ? String(first.prefix(60)) : first
        var rest = lines
        if !rest.isEmpty { rest.remove(at: firstIndex) }
        var note = rest.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if first.count > 60 { note = (String(first.dropFirst(60)) + (note.isEmpty ? "" : "\n" + note)) }
        return (title, note)
    }

    private func changed() {
        writes.afterWrite { [self] in
            refresh()
            didChange()
        }
    }
}
