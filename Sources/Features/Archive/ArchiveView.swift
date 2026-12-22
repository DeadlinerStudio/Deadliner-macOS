import SwiftUI

/// 归档页：已归档的任务（沿用任务卡片，降低不透明度）与已归档的习惯。
struct ArchiveView: View {
    @Bindable var store: ArchiveStore
    let commands: TaskCommands

    @State private var selectedTask: TaskItem?
    @State private var pendingDeleteTask: TaskItem?
    @State private var pendingDeleteHabit: ArchiveStore.ArchivedHabit?
    @State private var errorMessage: String?
    @AppStorage(CardLayout.storageKey) private var layoutRaw = CardLayout.single.rawValue
    @Environment(\.palette) private var t

    var body: some View {
        ArchiveContent(
            tasks: store.visibleTasks,
            habits: store.visibleHabits,
            categories: store.categories,
            onTapTask: { selectedTask = $0 },
            onRestoreHabit: { habit in run { try store.restoreHabit(habit.id) } },
            onDeleteHabit: { pendingDeleteHabit = $0 },
            layout: CardLayout(rawValue: layoutRaw) ?? .single,
            range: Binding(get: { store.range }, set: { store.select($0) }),
            isEmpty: store.allTasks.isEmpty && store.habits.isEmpty,
            searchText: store.searchText,
            olderCount: store.olderCount,
            onShowOlder: { store.showAllForNow() }
        )
        .topAtmosphere(t.secondary)
        .navigationTitle("归档")
        .navigationSubtitle(store.range == .all
            ? "归档了 \(store.tasks.count) 个任务 · \(store.habits.count) 个习惯"
            : "近 \(ArchiveStore.recentDays) 天归档的 \(store.tasks.count) 个任务 · \(store.habits.count) 个习惯")
        .searchable(text: $store.searchText, placement: .toolbar, prompt: "搜索归档")
        .searchFocusOnRequest()
        .onAppear { store.refresh() }
        .onDisappear { store.endVisit() }
        .confirmationDialog(selectedTask?.title ?? "", isPresented: Binding(
            get: { selectedTask != nil }, set: { if !$0 { selectedTask = nil } }
        ), presenting: selectedTask) { task in
            Button("取消归档") { run { try commands.unarchive(task.id) } }
            Button("删除", role: .destructive) { pendingDeleteTask = task }
        }
        .confirmationDialog("确定要删除「\(pendingDeleteTask?.title ?? "")」吗？", isPresented: Binding(
            get: { pendingDeleteTask != nil }, set: { if !$0 { pendingDeleteTask = nil } }
        ), presenting: pendingDeleteTask) { task in
            Button("删除", role: .destructive) { run { try commands.deleteArchived(task.id) } }
        } message: { _ in
            Text("启用同步后，删除也会同步到手机。")
        }
        .confirmHabitDeletion($pendingDeleteHabit, name: \.name) { habit in
            run { if !store.deleteHabit(habit.id) { throw TaskCommandError.invalidTransition } }
        }
        .alert("操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func run(_ body: () throws -> Void) {
        do { try body() } catch { errorMessage = error.localizedDescription }
    }
}

/// 不依赖 Core 的页面主体，便于截图测试。
struct ArchiveContent: View {
    let tasks: [TaskItem]
    let habits: [ArchiveStore.ArchivedHabit]
    let categories: [String: CategoryItem]
    var onTapTask: ((TaskItem) -> Void)?
    var onRestoreHabit: ((ArchiveStore.ArchivedHabit) -> Void)?
    var onDeleteHabit: ((ArchiveStore.ArchivedHabit) -> Void)?
    var layout: CardLayout = .single
    /// 任务的归档时间范围（归档的习惯总是全部列出）；为 nil 时不显示切换。
    var range: Binding<ArchiveStore.Range>?
    /// 没有归档过任何内容。
    var isEmpty = false
    var searchText = ""
    /// 范围之外还有多少个（搜索时为匹配的）任务。
    var olderCount = 0
    var onShowOlder: (() -> Void)?
    @Environment(\.palette) private var t

    private var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isEmpty {
                placeholder("还没有归档的内容。已完成或已放弃的任务可以在右键菜单中归档。", systemImage: "archivebox")
            } else if isSearching, tasks.isEmpty, habits.isEmpty, olderCount == 0 {
                placeholder("没有找到匹配的归档内容", systemImage: "magnifyingglass")
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 18) {
                        if !tasks.isEmpty || olderCount > 0 || !isSearching {
                            HStack {
                                sectionTitle(String(localized: "任务"))
                                Spacer()
                                if let range {
                                    PagePicker(title: "归档时间", selection: range, options: ArchiveStore.Range.allCases, label: \.title)
                                }
                            }
                            if !tasks.isEmpty {
                                LazyVGrid(columns: layout.columns, spacing: MiuixCard.gap) {
                                    ForEach(tasks) { task in
                                        TaskCard(task: task, category: task.categoryId.flatMap { categories[$0] }, now: Date())
                                            .opacity(0.72)
                                            .contentShape(RoundedRectangle(cornerRadius: MiuixRadius.card))
                                            .modifier(CardActivation(title: task.title, open: onTapTask.map { show in { show(task) } }))
                                            .help("点击取消归档或删除")
                                    }
                                }
                            }
                            olderHint
                        }
                        if !habits.isEmpty {
                            sectionTitle(String(localized: "习惯"))
                            GroupedSection {
                                ForEach(habits) { habit in
                                    GroupedRow(title: habit.name, systemImage: "target",
                                             tint: habit.colorHex.flatMap { Color(hexString: $0) } ?? t.primary) {
                                        Button("恢复") { onRestoreHabit?(habit) }
                                            .buttonStyle(.plain)
                                            .foregroundStyle(t.primary)
                                        Button("删除") { onDeleteHabit?(habit) }
                                            .buttonStyle(.plain)
                                            .foregroundStyle(t.error)
                                    }
                                }
                            }

                        }
                    }
                    .readableWidth(layout.maxContentWidth)
                    .padding(.horizontal, 24)
                    .padding(.top, 16)
                    .padding(.bottom, 32)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 范围内没有任务时说明原因；更早归档的还有内容时给出数量，点一下就能看到。
    @ViewBuilder
    private var olderHint: some View {
        if olderCount > 0 || tasks.isEmpty {
            HStack(spacing: 6) {
                if tasks.isEmpty {
                    Text(range?.wrappedValue != .recent ? "没有归档的任务" : isSearching
                         ? "最近 \(ArchiveStore.recentDays) 天归档的任务里没有匹配的" : "最近 \(ArchiveStore.recentDays) 天没有归档任务")
                        .foregroundStyle(t.onSurfaceVariant)
                }
                if olderCount > 0, let onShowOlder {
                    Button(isSearching ? "显示更早归档的 \(olderCount) 个匹配任务" : "显示更早归档的 \(olderCount) 个任务", action: onShowOlder)
                        .buttonStyle(.link)
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity)
        }
    }

    private func placeholder(_ text: LocalizedStringKey, systemImage: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage).font(.system(size: 36))
            Text(text).font(.callout)
        }
        .foregroundStyle(t.onSurfaceVariant)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(t.onSurfaceVariant)
            .padding(.leading, 4)
    }
}
