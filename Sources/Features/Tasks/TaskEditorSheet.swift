import SwiftUI
import Shared

/// 任务编辑器：系统弹窗 + 分组表单，取消 / 保存在系统按钮位置；分类选择保留 Deadliner 的彩色标签。
struct TaskEditorSheet: View {
    let commands: TaskCommands
    let categoryCommands: CategoryCommands
    var onClose: () -> Void
    /// 保存成功后调用（例如把灵感标记为已整理）。
    var onSaved: (() -> Void)?
    /// 保存成功后传入任务 ID（任务页据此只让这张卡片播放进度动画）。
    var onSavedTask: ((String) -> Void)?
    /// 「保存并添加到日历」成功后传入日历名称。
    var onAddedToCalendar: ((String) -> Void)?
    /// 表单由 AI 从灵感填好时，顶部的说明和原文。
    var aiNotice: AIFilledNotice?

    @State private var draft: TaskDraft
    @State private var categories: [CategoryItem] = []
    @State private var newSubtask = ""
    @State private var errorMessage: String?
    /// 已经保存或删除；连按两次回车时不再保存一份。
    @State private var finished = false
    @State private var confirmDelete = false
    @State private var managingCategories = false
    @State private var creatingCategory = false
    /// 已保存、正在确认加入系统日历的任务。
    @State private var addingToCalendar: TaskListStore.EditorRequest?
    @Environment(\.focusTimer) private var focusTimer

    init(commands: TaskCommands, categoryCommands: CategoryCommands, draft: TaskDraft, onSaved: (() -> Void)? = nil,
         onSavedTask: ((String) -> Void)? = nil, onAddedToCalendar: ((String) -> Void)? = nil, onClose: @escaping () -> Void) {
        self.onSaved = onSaved
        self.onSavedTask = onSavedTask
        self.onAddedToCalendar = onAddedToCalendar
        self.commands = commands
        self.categoryCommands = categoryCommands
        self.onClose = onClose
        _draft = State(initialValue: draft)
    }

    private var isEditing: Bool { draft.id != nil }
    private var canSave: Bool { draft.isValid && !draft.hasInvalidDates && !isLocked }

    /// 这个任务正在专注计时：已经开始做了，结束专注之前不能编辑（只保留「专注」区）。
    private var isLocked: Bool {
        guard let id = draft.id, let running = focusTimer?.running else { return false }
        return !running.isHabit && running.targetId == id
    }

    var body: some View {
        NavigationStack {
            Form {
                if let aiNotice { Section { aiNotice } }
                if isLocked {
                    Section {
                        Label("正在专注这个任务，结束专注后才能编辑", systemImage: "lock.fill")
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    TextField("任务名称", text: $draft.title, prompt: Text("任务名称"))
                        .labelsHidden()
                        .multilineTextAlignment(.leading)
                        .font(.title3.weight(.semibold))
                    TextField("备注（可选）", text: $draft.note, prompt: Text("备注"), axis: .vertical)
                        .labelsHidden()
                        .multilineTextAlignment(.leading)
                        .lineLimit(3...6)
                }
                .disabled(isLocked)

                Section("时间") {
                    OptionalDateRow(title: String(localized: "开始时间"), date: $draft.startAt, defaultValue: Self.defaultStart)
                    OptionalDateRow(title: String(localized: "截止时间"), date: $draft.dueAt, defaultValue: Self.defaultDue)
                    if draft.hasInvalidDates {
                        Text("截止时间不能早于开始时间").font(.callout).foregroundStyle(.red)
                    }
                    Toggle("标星", isOn: $draft.isStarred)
                    if draft.dueAt != nil {
                        Button("保存并添加到日历…", systemImage: "calendar.badge.plus", action: saveForCalendar)
                            .buttonStyle(.link)
                            .disabled(!canSave)
                    }
                }
                .disabled(isLocked)

                if let id = draft.id, draft.isActive {
                    FocusStartSection(targetId: id, isHabit: false)
                }

                Section {
                    FlowLayout(spacing: 8) {
                        CategoryChoiceChip(title: String(localized: "无分类"), selected: draft.categoryId == nil) { draft.categoryId = nil }
                        ForEach(categories) { category in
                            CategoryChoiceChip(title: category.name, icon: CategoryIcons.symbol(for: category.iconKey),
                                               color: Color(hexString: category.colorHex), selected: draft.categoryId == category.id) {
                                draft.categoryId = category.id
                            }
                        }
                        // 直接新建一个分类，保存后选中它。
                        CategoryChoiceChip(title: String(localized: "新建"), icon: "plus", selected: false) { creatingCategory = true }
                    }
                    .padding(.vertical, 4)
                } header: {
                    HStack {
                        Text("分类")
                        Spacer()
                        Button("管理分类…") { managingCategories = true }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
                .disabled(isLocked)

                Section("子任务") {
                    ForEach(Array(draft.subtasks.enumerated()), id: \.element.id) { index, _ in
                        SubtaskRow(
                            subtask: $draft.subtasks[index],
                            canMoveUp: index > 0,
                            canMoveDown: index < draft.subtasks.count - 1,
                            moveUp: { draft.subtasks.swapAt(index, index - 1) },
                            moveDown: { draft.subtasks.swapAt(index, index + 1) },
                            remove: { draft.subtasks.remove(at: index) }
                        )
                    }
                    TextField("添加子任务", text: $newSubtask, prompt: Text("添加子任务，回车确认"))
                        .labelsHidden()
                        .multilineTextAlignment(.leading)
                        .onSubmit(addSubtask)
                }
                .disabled(isLocked)

                if isEditing {
                    Section {
                        Button("删除任务", role: .destructive) { confirmDelete = true }
                            .disabled(isLocked)
                    }
                }

                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(.red) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isEditing ? "编辑任务" : "新建任务")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onClose)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        addSubtask()
                        perform { try saveDraft(draft) }
                    }
                    .disabled(!canSave)
                }
            }
        }
        .frame(width: 520, height: 640)
        .onAppear { categories = categoryCommands.list() }
        .sheet(isPresented: $creatingCategory) {
            NewCategorySheet(commands: categoryCommands, onCreated: { id in
                categories = categoryCommands.list()
                draft.categoryId = id
                creatingCategory = false
            }, onCancel: { creatingCategory = false })
        }
        .sheet(isPresented: $managingCategories, onDismiss: { categories = categoryCommands.list() }) {
            CategoryManagerSheet(commands: categoryCommands) { managingCategories = false }
                .deadlinerTheme()
        }
        // 任务这时已经保存，添加或取消后都关闭编辑窗口。
        .sheet(item: $addingToCalendar) { request in
            CalendarEventSheet(draft: request.draft, taskSaved: true) { calendar in
                addingToCalendar = nil
                if let calendar { onAddedToCalendar?(calendar) }
                onClose()
            }
            .deadlinerTheme()
        }
        .confirmationDialog("确定要删除这个任务吗？", isPresented: $confirmDelete) {
            Button("删除", role: .destructive) { perform { try commands.delete(draft.id!) } }
        } message: {
            Text("启用同步后，删除也会同步到手机。")
        }
    }

    static func defaultStart() -> Date {
        Calendar.current.date(bySetting: .minute, value: 0, of: Date()) ?? Date()
    }

    static func defaultDue() -> Date {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date())!
        return calendar.date(bySettingHour: 23, minute: 59, second: 0, of: tomorrow) ?? tomorrow
    }

    @discardableResult
    func saveDraft(_ value: TaskDraft) throws -> String {
        // 整理灵感时没有进度动画回调。Swift 会跳过 nil 可选调用的实参，保存必须单独执行。
        let id = try commands.save(value)
        onSavedTask?(id)
        onSaved?()
        return id
    }

    private func saveForCalendar() {
        guard !finished else { return }
        addSubtask()
        do {
            let id = try saveDraft(draft)
            finished = true
            if let saved = commands.draft(for: id) { addingToCalendar = .init(draft: saved) } else { onClose() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func addSubtask() {
        let content = newSubtask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        draft.subtasks.append(.init(id: PlatformIdentity.shared.doNewId(), content: content, isCompleted: false))
        newSubtask = ""
    }

    private func perform(_ body: () throws -> Void) {
        guard !finished else { return }
        do {
            try body()
            finished = true
            onClose()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 可选日期：一行标题加 Deadliner 日期选择，面板里可选「不设时间」。
struct OptionalDateRow: View {
    let title: String
    @Binding var date: Date?
    var components: DeadlinerDatePickerMode = .dateAndTime
    var defaultValue: () -> Date

    var body: some View {
        LabeledContent(title) {
            DeadlinerDatePicker(selection: $date, components: components, defaultValue: defaultValue)
        }
    }
}

/// 子任务行：勾选、内容、上移 / 下移 / 删除。
private struct SubtaskRow: View {
    @Binding var subtask: TaskDraft.Subtask
    let canMoveUp: Bool
    let canMoveDown: Bool
    var moveUp: () -> Void
    var moveDown: () -> Void
    var remove: () -> Void
    @Environment(\.palette) private var t

    var body: some View {
        HStack(spacing: 8) {
            Button { subtask.isCompleted.toggle() } label: {
                Image(systemName: subtask.isCompleted ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(subtask.isCompleted ? t.completedCheck : .secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(subtask.isCompleted ? "标记未完成" : "标记完成")
            TextField("子任务", text: $subtask.content)
                .labelsHidden()
                .multilineTextAlignment(.leading)
                .textFieldStyle(.plain)
                .strikethrough(subtask.isCompleted)
            Button(action: moveUp) { Image(systemName: "chevron.up") }
                .disabled(!canMoveUp).help("上移")
            Button(action: moveDown) { Image(systemName: "chevron.down") }
                .disabled(!canMoveDown).help("下移")
            Button(action: remove) { Image(systemName: "xmark") }
                .help("删除子任务")
        }
        .buttonStyle(.borderless)
    }
}

/// 分类选择标签：彩色胶囊，选中时填充分类色。
struct CategoryChoiceChip: View {
    let title: String
    var icon: String?
    var color: Color?
    let selected: Bool
    var action: () -> Void
    @Environment(\.palette) private var t

    var body: some View {
        let tint = color ?? t.onSurfaceVariant
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).font(.caption.weight(.semibold)) }
                Text(title).lineLimit(1)
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(selected ? Color.white : tint)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(selected ? tint : tint.opacity(t.isDark ? 0.22 : 0.12), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
