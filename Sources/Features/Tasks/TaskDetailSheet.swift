import SwiftUI
import Shared

/// 任务详情（与 iOS / 安卓相同）：查看时间进度、备注和子任务；子任务可以直接勾选、添加、修改和删除，
/// 延期、放弃、归档、分享、删除在「更多操作」菜单里。修改标题、时间、分类等仍在编辑窗口中进行。
/// 正在专注计时的任务只能查看；完成、放弃、归档、删除会先问要不要结束专注。
struct TaskDetailSheet: View {
    let taskId: String
    /// 从任务页取最新的任务（完成、同步后自动更新）。
    let task: (String) -> TaskItem?
    let category: (String?) -> CategoryItem?
    let commands: TaskCommands
    var onEdit: () -> Void
    var onShare: () -> Void
    var onShareAndroid: (() -> Void)? = nil
    @State private var confirmAndroidShare = false
    /// 「更多操作」菜单里的操作，与卡片右键菜单相同。
    var actions: ((TaskItem) -> TaskCard.Actions)? = nil
    var onClose: () -> Void

    @State private var draft: TaskDraft?
    @State private var newSubtask = ""
    @State private var editingSubtask: SubtaskEdit?
    @State var showsCompletedSubtasks = false
    @State private var errorMessage: String?
    @State private var focusRoute: FocusRoute?
    @AppStorage(TaskDisplaySettings.forwardProgressKey) private var forwardProgress = false
    @AppStorage(TaskDisplaySettings.detailedRemainingKey) private var detailedRemaining = true
    @Environment(\.focusTimer) private var focusTimer
    @Environment(\.palette) private var t

    private var isLocked: Bool {
        guard let running = focusTimer?.running else { return false }
        return !running.isHabit && running.targetId == taskId
    }

    var body: some View {
        NavigationStack {
            Group {
                if let item = task(taskId), let draft {
                    content(item, draft: draft)
                } else {
                    ContentUnavailableView("任务已不存在", systemImage: "questionmark.circle",
                                           description: Text("可能已在其他设备上删除。"))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("任务详情")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭", action: close) }
                // 弹窗里有确认按钮时，macOS 不显示 .primaryAction 的按钮；默认位置在底部左侧。
                if let item = task(taskId) {
                    ToolbarItem {
                        Button(item.isStarred ? "取消标星" : "标星", systemImage: item.isStarred ? "star.fill" : "star") {
                            run { try commands.setStarred(taskId, !item.isStarred) }
                        }
                        .labelStyle(.iconOnly)
                        .help(item.isStarred ? "取消标星" : "标星（置顶到列表前面）")
                        .disabled(isLocked)
                    }
                    ToolbarItem {
                        let actions = actions.map { savingBeforeArchive($0(item)) }
                        Menu {
                            if let actions { TaskStateMenu(task: item, actions: actions) }
                            Button("复制分享链接", systemImage: "link", action: onShare)
                            if onShareAndroid != nil {
                                Button("复制 Android v6 链接…", systemImage: "link.badge.plus") { confirmAndroidShare = true }
                                    .disabled(item.dueAt == nil)
                            }
                            if let actions {
                                Button("添加到日历…", systemImage: "calendar.badge.plus") { actions.addToCalendar?() }
                                    .disabled(item.dueAt == nil)
                                Divider()
                                Button("删除", systemImage: "trash", role: .destructive, action: actions.delete)
                            }
                        } label: {
                            Label("更多操作", systemImage: "ellipsis.circle")
                        }
                        .labelStyle(.iconOnly)
                        .help("延期、放弃、归档、分享或删除")
                    }
                    ToolbarItem { stateButton(item) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("编辑") { leave(onEdit) }.disabled(isLocked)
                    }
                }
            }
        }
        .frame(width: 480, height: 600)
        .onAppear(perform: reload)
        // 按 Esc 或点了另一条提醒时，详情不经过「关闭」，也要保存正在输入的子任务。
        .onDisappear { commitSubtask(); addSubtask() }
        .confirmAndroidLink($confirmAndroidShare) { onShareAndroid?() }
        .onChange(of: task(taskId)?.updatedAt) { reload() }
        .alert("操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .focusSheets($focusRoute)
    }

    /// 完成任务，或者撤销现在的状态（完成、放弃、归档）。
    private func stateButton(_ item: TaskItem) -> some View {
        let title: LocalizedStringKey = item.isArchived ? "取消归档" : item.isAbandoned ? "取消放弃" : item.isCompleted ? "取消完成" : "标记完成"
        return Button(title, systemImage: item.state == .active ? "checkmark" : "arrow.uturn.backward") {
            run {
                if item.isArchived { try commands.unarchive(taskId) }
                else if item.isAbandoned { try commands.toggleGiveUp(taskId) }
                else { try commands.toggleComplete(taskId) }
            }
        }
        .help(title)
    }

    @ViewBuilder
    private func content(_ item: TaskItem, draft: TaskDraft) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            let status = TaskStatus.indicator(item, now: now)
            Form {
                if isLocked {
                    Section {
                        Label("正在专注这个任务，结束专注后才能修改", systemImage: "lock.fill").foregroundStyle(.secondary)
                    }
                }
                Section {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if item.isStarred { Image(systemName: "star.fill").foregroundStyle(status.solid(t)) }
                        Text(item.title)
                            .font(.title3.weight(.bold))
                            .textSelection(.enabled)
                        Spacer(minLength: 8)
                        if let category = category(item.categoryId) { CategoryChip(category: category) }
                    }
                    HStack(spacing: 6) {
                        Circle().fill(status.solid(t)).frame(width: 8, height: 8)
                        Text(status.title)
                        let remaining = TaskStatus.remainingText(item, now: now, detailed: detailedRemaining)
                        if !remaining.isEmpty, remaining != status.title { Text("· \(remaining)").foregroundStyle(.secondary) }
                    }
                    .font(.callout)
                }
                Section("时间") {
                    LabeledContent("开始", value: item.startAt.map(Self.format) ?? String(localized: "未设置"))
                    LabeledContent("截止", value: item.dueAt.map(Self.format) ?? String(localized: "未设置"))
                    if let done = item.completedAt, item.isCompleted {
                        LabeledContent("完成于", value: Self.format(done))
                    }
                    if item.state == .active, item.dueAt != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            let progress = TaskStatus.displayedProgress(item, now: now, forward: forwardProgress)
                            ProgressView(value: min(max(progress, 0), 1))
                                .tint(status.solid(t))
                            Text(forwardProgress ? "已过去 \(Int((progress * 100).rounded()))% 的时间" : "还剩 \(Int((progress * 100).rounded()))% 的时间")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
                Section("备注") {
                    if item.note.isEmpty {
                        Text("无备注").foregroundStyle(.secondary)
                    } else {
                        Text(item.note).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                TaskSubtasksSection(subtasks: draft.subtasks, isLocked: isLocked, editing: $editingSubtask,
                                    newSubtask: $newSubtask, showsCompleted: $showsCompletedSubtasks,
                                    onToggle: { subtask in
                                        change { try commands.updateSubtask(subtask.id, of: taskId) { $0.isCompleted = !subtask.isCompleted } }
                                    },
                                    onCommit: { commitSubtask() }, onAdd: { addSubtask() },
                                    onDelete: { subtask in change { try commands.removeSubtask(subtask.id, of: taskId) } })
                if item.state == .active {
                    // 开始后任务就不能修改了，所以先保存还没回车确认的子任务；然后关闭详情，只留下计时窗。
                    FocusStartSection(targetId: item.id, isHabit: false, route: $focusRoute) { start in
                        leave {
                            start()
                            onClose()
                        }
                    }
                } else {
                    // 不能再开始专注，但以前的记录仍然可以查看和更正。
                    Section("专注") { FocusTargetRows(target: .init(id: item.id, isHabit: false), route: $focusRoute) }
                }
            }
            .formStyle(.grouped)
        }
    }

    static func format(_ date: Date) -> String {
        date.formatted(.dateTime.year().month().day().weekday(.abbreviated).hour().minute())
    }

    private func reload() { draft = commands.draft(for: taskId) }

    /// 保存正在改的子任务；清空文字等于没改（删除用旁边的按钮）。
    /// 与开始编辑时的文字比较：没动过的旧文字不能盖掉其他设备这期间的修改。
    @discardableResult
    private func commitSubtask() -> Bool {
        guard let edited = editingSubtask else { return true }
        editingSubtask = nil
        let content = edited.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, content != edited.original else { return true }
        return change { try commands.updateSubtask(edited.id, of: taskId) { $0.content = content } }
    }

    @discardableResult
    private func addSubtask() -> Bool {
        let content = newSubtask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return true }
        newSubtask = ""
        return change { try commands.addSubtask(content, to: taskId) }
    }

    /// 离开详情前保存还没回车确认的子任务；保存失败时留在详情里看原因。任务已经不存在时没有东西可保存。
    private func leave(_ action: () -> Void) {
        if task(taskId) == nil || commitSubtask() && addSubtask() { action() }
    }

    /// 归档后详情会关闭，先保存还没回车确认的子任务。
    private func savingBeforeArchive(_ actions: TaskCard.Actions) -> TaskCard.Actions {
        var actions = actions
        let archive = actions.archive
        actions.archive = { leave(archive) }
        return actions
    }

    private func close() {
        // 正在改子任务时，Esc 只取消这次修改。
        if editingSubtask != nil, NSApp.currentEvent?.type == .keyDown { editingSubtask = nil } else { leave(onClose) }
    }

    /// 修改子任务并重新读取；成功返回 true。
    @discardableResult
    private func change(_ body: () throws -> Void) -> Bool {
        defer { reload() }
        return run(body)
    }

    @discardableResult
    private func run(_ body: () throws -> Void) -> Bool {
        do { try body() } catch {
            errorMessage = error.localizedDescription
            return false
        }
        return true
    }
}
