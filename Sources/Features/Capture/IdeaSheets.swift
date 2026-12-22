import SwiftUI

/// 灵感的编辑、整理与删除确认，灵感页和搜索页共用。整理后保存成功，灵感才移到「已整理」。
struct IdeaSheets: ViewModifier {
    struct Request {
        var editing: CaptureStore.Idea?
        var organizing: IdeaOrganizer?
        var deleting: [CaptureStore.Idea] = []
    }

    @Binding var request: Request
    let store: CaptureStore
    let taskCommands: TaskCommands
    let categoryCommands: CategoryCommands
    let habitCommands: HabitCommands
    let categories: [String: CategoryItem]
    /// 没有 Lifi 的构建为 nil，不能用 AI 整理。
    let lifi: LifiAssistantStore?
    let openAISettings: () -> Void
    /// 整理保存成功或删除之后（灵感页退出多选）。
    var onChanged: () -> Void = {}
    @State private var preservedNewerIdea = false

    func body(content: Content) -> some View {
        content
            .sheet(item: $request.editing) { idea in
                CaptureEditSheet(idea: idea) { text in
                    guard store.update(idea.id, text: text, expectedText: idea.text) else { return false }
                    request.editing = nil
                    return true
                } onSaveCopy: { text in
                    if store.create(text) != nil { request.editing = nil }
                } onDelete: {
                    request.editing = nil
                    request.deleting = [idea]
                } onCancel: {
                    request.editing = nil
                }
                .deadlinerTheme()
            }
            .sheet(item: $request.organizing) { organizer in
                IdeaOrganizeSheet(organizer: organizer, store: store, taskCommands: taskCommands, categoryCommands: categoryCommands,
                                  habitCommands: habitCommands, categories: categories.values.sorted { $0.sortOrder < $1.sortOrder },
                                  extract: Self.extract(lifi), openAISettings: {
                                      request.organizing = nil
                                      openAISettings()
                                  }, onSaved: {
                                      if !store.markConsumed(organizer.ideas) { preservedNewerIdea = true }
                                      onChanged()
                                  }, onClose: { request.organizing = nil })
                    .deadlinerTheme()
            }
            .confirmationDialog(request.deleting.count > 1 ? "删除选中的 \(request.deleting.count) 条灵感？" : "删除这条灵感？",
                                isPresented: Binding(get: { !request.deleting.isEmpty }, set: { if !$0 { request.deleting = [] } }),
                                presenting: request.deleting) { ideas in
                Button("删除", role: .destructive) {
                    let expected = Dictionary(uniqueKeysWithValues: ideas.map { ($0.id, $0.text) })
                    if !store.delete(ideas.map(\.id), expected: expected) { preservedNewerIdea = true }
                    onChanged()
                }
            } message: { _ in
                Text("此操作不可撤销。启用同步后，删除也会同步到其他设备。")
            }
            .alert("灵感已更新", isPresented: $preservedNewerIdea) {
                Button("好") {}
            } message: {
                Text("其他窗口或设备更新了这条灵感，新内容已保留在未整理列表中。")
            }
    }

    /// 打开整理弹窗；`usesAI` 时先让 AI 识别。
    @MainActor
    static func organizer(_ ids: Set<String>, _ target: IdeaOrganizer.Target, usesAI: Bool, store: CaptureStore,
                          lifi: LifiAssistantStore?) -> IdeaOrganizer? {
        let organizer = IdeaOrganizer(ideas: store.latest(ids), target: target)
        if usesAI, let extract = extract(lifi) { organizer?.recognize(in: store, using: extract) }
        return organizer
    }

    @MainActor
    private static func extract(_ lifi: LifiAssistantStore?) -> IdeaOrganizer.Extract? {
        guard let lifi else { return nil }
        return { text, kind in try await lifi.extractQuickAdd(text, kind: kind) }
    }
}
