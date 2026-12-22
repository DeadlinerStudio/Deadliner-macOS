import SwiftUI

/// 搜索页：在灵感、任务、习惯和归档里一起查找，结果上直接操作。各页面自己的搜索框不受影响。
struct SearchView: View {
    @Bindable var store: SearchStore
    @Bindable var tasks: TaskListStore
    @Bindable var habits: HabitListStore
    let capture: CaptureStore
    let archive: ArchiveStore
    let taskCommands: TaskCommands
    let categoryCommands: CategoryCommands
    let habitCommands: HabitCommands
    /// 没有 Lifi 的构建为 nil，不显示 AI 整理。
    var lifi: LifiAssistantStore?
    var openAISettings: () -> Void = {}

    @State private var ideas = IdeaSheets.Request()
    @State private var pendingDeleteHabit: ArchiveStore.ArchivedHabit?
    @FocusState private var focused: Bool
    @AppStorage(TaskDisplaySettings.tapOpensDetailKey) private var tapOpensDetail = true
    @AppStorage(CardLayout.storageKey) private var layoutRaw = CardLayout.single.rawValue
    @Environment(\.searchFocusRequest) private var focusRequest
    @Environment(\.palette) private var t

    var body: some View {
        let everything = SearchResults.find(
            store.query, ideas: capture.items, tasks: TaskListStore.sorted(tasks.tasks, by: tasks.sortOrder),
            habits: habits.allHabits, archivedTasks: archive.allTasks, archivedHabits: archive.habits
        )
        let results = everything.limited(to: store.scope)
        TimelineView(.periodic(from: .now, by: 60)) { context in
            SearchContent(
                query: $store.query,
                scope: $store.scope,
                focused: $focused,
                results: results,
                totalCount: everything.count,
                categories: tasks.categories,
                now: context.date,
                isLoading: tasks.isLoading || habits.isLoading,
                errorMessage: tasks.errorMessage ?? habits.errorMessage,
                layout: CardLayout(rawValue: layoutRaw) ?? .single,
                showsAI: lifi != nil,
                actions: actions
            )
        }
        .environment(\.cardSweep, tasks.sweep)
        .topAtmosphere(t.primary)
        .navigationTitle("搜索")
        .navigationSubtitle(SearchResults.words(store.query).isEmpty ? "" : String(localized: "\(results.count) 个结果"))
        .onAppear {
            capture.refresh()
            // 页面刚出现时输入框还不能获得焦点，等到下一轮。
            DispatchQueue.main.async { focused = true }
        }
        .onChange(of: focusRequest) { focused = true }
        .overlay(alignment: .bottom) {
            if let notice = tasks.notice ?? habits.notice { NoticeCapsule(text: notice) }
        }
        .taskSheets(store: tasks, commands: taskCommands, categoryCommands: categoryCommands)
        .habitSheets(store: habits, commands: habitCommands, categories: tasks.categories)
        .modifier(IdeaSheets(request: $ideas, store: capture, taskCommands: taskCommands, categoryCommands: categoryCommands,
                             habitCommands: habitCommands, categories: tasks.categories, lifi: lifi, openAISettings: openAISettings))
        .confirmHabitDeletion($pendingDeleteHabit, name: \.name) { habit in
            tasks.perform { if !archive.deleteHabit(habit.id) { throw TaskCommandError.invalidTransition } }
        }
    }

    private var actions: SearchContent.Actions {
        SearchContent.Actions(
            task: { tasks.cardActions(for: $0, commands: taskCommands, tapOpensDetail: tapOpensDetail) },
            checkInHabit: { habits.applyToday($0, commands: habitCommands) },
            openHabit: { habits.open($0, commands: habitCommands) },
            archiveHabit: { habits.archive($0, commands: habitCommands) },
            deleteHabit: { habits.pendingDelete = $0 },
            openIdea: { ideas.editing = $0 },
            organizeIdea: { ideas.organizing = IdeaSheets.organizer([$0.id], $1, usesAI: $2, store: capture, lifi: lifi) },
            deleteIdea: { ideas.deleting = [$0] },
            openArchivedTask: { tasks.detail = .init(id: $0.id) },
            restoreTask: { task in
                tasks.perform {
                    try taskCommands.unarchive(task.id)
                    tasks.show(notice: String(localized: "已取消归档「\(task.title)」"))
                }
            },
            deleteArchivedTask: { tasks.pendingDelete = $0 },
            restoreHabit: { habit in
                tasks.perform {
                    try archive.restoreHabit(habit.id)
                    tasks.show(notice: String(localized: "已恢复习惯「\(habit.name)」"))
                }
            },
            deleteArchivedHabit: { pendingDeleteHabit = $0 }
        )
    }
}

/// 不依赖 Core 的页面主体，便于截图测试。
struct SearchContent: View {
    struct Actions {
        var task: ((TaskItem) -> TaskCard.Actions)?
        var checkInHabit: (HabitItem) -> Void = { _ in }
        var openHabit: (HabitItem) -> Void = { _ in }
        var archiveHabit: (HabitItem) -> Void = { _ in }
        var deleteHabit: (HabitItem) -> Void = { _ in }
        var openIdea: (CaptureStore.Idea) -> Void = { _ in }
        /// 最后一个参数表示是否用 AI。
        var organizeIdea: (CaptureStore.Idea, IdeaOrganizer.Target, Bool) -> Void = { _, _, _ in }
        var deleteIdea: (CaptureStore.Idea) -> Void = { _ in }
        var openArchivedTask: (TaskItem) -> Void = { _ in }
        var restoreTask: (TaskItem) -> Void = { _ in }
        var deleteArchivedTask: (TaskItem) -> Void = { _ in }
        var restoreHabit: (ArchiveStore.ArchivedHabit) -> Void = { _ in }
        var deleteArchivedHabit: (ArchiveStore.ArchivedHabit) -> Void = { _ in }
    }

    @Binding var query: String
    @Binding var scope: SearchStore.Scope
    var focused: FocusState<Bool>.Binding
    let results: SearchResults
    /// 不限范围时的结果数。
    let totalCount: Int
    let categories: [String: CategoryItem]
    let now: Date
    var isLoading = false
    var errorMessage: String?
    var layout: CardLayout = .single
    var showsAI = false
    var actions = Actions()
    @Environment(\.palette) private var t

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                field
                PagePicker(title: "搜索范围", selection: $scope, options: SearchStore.Scope.allCases, label: \.title)
                if let errorMessage {
                    Text("读取内容失败，结果可能不完整：\(errorMessage)").font(.callout).foregroundStyle(t.error)
                }
            }
            .readableWidth(layout.maxContentWidth)
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            if SearchResults.words(query).isEmpty {
                message("magnifyingglass", "在灵感、任务、习惯和归档里一起查找",
                        "标题和备注都会查找。输入多个词时用空格分开，只列出每个词都包含的内容。")
            } else if results.count == 0 {
                if !isLoading { noResults }
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(t.onSurfaceVariant)
            TextField("搜索全部内容", text: $query, prompt: Text("输入关键词"))
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused(focused)
                .onExitCommand { query = "" }
            if !query.isEmpty {
                Button {
                    query = ""
                    focused.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(t.onSurfaceVariant)
                }
                .buttonStyle(.plain)
                .help("清除关键词")
                .accessibilityLabel("清除关键词")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(t.groupBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(focused.wrappedValue ? t.primary : t.onSurface.opacity(0.12), lineWidth: focused.wrappedValue ? 1.5 : 1)
        }
    }

    private var list: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                section(String(localized: "灵感"), results.ideas, top: true) { idea in
                    CaptureCard(idea: idea, showsAI: showsAI, onOpen: { actions.openIdea(idea) }, onOrganize: { actions.organizeIdea(idea, $0, $1) },
                                onDelete: { actions.deleteIdea(idea) })
                }
                section(String(localized: "任务"), results.tasks) { task in
                    TaskCard(task: task, category: task.categoryId.flatMap { categories[$0] }, now: now, actions: actions.task?(task))
                }
                section(String(localized: "习惯"), results.habits) { habit in
                    HabitCardRow(habit: habit, category: habit.categoryId.flatMap { categories[$0] },
                                 onPrimaryAction: actions.checkInHabit, onOpen: actions.openHabit, onArchive: actions.archiveHabit,
                                 onDelete: actions.deleteHabit, reason: HabitTexts.reason(habit))
                }
                section(String(localized: "已归档的任务"), results.archivedTasks) { task in
                    ArchivedResultRow(title: task.title, note: task.note, status: Self.status(ofArchived: task),
                                      systemImage: task.isAbandoned ? "xmark" : "checkmark",
                                      tint: TaskStatus.indicator(task, now: now).solid(t), restoreTitle: "取消归档",
                                      onOpen: { actions.openArchivedTask(task) }, onRestore: { actions.restoreTask(task) },
                                      onDelete: { actions.deleteArchivedTask(task) })
                }
                section(String(localized: "已归档的习惯"), results.archivedHabits) { habit in
                    ArchivedResultRow(title: habit.name, note: habit.note,
                                      status: habit.archivedAt.map { String(localized: "归档于 \($0.formatted(date: .abbreviated, time: .omitted))") },
                                      systemImage: "target",
                                      tint: habit.colorHex.flatMap { Color(hexString: $0) } ?? t.primary, restoreTitle: "恢复",
                                      onRestore: { actions.restoreHabit(habit) }, onDelete: { actions.deleteArchivedHabit(habit) })
                }
            }
            .readableWidth(layout.maxContentWidth)
            .padding(.horizontal, 24)
            .padding(.top, 4)
            .padding(.bottom, 100)
        }
    }

    /// 归档的任务写完成日期（与 iPhone 相同）。没有单独记录归档时间，最后修改时间会随标星、改子任务变化。
    static func status(ofArchived task: TaskItem) -> String? {
        if task.isAbandoned { return String(localized: "已放弃") }
        return task.completedAt.map { String(localized: "完成于 \($0.formatted(date: .abbreviated, time: .omitted))") }
    }

    @ViewBuilder
    private func section<Item: Identifiable>(_ title: String, _ items: [Item], top: Bool = false,
                                             @ViewBuilder row: @escaping (Item) -> some View) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: "\(title) \(items.count)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(t.onSurfaceVariant)
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: layout.columns.map { var item = $0; if top { item.alignment = .top }; return item },
                          spacing: MiuixCard.gap) {
                    ForEach(items) { row($0) }
                }
            }
        }
    }

    private var noResults: some View {
        VStack(spacing: 14) {
            message("magnifyingglass", "没有找到「\(query.trimmingCharacters(in: .whitespacesAndNewlines))」",
                    totalCount > 0 ? "当前范围里没有匹配的内容。" : "试试换个关键词，或减少几个词。")
                .fixedSize(horizontal: false, vertical: true)
            if totalCount > 0 {
                Button("在全部内容里有 \(totalCount) 个结果，点这里查看") { scope = .all }.buttonStyle(.link)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func message(_ icon: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 36))
            Text(title).font(.headline).lineLimit(2).truncationMode(.middle)
            Text(detail).font(.callout)
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(t.onSurfaceVariant)
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 归档的任务或习惯：标题、完成或归档日期和备注，右侧直接恢复或删除。
private struct ArchivedResultRow: View {
    let title: String
    let note: String
    let status: String?
    let systemImage: String
    let tint: Color
    let restoreTitle: LocalizedStringKey
    var onOpen: (() -> Void)?
    var onRestore: () -> Void
    var onDelete: () -> Void
    @Environment(\.palette) private var t

    private var detail: String {
        [status, note.isEmpty ? nil : note.replacingOccurrences(of: "\n", with: " ")].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(tint, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(.system(size: 14, weight: .medium)).foregroundStyle(t.onSurface)
                if !detail.isEmpty { Text(verbatim: detail).font(.system(size: 12)).foregroundStyle(t.onSurfaceVariant) }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(restoreTitle, action: onRestore).buttonStyle(.plain).foregroundStyle(t.primary).fixedSize()
            Button("删除", role: .destructive, action: onDelete).buttonStyle(.plain).foregroundStyle(t.error).fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
        .background(t.groupBg, in: RoundedRectangle(cornerRadius: MiuixRadius.group, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: MiuixRadius.group, style: .continuous).strokeBorder(t.onSurface.opacity(0.1)) }
        .contentShape(RoundedRectangle(cornerRadius: MiuixRadius.group, style: .continuous))
        .modifier(CardActivation(title: title, open: onOpen))
        .contextMenu {
            if let onOpen { Button("查看详情", systemImage: "doc.text.magnifyingglass", action: onOpen) }
            Button(restoreTitle, systemImage: "tray.and.arrow.up", action: onRestore)
            Divider()
            Button("删除", systemImage: "trash", role: .destructive, action: onDelete)
        }
    }
}
