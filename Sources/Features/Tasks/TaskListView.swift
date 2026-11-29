import SwiftUI

/// 任务页：工具栏（标题、排序、新建、系统搜索框）+ 顶部氛围光 + 自动分列的卡片网格（不出现横向滚动）。
struct TaskListView: View {
    @Bindable var store: TaskListStore
    let commands: TaskCommands
    let categoryCommands: CategoryCommands
    /// 快速添加与 Lifi AI 的入口（没有时不显示按钮）。
    var onQuickAdd: (() -> Void)?
    var onLifi: (() -> Void)?
    /// 同步未启用时，空列表上显示「配置同步」入口。
    var onSetupSync: (() -> Void)?
    /// 搜索时归档中匹配的任务数，以及跳到归档页的动作。
    var archiveMatches: (String) -> Int = { _ in 0 }
    var onShowArchive: ((String) -> Void)?

    @State private var pendingDelete: TaskItem?
    /// 多选：nil 表示不在多选状态。
    @State private var selection: Set<String>?
    @State private var pendingBatchDelete = false
    @State private var errorMessage: String?
    /// 底部的简短提示（例如「已复制分享链接」），几秒后消失。
    @State private var notice: String?
    @State private var showingCategories = false
    @State private var showingNewCategory = false
    @State private var importingCalendar = false
    /// 从详情点「编辑」：详情关闭后再打开编辑窗口（两个弹窗不能同时出现）。
    @State private var editAfterDetail: String?
    @AppStorage(TaskDisplaySettings.tapOpensDetailKey) private var tapOpensDetail = true
    @AppStorage(CardLayout.storageKey) private var layoutRaw = CardLayout.single.rawValue
    @Environment(\.palette) private var t

    /// 氛围光颜色：有逾期任务时为 Error，有 24 小时内到期的为 Tertiary，否则为主色。
    static func tone(for tasks: [TaskItem], now: Date, palette: DeadlinerPalette) -> Color {
        let statuses = tasks.filter { $0.state == .active }.map { TaskStatus.indicator($0, now: now) }
        if statuses.contains(.passed) { return palette.error }
        if statuses.contains(.near) { return palette.tertiary }
        return palette.primary
    }

    @AppStorage(TaskDisplaySettings.hideFinishedKey) private var hideFinished = false
    @AppStorage(MotivationalQuotes.enabledKey) private var showQuotes = true

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            TaskListContent(
                tasks: store.visibleTasks,
                totalCount: store.tasks.count,
                categories: store.categories,
                isLoading: store.isLoading,
                errorMessage: store.errorMessage,
                searchText: store.searchText,
                now: context.date,
                actionsFor: actions(for:),
                onSetupSync: onSetupSync,
                layout: CardLayout(rawValue: layoutRaw) ?? .single,
                selection: selection,
                isFiltered: store.isFiltered,
                archiveMatches: archiveMatches(store.searchText),
                onShowArchive: onShowArchive.map { show in { show(store.searchText) } },
                sweep: store.sweep,
                motto: showQuotes && selection == nil ? MotivationalQuotes.quote(at: context.date) : nil
            )
            .topAtmosphere(Self.tone(for: store.visibleTasks, now: context.date, palette: t))
        }
        .navigationTitle("任务")
        .navigationSubtitle(subtitle)
        .searchable(text: $store.searchText, placement: .toolbar, prompt: "搜索任务")
        .searchFocusOnRequest()
        .toolbar {
            ToolbarItem {
                Picker("显示方式", selection: $layoutRaw) {
                    ForEach(CardLayout.allCases) { Label($0.title, systemImage: $0.systemImage).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .help("显示方式")
            }
            ToolbarItem {
                Menu {
                    Toggle("只看星标", systemImage: "star", isOn: $store.starredOnly)
                    Divider()
                    Picker("分类", selection: $store.categoryFilter) {
                        Text("全部分类").tag(String?.none)
                        Divider()
                        ForEach(store.categories.values.sorted { $0.sortOrder < $1.sortOrder }) { category in
                            Text(category.name).tag(Optional(category.id))
                        }
                        Text("未分类").tag(Optional(TaskListStore.uncategorized))
                    }
                    .pickerStyle(.inline)
                    Button("新建分类…") { showingNewCategory = true }
                    Button("分类详情…") { showingCategories = true }
                    Picker("完成时机", selection: $store.timingFilter) {
                        Text("全部任务").tag(CompletionTiming?.none)
                        Divider()
                        ForEach(CompletionTiming.allCases) { Text($0.title).tag(Optional($0)) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("筛选", systemImage: store.isFiltered
                          ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .help("只看星标，或按分类、完成时机筛选")
            }
            ToolbarItem {
                Button(selection == nil ? "选择" : "完成选择", systemImage: selection == nil ? "checkmark.circle" : "checkmark.circle.fill") {
                    selection = selection == nil ? [] : nil
                }
                .help("多选任务（也可以按住 ⌘ 点按卡片）")
            }
            ToolbarItem {
                Menu {
                    Picker("排序", selection: $store.sortOrder) {
                        ForEach(TaskListStore.SortOrder.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("排序", systemImage: "arrow.up.arrow.down")
                }
                .help("排序")
            }
            if let onLifi {
                ToolbarItem {
                    Button("Lifi AI", systemImage: "sparkles", action: onLifi)
                        .help("和 Lifi AI 对话（⌘L）")
                }
            }
            if let onQuickAdd {
                ToolbarItem {
                    Button("快速添加", systemImage: "bolt", action: onQuickAdd)
                        .help("一句话快速添加任务或习惯（⌥⌘N）")
                }
            }
            ToolbarItem {
                Button("从日历导入", systemImage: "calendar.badge.plus") { importingCalendar = true }
                    .help("从系统日历导入任务")
            }
            ToolbarItem {
                Button("新建任务", systemImage: "plus") { store.editor = .init(draft: TaskDraft()) }
                    .help("新建任务（⌘N）")
            }
        }
        .overlay(alignment: .bottom) {
            if let selection {
                batchBar(selection)
            } else if let notice {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                    .deadlinerGlass(in: Capsule())
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onExitCommand { if selection != nil { selection = nil } }
        .onChange(of: hideFinished, initial: true) { store.hideFinished = hideFinished }
        // 离开任务页时进入新的一轮：再切回来（或重新打开窗口）时所有卡片播放一次进度动画。
        // 第一次打开时本来就是新的一轮。放在离开时而不是出现时，避免切回来的第一帧先按旧一轮画出进度。
        .onDisappear { store.sweep.generation += 1 }
        .onChange(of: store.visibleTasks.map(\.id)) { _, ids in
            // 同步或筛选后，去掉已经不在列表中的选中项。
            if let current = selection { selection = current.intersection(ids) }
        }
        .confirmationDialog("确定要删除选中的 \(selection?.count ?? 0) 个任务吗？", isPresented: $pendingBatchDelete) {
            Button("删除", role: .destructive) {
                batch { try commands.delete($0.id) }
            }
        } message: {
            Text("启用同步后，删除也会同步到手机。")
        }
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
                            onAddToCalendar: { addToCalendar(request.id) },
                            onShare: {
                                run {
                                    try commands.copyShareLink(request.id)
                                    show(notice: String(localized: "已复制分享链接"))
                                }
                            },
                            onClose: { store.detail = nil })
            .deadlinerTheme()
        }
        .sheet(isPresented: $importingCalendar) {
            CalendarImportSheet(commands: commands, onClose: { importingCalendar = false }) { count in
                importingCalendar = false
                show(notice: String(localized: "已从日历导入 \(count) 个任务"))
            }
            .deadlinerTheme()
        }
        .sheet(isPresented: $showingNewCategory) {
            NewCategorySheet(commands: categoryCommands,
                             onCreated: { _ in showingNewCategory = false },
                             onCancel: { showingNewCategory = false })
        }
        .sheet(isPresented: $showingCategories) {
            CategoryBrowserSheet(commands: categoryCommands, onClose: { showingCategories = false },
                                 openTask: { id in
                                     showingCategories = false
                                     if let draft = commands.draft(for: id) { store.editor = .init(draft: draft) }
                                 },
                                 filterTasks: { id in
                                     showingCategories = false
                                     store.categoryFilter = id
                                 })
            .deadlinerTheme()
        }
        .confirmationDialog("确定要删除「\(pendingDelete?.title ?? "")」吗？", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        )) {
            Button("删除", role: .destructive) {
                if let task = pendingDelete { run { try commands.delete(task.id) } }
                pendingDelete = nil
            }
        } message: {
            Text("启用同步后，删除也会同步到手机。")
        }
        .alert("操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func actions(for task: TaskItem) -> TaskCard.Actions {
        TaskCard.Actions(
            toggleComplete: { run { try commands.toggleComplete(task.id) } },
            open: {
                if let draft = commands.draft(for: task.id) { store.editor = .init(draft: draft) }
            },
            toggleStar: { run { try commands.setStarred(task.id, !task.isStarred) } },
            toggleGiveUp: { run { try commands.toggleGiveUp(task.id) } },
            archive: { run { try commands.archive(task.id) } },
            delete: { pendingDelete = task },
            postpone: { amount, hours in run { try commands.postpone(task.id, amount: amount, inHours: hours) } },
            select: {
                var current = selection ?? []
                if current.contains(task.id) { current.remove(task.id) } else { current.insert(task.id) }
                selection = current
            },
            share: {
                run {
                    try commands.copyShareLink(task.id)
                    show(notice: String(localized: "已复制「\(task.title)」的分享链接"))
                }
            },
            detail: { store.detail = .init(id: task.id) },
            tap: tapOpensDetail ? { store.detail = .init(id: task.id) } : nil,
            addToCalendar: { addToCalendar(task.id) }
        )
    }

    /// 保存到系统日历，结果用底部提示告知。
    private func addToCalendar(_ id: String) {
        guard let draft = commands.draft(for: id) else { return }
        _Concurrency.Task {
            do {
                switch try await CalendarBridge.shared.save(draft) {
                case .saved(let calendar): show(notice: String(localized: "已添加到日历「\(calendar)」"))
                case .duplicate(let calendar): show(notice: String(localized: "日历「\(calendar)」中已有这个事件"))
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func show(notice text: String) {
        withAnimation { notice = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if notice == text { withAnimation { notice = nil } }
        }
    }

    private var subtitle: String {
        if let selection { return String(localized: "已选 \(selection.count) 个") }
        let filtered = !store.searchText.isEmpty || store.isFiltered
        return filtered ? String(localized: "\(store.visibleTasks.count) / \(store.tasks.count) 个任务") : String(localized: "\(store.tasks.count) 个任务")
    }

    private var selectedTasks: [TaskItem] {
        guard let selection else { return [] }
        return store.visibleTasks.filter { selection.contains($0.id) }
    }

    /// 底部的批量操作栏。完成与归档只作用于状态允许的任务（由 Core 状态机判断）。
    private func batchBar(_ selection: Set<String>) -> some View {
        let tasks = selectedTasks
        let completable = tasks.filter { $0.state == .active }
        let archivable = tasks.filter { TaskCommands.canApply(.markArchive, to: $0.state) }
        let allSelected = !store.visibleTasks.isEmpty && selection.count == store.visibleTasks.count
        return HStack(spacing: 10) {
            Button(allSelected ? "全不选" : "全选") {
                self.selection = allSelected ? [] : Set(store.visibleTasks.map(\.id))
            }
            Divider().frame(height: 18)
            Button("完成\(completable.isEmpty ? "" : " \(completable.count)")", systemImage: "checkmark") {
                batch(completable) { try commands.toggleComplete($0.id) }
            }
            .disabled(completable.isEmpty)
            Button("归档\(archivable.isEmpty ? "" : " \(archivable.count)")", systemImage: "archivebox") {
                batch(archivable) { try commands.archive($0.id) }
            }
            .disabled(archivable.isEmpty)
            Button("删除", systemImage: "trash", role: .destructive) { pendingBatchDelete = true }
                .disabled(tasks.isEmpty)
            Divider().frame(height: 18)
            Button("取消") { self.selection = nil }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 18)
        .frame(height: 44)
        .deadlinerGlass(in: Capsule())
        .padding(.bottom, 24)
    }

    /// 对选中的任务逐个执行；遇到错误时停下并提示，已完成的不回滚。完成后退出多选。
    private func batch(_ tasks: [TaskItem]? = nil, _ body: (TaskItem) throws -> Void) {
        for task in tasks ?? selectedTasks {
            do { try body(task) } catch {
                errorMessage = "「\(task.title)」：\(error.localizedDescription)"
                break
            }
        }
        selection = nil
    }

    private func run(_ body: () throws -> Void) {
        do { try body() } catch { errorMessage = error.localizedDescription }
    }
}

/// 不依赖 Core 的页面主体，便于预览和截图测试。
struct TaskListContent: View {
    let tasks: [TaskItem]
    let totalCount: Int
    let categories: [String: CategoryItem]
    let isLoading: Bool
    let errorMessage: String?
    var searchText = ""
    let now: Date
    var actionsFor: ((TaskItem) -> TaskCard.Actions)?
    var onSetupSync: (() -> Void)?
    var layout: CardLayout = .single
    var selection: Set<String>?
    /// 有分类筛选时，空列表显示「没有找到」而不是新手提示。
    var isFiltered = false
    var archiveMatches = 0
    var onShowArchive: (() -> Void)?
    /// 进度动画的轮次（见 `CardSweep`）。
    var sweep = CardSweep()
    /// 标题下方的鼓励语句；nil 时不显示。
    var motto: String?
    @Environment(\.palette) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let motto, !motto.isEmpty {
                Text(verbatim: motto)
                    .font(.callout)
                    .foregroundStyle(t.onSurfaceVariant)
                    .lineLimit(1)
                    .padding(.horizontal, 32)
                    .padding(.top, 8)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.4), value: motto)
                    .accessibilityLabel(motto)
            }
            if let errorMessage {
                Text("读取任务失败：\(errorMessage)")
                    .font(.callout)
                    .foregroundStyle(t.error)
                    .padding(.horizontal, 32)
                    .padding(.bottom, 8)
            }
            if tasks.isEmpty && !isLoading {
                emptyState
                    .overlay(alignment: .bottom) { archiveHint.padding(.bottom, 60) }
            } else {
                ScrollView(.vertical) {
                    LazyVGrid(columns: layout.columns, spacing: MiuixCard.gap) {
                        ForEach(tasks) { task in
                            TaskCard(
                                task: task,
                                category: task.categoryId.flatMap { categories[$0] },
                                now: now,
                                actions: actionsFor?(task),
                                selected: selection.map { $0.contains(task.id) }
                            )
                        }
                    }
                    .readableWidth(layout.maxContentWidth)
                    .safeAreaInset(edge: .bottom) { archiveHint.padding(.top, 14) }
                    .environment(\.cardSweep, sweep)
                    .transaction(value: layout) { $0.animation = nil }
                    .padding(.horizontal, 24)
                    .padding(.top, 16)
                    .padding(.bottom, 100)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var archiveHint: some View {
        if !searchText.isEmpty, archiveMatches > 0, let onShowArchive {
            Button(action: onShowArchive) {
                Label("归档中还有 \(archiveMatches) 个匹配的任务", systemImage: "archivebox")
                    .font(.callout)
            }
            .buttonStyle(.link)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "checklist")
                .font(.system(size: 36))
            Text(searchText.isEmpty && !isFiltered ? "暂无任务" : "没有找到匹配的任务")
                .font(.callout)
            if searchText.isEmpty, !isFiltered, let onSetupSync {
                Button("配置同步", action: onSetupSync)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 6)
            }
        }
        .foregroundStyle(t.onSurfaceVariant)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// ⌘F：让当前页面的系统搜索框获得焦点（macOS 15 起支持；更早的系统由用户点击搜索框）。
private struct SearchFocusOnRequest: ViewModifier {
    @Environment(\.searchFocusRequest) private var request
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .searchFocused($focused)
                .onChange(of: request) { focused = true }
        } else {
            content
        }
    }
}

extension View {
    func searchFocusOnRequest() -> some View { modifier(SearchFocusOnRequest()) }
}

private struct SearchFocusRequestKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    /// ⌘F 计数，变化时搜索框获得焦点。
    var searchFocusRequest: Int {
        get { self[SearchFocusRequestKey.self] }
        set { self[SearchFocusRequestKey.self] = newValue }
    }
}
