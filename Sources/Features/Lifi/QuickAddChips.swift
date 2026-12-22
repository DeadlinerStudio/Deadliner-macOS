import SwiftUI

/// 快速添加的标签（与 iOS / 安卓相同）：每项一个，位置固定。点标签在弹出层里改，点叉去掉；
/// 还没有内容的显示成「+ 名称」。没有把握的用警告色标出，确认后才能直接添加。
struct QuickAddChips: View {
    @Bindable var entry: QuickAddState
    let categories: [CategoryItem]
    var reloadCategories: () -> Void
    var onNewCategory: () -> Void

    var body: some View {
        FlowLayout(spacing: 8) {
            if entry.isHabit {
                schedule
                goal
                reminder
            } else {
                start
                due
            }
            note
            category
        }
        .padding(.vertical, 2)
    }

    private var start: some View {
        QuickAddChip(name: String(localized: "开始"), icon: "calendar", value: entry.startAt.map(Self.time),
                     onRemove: entry.startAt == nil ? nil : { entry.startAt = nil }) { close in
            // 已经有截止时间时，默认的开始时间不晚于它。
            DeadlinerDatePickerPanel(selection: $entry.startAt, components: .dateAndTime, bounds: .unbounded, allowsNone: true,
                                     defaultValue: { min(TaskEditorSheet.defaultStart(), entry.dueAt ?? .distantFuture) }, close: close)
        }
    }

    private var due: some View {
        let uncertain = entry.pending.contains(.due)
        return QuickAddChip(name: String(localized: "截止"), icon: "calendar", value: entry.dueAt.map(Self.time), uncertain: uncertain,
                            onRemove: entry.dueAt == nil && !uncertain ? nil : { entry.dueAt = nil }) { close in
            DeadlinerDatePickerPanel(selection: $entry.dueAt, components: .dateAndTime, bounds: .unbounded, allowsNone: true,
                                     needsChoice: uncertain, defaultValue: TaskEditorSheet.defaultDue, close: close)
        }
    }

    private var schedule: some View {
        let uncertain = entry.pending.contains(.schedule)
        // 规则识别没有把握时已经去掉猜测的值；AI 给出的保留，标出来请用户确认。
        let known = !uncertain || entry.proposal?.source == "AI"
        return QuickAddChip(name: String(localized: "重复"), icon: "repeat", value: known ? Self.schedule(entry.habitDraft) : nil,
                            uncertain: uncertain, removeHelp: String(localized: "去掉重复，改成任务"),
                            onRemove: { entry.type = "TASK" }) { close in
            QuickAddScheduleEditor(entry: entry, close: close)
        }
    }

    private var goal: some View {
        let uncertain = entry.pending.contains(.goal)
        let known = !uncertain || entry.proposal?.source == "AI"
        let text = Self.goal(entry.habitDraft)
        return QuickAddChip(name: String(localized: "目标"), icon: "target", value: known ? text : nil, uncertain: uncertain,
                            onRemove: text == Self.goal(HabitDraft()) && !uncertain ? nil : { entry.setGoal(HabitDraft()) }) { close in
            QuickAddGoalEditor(entry: entry, close: close)
        }
    }

    private var reminder: some View {
        let uncertain = entry.pending.contains(.reminder)
        return QuickAddChip(name: String(localized: "提醒"), icon: "bell",
                            value: entry.reminder.map { DeadlinerDateMath.label($0, mode: .time) }, uncertain: uncertain,
                            onRemove: entry.reminder == nil && !uncertain ? nil : { entry.reminder = nil }) { close in
            DeadlinerDatePickerPanel(selection: $entry.reminder, components: .time, bounds: .unbounded, allowsNone: true,
                                     needsChoice: uncertain, defaultValue: { HabitDraft().reminderTime }, close: close)
        }
    }

    private var note: some View {
        let text = entry.note.split(whereSeparator: \.isNewline).joined(separator: " ")
        return QuickAddChip(name: String(localized: "备注"), icon: "note.text", value: text.isEmpty ? nil : text,
                            onRemove: text.isEmpty ? nil : { entry.note = "" }) { close in
            QuickAddEditorPanel(close: close) {
                TextField("备注", text: $entry.note, prompt: Text("备注"), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(4...10)
            }
        }
    }

    private var category: some View {
        let selected = categories.first { $0.id == entry.categoryId }
        return QuickAddChip(name: String(localized: "分类"), icon: selected.map { CategoryIcons.symbol(for: $0.iconKey) } ?? "folder",
                            value: selected?.name, color: selected.flatMap { Color(hexString: $0.colorHex) },
                            onRemove: selected == nil ? nil : { entry.categoryId = nil }) { close in
            QuickAddCategoryEditor(entry: entry, categories: categories, onNew: { close(); onNewCategory() }, close: close)
                .onAppear(perform: reloadCategories)
        }
    }

    private static func time(_ date: Date) -> String { DeadlinerDateMath.label(date, mode: .dateAndTime) }

    static func schedule(_ draft: HabitDraft) -> String {
        let text = HabitTexts.schedule(HabitItem.ScheduleKind(rawValue: draft.scheduleKind.rawValue) ?? .weeklyDays, mask: draft.weekdaysMask)
        return draft.scheduleKind == .once ? text + " " + DeadlinerDateMath.label(draft.startOn, mode: .date) : text
    }

    /// 只留下目标部分，与 Lifi 确认卡片上的说法一致。
    static func goal(_ draft: HabitDraft) -> String {
        var goal = HabitDraft()
        goal.goalWindow = draft.goalWindow
        goal.targetCount = draft.targetCount
        goal.trackingMode = draft.trackingMode
        goal.unit = draft.unit
        return LifiAssistantView.habitSummary(goal)
    }
}

/// 一个标签：点文字打开弹出层，右侧的叉单独可点（与手机相同，读屏时也是两个按钮）。
private struct QuickAddChip<Editor: View>: View {
    let name: String
    let icon: String
    var value: String?
    var color: Color?
    var uncertain = false
    var removeHelp: String?
    var onRemove: (() -> Void)?
    @ViewBuilder var editor: (_ close: @escaping () -> Void) -> Editor
    @State private var isOpen = false
    @Environment(\.palette) private var t

    var body: some View {
        let shown = value ?? (uncertain ? String(localized: "待确认") : nil)
        let tint = uncertain ? t.error : shown == nil ? t.onSurfaceVariant : color ?? t.primary
        HStack(spacing: 0) {
            Button { isOpen = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: uncertain ? "exclamationmark.triangle.fill" : shown == nil ? "plus" : icon)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint)
                    Text(name).foregroundStyle(t.onSurfaceVariant)
                    if let shown {
                        Text(verbatim: shown).foregroundStyle(uncertain ? t.error : t.onSurface).monospacedDigit().truncationMode(.tail)
                    }
                }
                .lineLimit(1)
                .padding(.leading, 10)
                .padding(.trailing, onRemove == nil ? 10 : 4)
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(verbatim: [name, shown ?? String(localized: "未设置")].joined(separator: " ")))
            .help(uncertain ? String(localized: "识别得没有把握，请点开确认") : "")
            if let onRemove {
                let help = removeHelp ?? String(localized: "去掉「\(name)」")
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(t.onSurfaceVariant)
                        .frame(width: 22, height: 26)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(help)
                .help(help)
                .padding(.trailing, 3)
            }
        }
        .font(.callout.weight(.medium))
        .buttonStyle(.plain)
        .background(tint.opacity(isOpen ? (t.isDark ? 0.30 : 0.18) : (t.isDark ? 0.20 : 0.10)), in: Capsule())
        .modifier(MaxWidth(400))
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            editor { isOpen = false }.deadlinerTheme()
        }
    }
}

/// 弹出层的外框：与日期面板相同，改动即时生效，回车完成，Esc 关闭。
private struct QuickAddEditorPanel<Content: View>: View {
    var close: () -> Void
    /// 点「完成」时调用：没有改动也算确认过。
    var confirm: () -> Void = {}
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
            HStack {
                Spacer()
                Button("完成") { confirm(); close() }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 332)
        .onExitCommand(perform: close)
    }
}

/// 重复：按星期、一次或复习计划。起止日期在完整表单里设置。
struct QuickAddScheduleEditor: View {
    let entry: QuickAddState
    var close: () -> Void
    @State private var draft: HabitDraft
    @State private var month: Date

    init(entry: QuickAddState, close: @escaping () -> Void) {
        self.entry = entry
        self.close = close
        _draft = State(initialValue: entry.habitDraft)
        _month = State(initialValue: DeadlinerDateMath.monthStart(entry.habitDraft.startOn))
    }

    var body: some View {
        QuickAddEditorPanel(close: close, confirm: { entry.setSchedule(draft) }) {
            Picker("周期", selection: $draft.scheduleKind) {
                Text("按星期").tag(HabitDraft.ScheduleKind.weeklyDays)
                Text("一次").tag(HabitDraft.ScheduleKind.once)
                Text("复习计划").tag(HabitDraft.ScheduleKind.algorithm)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            switch draft.scheduleKind {
            case .weeklyDays:
                FlowLayout(spacing: 6) {
                    ForEach([0b111_1111, 0b001_1111, 0b110_0000], id: \.self) { mask in
                        CategoryChoiceChip(title: mask == 0b110_0000 ? String(localized: "周末") : HabitTexts.schedule(.weeklyDays, mask: mask),
                                           selected: draft.weekdaysMask == mask) { draft.weekdaysMask = mask }
                    }
                }
                HStack(spacing: 8) {
                    ForEach(Array(AppLanguage.weekdays().enumerated()), id: \.offset) { day, title in
                        WeekdayToggle(title: title, isOn: draft.weekdaysMask & (1 << day) != 0) {
                            // 至少留一天。
                            if draft.weekdaysMask != 1 << day { draft.weekdaysMask ^= 1 << day }
                        }
                    }
                }
            case .once:
                DeadlinerMonthGrid(month: month, isEndpoint: { Calendar.current.isDate($0, inSameDayAs: draft.startOn) },
                                   onPage: { month = DeadlinerDateMath.shiftMonth(month, by: $0) },
                                   onPick: { draft.startOn = $0 })
            case .algorithm:
                Text("按艾宾浩斯遗忘曲线安排复习日期（与手机相同的算法）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: draft) { entry.setSchedule(draft) }
    }
}

/// 目标：次数或数量、单位和统计范围，与完整表单的「目标与记录方式」相同。
struct QuickAddGoalEditor: View {
    let entry: QuickAddState
    var close: () -> Void
    @State private var draft: HabitDraft
    /// 边输入边生效，不必等输入框失去焦点。
    @State private var count: String
    private let range = 1...100_000

    init(entry: QuickAddState, close: @escaping () -> Void) {
        self.entry = entry
        self.close = close
        _draft = State(initialValue: entry.habitDraft)
        _count = State(initialValue: String(entry.habitDraft.targetCount))
    }

    var body: some View {
        QuickAddEditorPanel(close: close, confirm: { entry.setGoal(draft) }) {
            Picker("记录方式", selection: $draft.trackingMode) {
                Text("打卡").tag(HabitDraft.TrackingMode.checkOff)
                Text("计量").tag(HabitDraft.TrackingMode.quantity)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Picker("统计范围", selection: $draft.goalWindow) {
                Text("每个打卡日").tag(HabitDraft.GoalWindow.scheduledDay)
                Text("每周").tag(HabitDraft.GoalWindow.week)
                Text("每月").tag(HabitDraft.GoalWindow.month)
                Text("累计").tag(HabitDraft.GoalWindow.lifetime)
            }
            Stepper(value: $draft.targetCount, in: range) {
                LabeledContent(draft.trackingMode == .quantity ? "目标数量" : "目标次数") {
                    TextField("", text: $count).multilineTextAlignment(.trailing).frame(width: 80)
                        .accessibilityLabel(draft.trackingMode == .quantity ? "目标数量" : "目标次数")
                }
            }
            if draft.trackingMode == .quantity {
                TextField("单位", text: $draft.unit, prompt: Text("例如 ml、页、分钟"))
                    .labelsHidden()
            }
        }
        .textFieldStyle(.roundedBorder)
        .onChange(of: count) { if let value = Int(count), range.contains(value) { draft.targetCount = value } }
        .onChange(of: draft) {
            if Int(count) != draft.targetCount { count = String(draft.targetCount) }
            entry.setGoal(draft)
        }
    }
}

struct QuickAddCategoryEditor: View {
    let entry: QuickAddState
    let categories: [CategoryItem]
    var onNew: () -> Void
    var close: () -> Void

    var body: some View {
        QuickAddEditorPanel(close: close) {
            FlowLayout(spacing: 8) {
                chip(String(localized: "无分类"), id: nil)
                ForEach(categories) { category in
                    chip(category.name, icon: CategoryIcons.symbol(for: category.iconKey), color: Color(hexString: category.colorHex), id: category.id)
                }
                CategoryChoiceChip(title: String(localized: "新建"), icon: "plus", selected: false, action: onNew)
            }
        }
    }

    private func chip(_ title: String, icon: String? = nil, color: Color? = nil, id: String?) -> some View {
        CategoryChoiceChip(title: title, icon: icon, color: color, selected: entry.categoryId == id) {
            entry.categoryId = id
            close()
        }
    }
}
