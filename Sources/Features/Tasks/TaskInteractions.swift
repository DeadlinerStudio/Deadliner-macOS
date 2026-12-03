import SwiftUI

/// 任务卡片的操作，以及它们打开的编辑、详情、删除确认和出错提示。任务页与「今天」页共用。
/// 状态放在 `TaskListStore` 上（与 `editor`、`detail` 一样）；两个页面不会同时显示。
extension TaskListStore {
    /// 卡片上的操作。`select` 只有任务页的多选使用。
    func cardActions(for task: TaskItem, commands: TaskCommands, tapOpensDetail: Bool,
                     select: (() -> Void)? = nil) -> TaskCard.Actions {
        TaskCard.Actions(
            toggleComplete: { self.perform { try commands.toggleComplete(task.id) } },
            open: { if let draft = commands.draft(for: task.id) { self.editor = .init(draft: draft) } },
            toggleStar: { self.perform { try commands.setStarred(task.id, !task.isStarred) } },
            toggleGiveUp: { self.perform { try commands.toggleGiveUp(task.id) } },
            archive: { self.perform { try commands.archive(task.id) } },
            delete: { self.pendingDelete = task },
            postpone: { amount, hours in self.perform { try commands.postpone(task.id, amount: amount, inHours: hours) } },
            select: select ?? {},
            share: {
                self.perform {
                    try commands.copyShareLink(task.id)
                    self.show(notice: String(localized: "已复制「\(task.title)」的分享链接"))
                }
            },
            detail: { self.detail = .init(id: task.id) },
            tap: tapOpensDetail ? { self.detail = .init(id: task.id) } : nil,
            addToCalendar: { self.addToCalendar(task.id, commands: commands) }
        )
    }

    /// 保存到系统日历，结果用底部提示告知。
    func addToCalendar(_ id: String, commands: TaskCommands) {
        guard let draft = commands.draft(for: id) else { return }
        _Concurrency.Task {
            do {
                switch try await CalendarBridge.shared.save(draft) {
                case .saved(let calendar): show(notice: String(localized: "已添加到日历「\(calendar)」"))
                case .duplicate(let calendar): show(notice: String(localized: "日历「\(calendar)」中已有这个事件"))
                }
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    /// 底部的简短提示，几秒后消失。
    func show(notice text: String) {
        withAnimation { notice = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            if self?.notice == text { withAnimation { self?.notice = nil } }
        }
    }

    /// 执行一个写入；失败时弹出「操作失败」。
    func perform(_ body: () throws -> Void) {
        do { try body() } catch { actionError = error.localizedDescription }
    }
}

/// 任务的编辑器、详情、删除确认与出错提示。
struct TaskSheets: ViewModifier {
    @Bindable var store: TaskListStore
    let commands: TaskCommands
    let categoryCommands: CategoryCommands
    /// 从详情点「编辑」：详情关闭后再打开编辑窗口（两个弹窗不能同时出现）。
    @State private var editAfterDetail: String?

    func body(content: Content) -> some View {
        content
            .sheet(item: $store.editor) { request in
                TaskEditorSheet(commands: commands, categoryCommands: categoryCommands, draft: request.draft,
                                onSavedTask: { store.sweep.edited[$0, default: 0] += 1 }) {
                    store.editor = nil
                }
                .deadlinerTheme()
            }
            .sheet(item: $store.detail, onDismiss: {
                if let id = editAfterDetail, let draft = commands.draft(for: id) { store.editor = .init(draft: draft) }
                editAfterDetail = nil
            }) { request in
                TaskDetailSheet(taskId: request.id,
                                task: { id in store.tasks.first { $0.id == id } ?? commands.item(id) },
                                category: { $0.flatMap { store.categories[$0] } },
                                commands: commands,
                                onEdit: {
                                    editAfterDetail = request.id
                                    store.detail = nil
                                },
                                onAddToCalendar: { store.addToCalendar(request.id, commands: commands) },
                                onShare: {
                                    store.perform {
                                        try commands.copyShareLink(request.id)
                                        store.show(notice: String(localized: "已复制分享链接"))
                                    }
                                },
                                onClose: { store.detail = nil })
                .deadlinerTheme()
            }
            .confirmationDialog("确定要删除「\(store.pendingDelete?.title ?? "")」吗？", isPresented: Binding(
                get: { store.pendingDelete != nil }, set: { if !$0 { store.pendingDelete = nil } }
            )) {
                Button("删除", role: .destructive) {
                    if let task = store.pendingDelete { store.perform { try commands.delete(task.id) } }
                    store.pendingDelete = nil
                }
            } message: {
                Text("启用同步后，删除也会同步到手机。")
            }
            .alert("操作失败", isPresented: Binding(get: { store.actionError != nil }, set: { if !$0 { store.actionError = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(store.actionError ?? "")
            }
    }
}

extension View {
    func taskSheets(store: TaskListStore, commands: TaskCommands, categoryCommands: CategoryCommands) -> some View {
        modifier(TaskSheets(store: store, commands: commands, categoryCommands: categoryCommands))
    }
}

/// 页面底部的简短提示（例如「已复制分享链接」）。
struct NoticeCapsule: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .font(.callout)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .deadlinerGlass(in: Capsule())
            .padding(.bottom, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
