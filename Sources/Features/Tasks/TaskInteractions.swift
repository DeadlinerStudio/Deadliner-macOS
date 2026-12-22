import SwiftUI

/// 任务卡片的操作，以及它们打开的编辑、详情、删除确认和出错提示。任务页与「今天」页共用。
/// 状态放在 `TaskListStore` 上（与 `editor`、`detail` 一样）；两个页面不会同时显示。
extension TaskListStore {
    /// 卡片、任务详情「更多操作」菜单的操作。`select` 只有任务页的多选使用。
    func cardActions(for task: TaskItem, commands: TaskCommands, tapOpensDetail: Bool,
                     select: (() -> Void)? = nil) -> TaskCard.Actions {
        TaskCard.Actions(
            toggleComplete: { self.perform { try commands.toggleComplete(task.id) } },
            open: { if let draft = commands.draft(for: task.id) { self.editor = .init(draft: draft) } },
            toggleStar: { self.perform { try commands.setStarred(task.id, !task.isStarred) } },
            toggleGiveUp: { self.perform { try commands.toggleGiveUp(task.id) } },
            archive: {
                self.perform { try commands.archive(task.id) }
                self.closeDetail(of: task.id, commands: commands)
            },
            unarchive: { self.perform { try commands.unarchive(task.id) } },
            delete: { self.pendingDelete = task },
            postpone: { amount, hours in
                self.perform { self.show(postponedTo: try commands.postpone(task.id, amount: amount, inHours: hours)) }
            },
            postponeCustom: { self.postponing = .init(id: task.id) },
            select: select,
            share: { self.copyLink(task.id, commands: commands, format: .full, title: task.title) },
            shareAndroid: { self.copyLink(task.id, commands: commands, format: .android, title: task.title) },
            detail: { self.detail = .init(id: task.id) },
            tap: tapOpensDetail ? { self.detail = .init(id: task.id) } : nil,
            addToCalendar: { if let draft = commands.draft(for: task.id) { self.addingToCalendar = .init(draft: draft) } }
        )
    }

    /// 归档或删除后关闭这个任务的详情。等待确认「正在专注计时」时还没有执行，先不关。
    func closeDetail(of id: String, commands: TaskCommands) {
        if detail?.id == id, commands.item(id)?.isArchived ?? true { detail = nil }
    }

    func show(postponedTo due: Date?) {
        if let due { show(notice: String(localized: "已延期到 \(TaskDetailSheet.format(due))")) }
    }

    func show(addedToCalendar calendar: String) {
        show(notice: String(localized: "已添加到日历「\(calendar)」"))
    }

    func copyLink(_ uid: String, commands: TaskCommands, format: TaskShareLink.Format, title: String? = nil,
                  pasteboard: NSPasteboard = .general) {
        shareWork?.cancel()
        let previous = pasteboard.changeCount
        shareWork = _Concurrency.Task { [weak self] in
            do {
                let link = try await commands.shareLink(uid, format: format)
                guard let self, !_Concurrency.Task.isCancelled else { return }
                guard previous == pasteboard.changeCount, TaskShareLink.copy(link, to: pasteboard) else {
                    actionError = String(localized: "剪贴板已更改或不可用，请重新复制。")
                    return
                }
                TaskShareLink.lastCopied = link
                show(notice: title.map { String(localized: "已复制「\($0)」的分享链接") } ?? String(localized: "已复制分享链接"))
            } catch {
                if !_Concurrency.Task.isCancelled { self?.actionError = error.localizedDescription }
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

/// 任务的编辑器、详情，以及从卡片直接打开的小弹窗。
struct TaskSheets: ViewModifier {
    @Bindable var store: TaskListStore
    let commands: TaskCommands
    let categoryCommands: CategoryCommands
    /// 上面盖着「分类详情」时，任务页自己的这一份停用，由分类详情里的那一份弹出。
    var active = true
    /// 从详情点「编辑」：详情关闭后再打开编辑窗口（两个弹窗不能同时出现）。
    @State private var editAfterDetail: String?

    func body(content: Content) -> some View {
        content
            .sheet(item: active ? $store.editor : .constant(nil)) { request in
                TaskEditorSheet(commands: commands, categoryCommands: categoryCommands, draft: request.draft,
                                onSavedTask: { store.sweep.edited[$0, default: 0] += 1 },
                                onAddedToCalendar: store.show(addedToCalendar:)) {
                    store.editor = nil
                }
                .deadlinerTheme()
            }
            .sheet(item: active ? $store.detail : .constant(nil), onDismiss: {
                if let id = editAfterDetail, let draft = commands.draft(for: id) { store.editor = .init(draft: draft) }
                editAfterDetail = nil
            }) { request in
                TaskDetailSheet(taskId: request.id,
                                task: { id in
                                    _ = store.revision // 已归档的任务不在列表里，靠它更新
                                    return store.tasks.first { $0.id == id } ?? commands.item(id)
                                },
                                category: { $0.flatMap { store.categories[$0] } },
                                commands: commands,
                                onEdit: {
                                    editAfterDetail = request.id
                                    store.detail = nil
                                },
                                onShare: { store.copyLink(request.id, commands: commands, format: .full) },
                                onShareAndroid: { store.copyLink(request.id, commands: commands, format: .android) },
                                actions: { store.cardActions(for: $0, commands: commands, tapOpensDetail: true) },
                                onClose: { store.detail = nil })
                .overlay(alignment: .bottom) { if let notice = store.notice { NoticeCapsule(text: notice) } }
                .modifier(TaskPrompts(store: store, commands: commands, active: true))
                .modifier(TimerConflictDialog(active: true))
                .deadlinerTheme()
            }
            .modifier(TaskPrompts(store: store, commands: commands, active: active && store.detail == nil))
    }
}

/// 卡片操作直接引出的小弹窗：延期、添加到日历、删除确认和出错提示。
/// 页面和任务详情各挂一份：弹窗打开时，挂在它下面的窗口上的确认框弹不出来，所以只有最上面的那一份生效。
private struct TaskPrompts: ViewModifier {
    @Bindable var store: TaskListStore
    let commands: TaskCommands
    let active: Bool

    func body(content: Content) -> some View {
        content
            .sheet(item: active ? $store.postponing : .constant(nil)) { request in
                PostponeSheet(taskId: request.id, commands: commands) { due in
                    store.postponing = nil
                    store.show(postponedTo: due)
                }
                .deadlinerTheme()
            }
            .sheet(item: active ? $store.addingToCalendar : .constant(nil)) { request in
                CalendarEventSheet(draft: request.draft) { calendar in
                    store.addingToCalendar = nil
                    if let calendar { store.show(addedToCalendar: calendar) }
                }
                .deadlinerTheme()
            }
            .confirmationDialog("确定要删除「\(store.pendingDelete?.title ?? "")」吗？", isPresented: Binding(
                get: { active && store.pendingDelete != nil }, set: { if !$0 { store.pendingDelete = nil } }
            )) {
                Button("删除", role: .destructive) {
                    if let task = store.pendingDelete {
                        // 确认期间归档的任务可能已在另一端取消归档，这时不删。
                        store.perform { try task.isArchived ? commands.deleteArchived(task.id) : commands.delete(task.id) }
                        store.closeDetail(of: task.id, commands: commands)
                    }
                    store.pendingDelete = nil
                }
            } message: {
                Text("启用同步后，删除也会同步到手机。")
            }
            .alert("操作失败", isPresented: Binding(get: { active && store.actionError != nil }, set: { if !$0 { store.actionError = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(store.actionError ?? "")
            }
    }
}

extension View {
    func taskSheets(store: TaskListStore, commands: TaskCommands, categoryCommands: CategoryCommands, active: Bool = true) -> some View {
        modifier(TaskSheets(store: store, commands: commands, categoryCommands: categoryCommands, active: active))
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

extension View {
    func confirmAndroidLink(_ showing: Binding<Bool>, action: @escaping () -> Void) -> some View {
        confirmationDialog("复制 Android v6 链接？", isPresented: showing, titleVisibility: .visible) {
            Button("复制分享链接", action: action)
            Button("取消", role: .cancel) {}
        } message: {
            Text("只分享任务标题、截止时间（精确到分钟）和备注。开始时间、星标、分类和子任务不会传递。")
        }
    }
}
