import SwiftUI

/// 分类详情（与 iOS 的分类详情相同）：列出各分类，点开查看其中的任务与习惯，
/// 用与任务页、习惯页相同的卡片和操作；归档的条目可以恢复或删除。也可以回到任务页只看这个分类。
struct CategoryBrowserSheet: View {
    let model: AppModel
    var onClose: () -> Void
    /// 任务页按分类筛选（`TaskListStore.uncategorized` 表示未分类）。
    var filterTasks: (String) -> Void

    @State var path: [Entry] = []
    @State private var categories: [CategoryItem] = []
    @State private var contents: [String?: CategoryCommands.Contents] = [:]
    @State private var managing = false

    /// nil 表示「未分类」。
    struct Entry: Hashable { let id: String? }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section {
                    ForEach(categories) { category in
                        NavigationLink(value: Entry(id: category.id)) { row(category: category) }
                    }
                    NavigationLink(value: Entry(id: nil)) { row(category: nil) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("分类详情")
            .navigationDestination(for: Entry.self) { entry in
                CategoryContentsView(model: model, contents: contents[entry.id] ?? .init())
                    .navigationTitle(categories.first { $0.id == entry.id }?.name ?? String(localized: "未分类"))
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("完成", action: onClose) }
                        ToolbarItem {
                            Button("在任务页只看这个分类", systemImage: "line.3.horizontal.decrease.circle") {
                                filterTasks(entry.id ?? TaskListStore.uncategorized)
                            }
                            .help("在任务页只看这个分类")
                        }
                    }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成", action: onClose) }
                ToolbarItem {
                    Button("管理分类", systemImage: "slider.horizontal.3") { managing = true }
                }
            }
        }
        .frame(width: 520, height: 600)
        .onAppear(perform: reload)
        .onChange(of: model.taskList.revision) { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in reload() }
        .overlay(alignment: .bottom) { if let notice = model.taskList.notice { NoticeCapsule(text: notice) } }
        .sheet(isPresented: $managing) {
            CategoryManagerSheet(commands: model.categoryCommands) { managing = false }.deadlinerTheme()
        }
        .taskSheets(store: model.taskList, commands: model.taskCommands, categoryCommands: model.categoryCommands)
        .habitSheets(store: model.habitList, commands: model.habitCommands, categories: model.taskList.categories)
        .modifier(TimerConflictDialog(active: model.taskList.detail == nil))
    }

    private func reload() {
        categories = model.categoryCommands.list()
        contents = model.categoryCommands.contents()
        // 正在看的分类被删除后，里面的内容归到「未分类」，回到列表。
        if let id = path.last?.id, !categories.contains(where: { $0.id == id }) { path = [] }
    }

    private func row(category: CategoryItem?) -> some View {
        let contents = contents[category?.id] ?? .init()
        let active = contents.tasks.filter { $0.state == .active }.count
        return HStack(spacing: 12) {
            Image(systemName: category.map { CategoryIcons.symbol(for: $0.iconKey) } ?? "tray")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(category.flatMap { Color(hexString: $0.colorHex) } ?? Color.gray, in: Circle())
            Text(category?.name ?? String(localized: "未分类"))
            Spacer()
            Text("\(active) 个进行中 · \(contents.tasks.count) 个任务 · \(contents.habits.count + contents.archivedHabits.count) 个习惯")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// 一个分类里的内容：进行中的任务、习惯（今天的状态）、已结束的任务、已归档的任务和习惯。
struct CategoryContentsView: View {
    let model: AppModel
    let contents: CategoryCommands.Contents

    @State private var selectedHabit: HabitItem?
    @State private var pendingDeleteHabit: HabitItem?
    @AppStorage(TaskDisplaySettings.tapOpensDetailKey) private var tapOpensDetail = true
    @Environment(\.palette) private var t

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: MiuixCard.gap) {
                    if contents.isEmpty {
                        Text("这个分类里还没有任务或习惯。")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    }
                    tasks(contents.tasks.filter { $0.state == .active }, now: context.date) { Text("进行中的任务（\($0)）") }
                    section(contents.habits) { Text("习惯（\($0)）") } card: { habit in
                        HabitCardRow(habit: habit, category: nil,
                                     onPrimaryAction: { habit in run { try model.habitCommands.applyPrimaryAction(habit.id) } },
                                     onOpen: { model.habitList.open($0, commands: model.habitCommands) },
                                     onArchive: { model.habitList.archive($0, commands: model.habitCommands) },
                                     onDelete: { model.habitList.pendingDelete = $0 })
                    }
                    tasks(contents.tasks.filter { $0.state != .active && !$0.isArchived }, now: context.date) { Text("已结束的任务（\($0)）") }
                    tasks(contents.tasks.filter(\.isArchived), now: context.date) { Text("已归档的任务（\($0)）") }
                    section(contents.archivedHabits) { Text("已归档的习惯（\($0)）") } card: { habit in
                        HabitCard(habit: habit, category: nil)
                            .opacity(0.72)
                            .contentShape(RoundedRectangle(cornerRadius: MiuixRadius.card))
                            .modifier(CardActivation(title: habit.name, open: { selectedHabit = habit }))
                            .contextMenu {
                                Button("恢复", systemImage: "arrow.uturn.backward") { restore(habit) }
                                Divider()
                                Button("删除", systemImage: "trash", role: .destructive) { pendingDeleteHabit = habit }
                            }
                            .help("点击恢复或删除")
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 56)
            }
        }
        .environment(\.cardSweep, model.taskList.sweep)
        .confirmationDialog(selectedHabit?.name ?? "", isPresented: Binding(
            get: { selectedHabit != nil }, set: { if !$0 { selectedHabit = nil } }
        ), presenting: selectedHabit) { habit in
            Button("恢复") { restore(habit) }
            Button("删除", role: .destructive) { pendingDeleteHabit = habit }
        }
        .confirmHabitDeletion($pendingDeleteHabit, name: \.name) { habit in
            run { if !model.archive.deleteHabit(habit.id) { throw TaskCommandError.invalidTransition } }
        }
    }

    private func tasks(_ items: [TaskItem], now: Date, title: (Int) -> Text) -> some View {
        section(items, title: title) { task in
            TaskCard(task: task, category: nil, now: now,
                     actions: model.taskList.cardActions(for: task, commands: model.taskCommands, tapOpensDetail: tapOpensDetail || task.isArchived))
                .opacity(task.isArchived ? 0.72 : 1)
        }
    }

    @ViewBuilder
    private func section<Item: Identifiable, Card: View>(_ items: [Item], title: (Int) -> Text,
                                                         @ViewBuilder card: @escaping (Item) -> Card) -> some View {
        if !items.isEmpty {
            title(items.count)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(t.onSurfaceVariant)
                .padding(.leading, 4)
                .padding(.top, 8)
            ForEach(items, content: card)
        }
    }

    private func restore(_ habit: HabitItem) { run { try model.archive.restoreHabit(habit.id) } }

    private func run(_ body: () throws -> Void) {
        do { try body() } catch { model.habitList.actionError = error.localizedDescription }
    }
}
