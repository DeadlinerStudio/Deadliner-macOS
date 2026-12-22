import SwiftUI

/// 习惯页：按日期查看（完成度圆环 + 一周日期条 + 当天的习惯），或列出全部进行中的习惯。
struct HabitsView: View {
    @Bindable var store: HabitListStore
    let commands: HabitCommands
    let categories: [String: CategoryItem]

    /// 多选：nil 表示不在多选状态。
    @State private var selection: Set<String>?
    @State private var pendingBatchDelete = false
    @AppStorage(CardLayout.storageKey) private var layoutRaw = CardLayout.single.rawValue
    @Environment(\.palette) private var t

    private var subtitle: String {
        if let selection { return String(localized: "已选 \(selection.count) 个") }
        if store.scope == .all {
            let shown = store.filtered(store.allHabits).count
            return shown == store.allHabits.count ? String(localized: "\(shown) 个习惯") : String(localized: "\(shown) / \(store.allHabits.count) 个习惯")
        }
        guard let day = store.selectedDay else { return "" }
        return String(localized: "\(HabitDates.isToday(store.selectedDate) ? String(localized: "今日") : HabitDates.monthDay(store.selectedDate)) \(day.completed)/\(day.total)")
    }

    /// 当前列出的习惯（多选与批量操作的范围）。
    private var visible: [HabitItem] {
        guard store.scope == .day else { return store.filtered(store.allHabits) }
        // 每周目标的复习计划会同时出现在两组里。
        var seen = Set<String>()
        let listed = store.filtered(store.dailyHabits + store.periodGoals + store.upcomingReviews).filter { seen.insert($0.id).inserted }
        return store.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? listed : listed + hidden
    }

    /// 没有列在所选日期里的习惯。它们的状态是今天的，而这里打卡记到所选日期，所以不能在这里打卡。
    private var hidden: [HabitItem] {
        let listed = Set((store.dailyHabits + store.periodGoals + store.upcomingReviews).map(\.id))
        return store.filtered(store.allHabits.filter { !listed.contains($0.id) }).map {
            var habit = $0
            habit.canApplyPrimaryAction = false
            return habit
        }
    }

    var body: some View {
        HabitsContent(
            daily: store.filtered(store.dailyHabits),
            period: store.filtered(store.periodGoals),
            upcoming: store.filtered(store.upcomingReviews),
            week: store.shownWeek,
            selectedDate: store.selectedDate,
            categories: categories,
            isLoading: store.isLoading,
            errorMessage: store.errorMessage,
            searchText: store.searchText,
            onSelectDate: store.select(date:),
            onPrimaryAction: { store.scope == .all ? store.applyToday($0, commands: commands) : store.applyPrimaryAction($0) },
            onOpen: { store.open($0, commands: commands) },
            onArchive: { store.archive($0, commands: commands) },
            onDelete: { store.pendingDelete = $0 },
            layout: CardLayout(rawValue: layoutRaw) ?? .single,
            scope: $store.scope,
            all: store.filtered(store.allHabits),
            hidden: hidden,
            categoryFilter: $store.categoryFilter,
            selection: selection,
            onToggle: toggle,
            reveal: $store.reveal
        )
        .topAtmosphere(t.primary)
        .navigationTitle("习惯")
        .navigationSubtitle(subtitle)
        .searchable(text: $store.searchText, placement: .toolbar, prompt: "搜索习惯")
        .searchFocusOnRequest()
        .onAppear { store.rollOverIfNeeded() }
        .toolbar {
            if store.scope == .day {
                ToolbarItemGroup {
                    Button("上一周", systemImage: "chevron.left") { store.shiftWeek(by: -1) }
                        .help("上一周")
                    Button("今天") { store.goToToday() }
                        .disabled(HabitDates.isToday(store.selectedDate))
                        .help("回到今天")
                    Button("下一周", systemImage: "chevron.right") { store.shiftWeek(by: 1) }
                        .help("下一周")
                }
            }
            ToolbarItem {
                Menu {
                    CategoryFilterMenu(filter: $store.categoryFilter, categories: categories)
                } label: {
                    Label("筛选", systemImage: store.categoryFilter.isActive
                          ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .help("按分类筛选")
            }
            ToolbarItem {
                Button(selection == nil ? "选择" : "完成选择", systemImage: selection == nil ? "checkmark.circle" : "checkmark.circle.fill") {
                    selection = selection == nil ? [] : nil
                }
                .help("多选习惯（也可以按住 ⌘ 点按卡片）")
            }
            ToolbarItem {
                Button("新建习惯", systemImage: "plus") { store.editor = .init(draft: HabitDraft()) }
                    .help("新建习惯")
            }
        }
        .overlay(alignment: .bottom) {
            if let selection {
                HabitBatchBar(habits: visible, selection: selection, onSelect: { self.selection = $0 },
                              onCheckIn: { run(.checkIn(date: store.scope == .all ? HabitDates.string(Date()) : store.selectedDate), $0) },
                              onArchive: { run(.archive, $0) },
                              onDelete: { pendingBatchDelete = true },
                              onCancel: { self.selection = nil })
            } else if let notice = store.notice {
                NoticeCapsule(text: notice)
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.notice)
        .onExitCommand { if selection != nil { selection = nil } }
        .onChange(of: visible.map(\.id)) { _, ids in
            // 同步、筛选或换日期后，去掉已经不在列表中的选中项。
            if let current = selection { selection = current.intersection(ids) }
        }
        .confirmationDialog("确定要删除选中的 \(selection?.count ?? 0) 个习惯吗？", isPresented: $pendingBatchDelete) {
            Button("删除", role: .destructive) { run(.delete, visible.filter { selection?.contains($0.id) == true }) }
        } message: {
            Text("打卡记录会一并删除。启用同步后，删除也会同步到手机。")
        }
        .habitSheets(store: store, commands: commands, categories: categories)
    }

    private func toggle(_ habit: HabitItem) {
        selection = (selection ?? []).symmetricDifference([habit.id])
    }

    private func run(_ action: HabitCommands.BatchAction, _ habits: [HabitItem]) {
        selection = nil
        store.report(commands.batch(action, habits), of: action)
    }
}

/// 不依赖 Core 的页面主体，便于截图测试。
struct HabitsContent: View {
    let daily: [HabitItem]
    let period: [HabitItem]
    let upcoming: [HabitItem]
    let week: [HabitDay]
    let selectedDate: String
    let categories: [String: CategoryItem]
    let isLoading: Bool
    let errorMessage: String?
    var searchText = ""
    var onSelectDate: ((String) -> Void)?
    var onPrimaryAction: ((HabitItem) -> Void)?
    var onOpen: ((HabitItem) -> Void)?
    var onArchive: ((HabitItem) -> Void)?
    var onDelete: ((HabitItem) -> Void)?
    var layout: CardLayout = .single
    /// 按日期 / 全部习惯；为 nil 时不显示切换（截图测试）。
    var scope: Binding<HabitListStore.Scope>?
    /// 全部进行中的习惯，状态是今天的。
    var all: [HabitItem] = []
    /// 没有列在所选日期里的习惯：平时只提示数量，搜索时列出匹配的。
    var hidden: [HabitItem] = []
    var categoryFilter: Binding<CategoryFilter> = .constant(CategoryFilter())
    var selection: Set<String>?
    var onToggle: ((HabitItem) -> Void)?
    var reveal: Binding<String?> = .constant(nil)
    @Environment(\.palette) private var t

    private var selectedDay: HabitDay? { week.first { $0.date == selectedDate } }
    private var showsAll: Bool { scope?.wrappedValue == .all }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    if let scope {
                        PagePicker(title: "显示范围", selection: scope, options: HabitListStore.Scope.allCases, label: \.title)
                            .frame(maxWidth: .infinity)
                    }
                    CategoryFilterBar(filter: categoryFilter, categories: categories)
                    if !showsAll { overview }
                    if let errorMessage {
                        Text("读取习惯失败：\(errorMessage)").font(.callout).foregroundStyle(t.error)
                    }
                    if showsAll { allSections } else { daySections }
                }
                .readableWidth(layout.maxContentWidth)
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 100)
            }
            // 新建的习惯要等下一次读取才在列表里。
            .onChange(of: reveal.wrappedValue.flatMap { id in all.first { $0.id == id }?.id }, initial: true) { _, id in
                guard let id else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    withAnimation { proxy.scrollTo(id, anchor: .center) }
                    reveal.wrappedValue = nil
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var daySections: some View {
        let searching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if daily.isEmpty && period.isEmpty && upcoming.isEmpty && !isLoading && !(searching && !hidden.isEmpty) {
            emptyState(searching ? "没有找到匹配的习惯" : categoryFilter.wrappedValue.isActive
                       ? "筛选的分类里，这一天没有需要打卡的习惯" : "这一天没有需要打卡的习惯")
        }
        section(String(localized: "今日习惯"), daily)
        section(String(localized: "周期目标"), period)
        section(String(localized: "即将复习"), upcoming)
        if !hidden.isEmpty {
            if searching {
                section(String(localized: "这一天不用打卡的习惯"), hidden, today: true)
            } else if let scope {
                Button("还有 \(hidden.count) 个习惯这一天不用打卡，查看全部习惯") { scope.wrappedValue = .all }
                    .buttonStyle(.link)
                    .font(.callout)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private var allSections: some View {
        if all.isEmpty && !isLoading {
            emptyState(!searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "没有找到匹配的习惯"
                       : categoryFilter.wrappedValue.isActive ? "筛选的分类里没有习惯" : "还没有习惯，点工具栏的「+」新建")
        }
        let groups = Dictionary(grouping: all, by: HabitTodayGroup.of)
        ForEach(HabitTodayGroup.allCases) { group in
            section(group.title, groups[group] ?? [], today: true)
        }
    }

    /// 与 Android 一致：完成度圆环居中，下方一周日期条铺满（最宽 640），不加外框。
    private var overview: some View {
        VStack(spacing: 18) {
            ProgressRing(fraction: selectedDay?.fraction ?? 0, size: 112)
            HStack(spacing: 0) {
                ForEach(week) { day in
                    WeekDayCell(day: day, selected: day.date == selectedDate) { onSelectDate?(day.date) }
                        .frame(maxWidth: .infinity)
                }
            }
            .readableWidth(640)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    /// `today` 为 true 时卡片显示的是今天的状态，不用打卡的写明原因。
    @ViewBuilder
    private func section(_ title: String, _ items: [HabitItem], today: Bool = false) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(t.onSurfaceVariant)
                    .padding(.leading, 4)
                LazyVGrid(columns: layout.columns, spacing: MiuixCard.gap) {
                    ForEach(items) { habit in
                        HabitCardRow(habit: habit, category: habit.categoryId.flatMap { categories[$0] },
                                     onPrimaryAction: onPrimaryAction, onOpen: onOpen, onArchive: onArchive, onDelete: onDelete,
                                     reason: !today ? nil : HabitTexts.reason(habit)
                                         ?? (habit.canApplyPrimaryAction ? nil : String(localized: "今天要打卡")),
                                     selected: selection.map { $0.contains(habit.id) }, onToggle: onToggle)
                            .id(habit.id)
                    }
                }
            }
        }
    }

    private func emptyState(_ text: LocalizedStringKey) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "target").font(.system(size: 36))
            Text(text).font(.callout)
        }
        .foregroundStyle(t.onSurfaceVariant)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

/// 习惯卡片加上点按编辑与右键菜单（习惯页、「今天」页与搜索页共用）。
struct HabitCardRow: View {
    let habit: HabitItem
    let category: CategoryItem?
    var onPrimaryAction: ((HabitItem) -> Void)?
    var onOpen: ((HabitItem) -> Void)?
    var onArchive: ((HabitItem) -> Void)?
    var onDelete: ((HabitItem) -> Void)?
    /// 今天不用打卡的原因；没有时卡片显示周期与备注。
    var reason: String?
    /// 多选时是否选中；nil 表示不在多选状态。
    var selected: Bool?
    var onToggle: ((HabitItem) -> Void)?

    var body: some View {
        HabitCard(habit: habit, category: category, reason: reason, selected: selected,
                  onPrimaryAction: onPrimaryAction.map { action in { action(habit) } })
            .contentShape(RoundedRectangle(cornerRadius: MiuixRadius.card))
            .modifier(CardActivation(title: habit.name, selected: selected, open: onOpen.map { show in { show(habit) } },
                                     select: onToggle.map { toggle in { toggle(habit) } }))
            .contextMenu {
                if onOpen != nil {
                    Button("编辑", systemImage: "pencil") { onOpen?(habit) }
                    FocusStartMenu(target: .init(id: habit.id, isHabit: true))
                    Button("归档", systemImage: "archivebox") { onArchive?(habit) }
                    Divider()
                    if let onToggle { Button("选择", systemImage: "checkmark.circle") { onToggle(habit) } }
                    Button("删除", systemImage: "trash", role: .destructive) { onDelete?(habit) }
                }
            }
    }
}

/// 习惯的编辑器、删除确认与出错提示（习惯页与「今天」页共用）。
struct HabitSheets: ViewModifier {
    @Bindable var store: HabitListStore
    let commands: HabitCommands
    let categories: [String: CategoryItem]

    func body(content: Content) -> some View {
        content
            .sheet(item: $store.editor) { request in
                HabitEditorSheet(commands: commands, categories: categories.values.sorted { $0.sortOrder < $1.sortOrder }, draft: request.draft) {
                    store.editor = nil
                }
                .deadlinerTheme()
            }
            .confirmHabitDeletion($store.pendingDelete, name: \.name) { commands.delete($0.id) }
            .alert("操作失败", isPresented: Binding(get: { store.actionError != nil }, set: { if !$0 { store.actionError = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(store.actionError ?? "")
            }
    }
}

extension View {
    func habitSheets(store: HabitListStore, commands: HabitCommands, categories: [String: CategoryItem]) -> some View {
        modifier(HabitSheets(store: store, commands: commands, categories: categories))
    }

    /// 删除一个习惯前的确认，进行中的和归档的习惯共用。
    func confirmHabitDeletion<Habit>(_ habit: Binding<Habit?>, name: KeyPath<Habit, String>,
                                     delete: @escaping (Habit) -> Void) -> some View {
        confirmationDialog("确定要删除习惯「\(habit.wrappedValue?[keyPath: name] ?? "")」吗？", isPresented: Binding(
            get: { habit.wrappedValue != nil }, set: { if !$0 { habit.wrappedValue = nil } }
        ), presenting: habit.wrappedValue) { habit in
            Button("删除", role: .destructive) { delete(habit) }
        } message: { _ in
            Text("打卡记录会一并删除。启用同步后，删除也会同步到手机。")
        }
    }
}

extension HabitListStore {
    /// 打开习惯的编辑器。
    func open(_ habit: HabitItem, commands: HabitCommands) {
        if let draft = commands.draft(for: habit.id) { editor = .init(draft: draft) }
    }

    func archive(_ habit: HabitItem, commands: HabitCommands) {
        do { try commands.archive(habit.id) } catch { actionError = error.localizedDescription }
    }

    /// 给今天打卡（「全部习惯」和搜索结果）。
    func applyToday(_ habit: HabitItem, commands: HabitCommands) {
        do { try commands.applyPrimaryAction(habit.id) } catch { actionError = error.localizedDescription }
    }

    /// 批量操作的结果：成功的用底部提示告知，失败的列出是哪些、为什么。
    func report(_ result: HabitCommands.BatchResult, of action: HabitCommands.BatchAction) {
        let text: String? = switch action {
        case .checkIn where result.done == 0: result.skipped > 0 ? String(localized: "选中的习惯都已经打过卡") : nil
        case .checkIn where result.skipped > 0: String(localized: "已为 \(result.done) 个习惯打卡，另有 \(result.skipped) 个已经打过")
        case .checkIn: String(localized: "已为 \(result.done) 个习惯打卡")
        case .archive: result.done > 0 ? String(localized: "已归档 \(result.done) 个习惯") : nil
        case .delete: result.done > 0 ? String(localized: "已删除 \(result.done) 个习惯") : nil
        }
        if let text { show(notice: text) }
        guard !result.failures.isEmpty else { return }
        let listed = result.failures.prefix(5).joined(separator: "\n") + (result.failures.count > 5 ? "\n…" : "")
        actionError = String(localized: "有 \(result.failures.count) 个习惯没有处理：") + "\n" + listed
    }
}

/// 多选时底部的批量操作栏，与任务页一致。打卡只作用于能打卡、还没完成的习惯。
struct HabitBatchBar: View {
    let habits: [HabitItem]
    let selection: Set<String>
    var onSelect: (Set<String>) -> Void = { _ in }
    var onCheckIn: ([HabitItem]) -> Void = { _ in }
    var onArchive: ([HabitItem]) -> Void = { _ in }
    var onDelete: () -> Void = {}
    var onCancel: () -> Void = {}

    var body: some View {
        let selected = habits.filter { selection.contains($0.id) }
        let checkable = selected.filter { $0.canApplyPrimaryAction && !$0.isCompleted }
        let allSelected = !habits.isEmpty && selected.count == habits.count
        HStack(spacing: 10) {
            Button(allSelected ? "全不选" : "全选") { onSelect(allSelected ? [] : Set(habits.map(\.id))) }
            Divider().frame(height: 18)
            Button(checkable.isEmpty ? "打卡" : "打卡 \(checkable.count)", systemImage: "checkmark") { onCheckIn(checkable) }
                .disabled(checkable.isEmpty)
                .help("已经完成的和今天不用打卡的会跳过；计量习惯各记录一次")
            Button(selected.isEmpty ? "归档" : "归档 \(selected.count)", systemImage: "archivebox") { onArchive(selected) }
                .disabled(selected.isEmpty)
            Button("删除", systemImage: "trash", role: .destructive, action: onDelete)
                .disabled(selected.isEmpty)
            Divider().frame(height: 18)
            Button("取消", action: onCancel)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 18)
        .frame(height: 44)
        .deadlinerGlass(in: Capsule())
        .padding(.bottom, 24)
    }
}

/// 习惯卡片：与任务卡片同样的 76 高、24 圆角；进度条显示目标完成比例。
struct HabitCard: View {
    let habit: HabitItem
    let category: CategoryItem?
    /// 今天不用打卡的原因，写在第二行；这时右上角显示周期。
    var reason: String?
    var selected: Bool?
    var onPrimaryAction: (() -> Void)?
    @Environment(\.palette) private var t
    @State private var hovering = false

    var body: some View {
        // 习惯的进度条始终用主题色，完成状态由左侧对勾表示（满格的 Secondary 色过重）。
        let colors = IndicatorStatus.undergo.colors(t)
        HStack(spacing: 10) {
            Button { onPrimaryAction?() } label: { actionIcon }
                .buttonStyle(.plain)
                .disabled(!habit.canApplyPrimaryAction || onPrimaryAction == nil)
                // 多选时点圆圈也是选中卡片。
                .allowsHitTesting(selected == nil)
                .accessibilityLabel(Text(verbatim: reason ?? HabitTexts.actionHelp(habit)))
                .accessibilityValue(Text(verbatim: habit.name))
                .help(reason ?? HabitTexts.actionHelp(habit))

            texts
        }
        .padding(.horizontal, MiuixCard.padX)
        .padding(.vertical, MiuixCard.padY)
        .frame(height: MiuixCard.height)
        .background {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    colors.base
                    colors.overlay
                    if habit.progress > 0 {
                        LinearGradient(colors: [colors.indicatorStart, colors.indicator], startPoint: .leading, endPoint: .trailing)
                            .frame(width: proxy.size.width * habit.progress)
                            .animation(.easeOut(duration: 0.5), value: habit.progress)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: MiuixRadius.card, style: .continuous))
        .opacity(habit.isDue ? 1 : 0.7)
        .overlay {
            if let selected {
                RoundedRectangle(cornerRadius: MiuixRadius.card, style: .continuous)
                    .strokeBorder(selected ? t.primary : t.onSurface.opacity(0.15), lineWidth: selected ? 2.5 : 1)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? t.primary : t.onSurfaceVariant)
                    .background(Circle().fill(t.cardBase).padding(2))
                    .padding(8)
            }
        }
        .shadow(color: .black.opacity(t.isDark ? 0 : (hovering ? 0.08 : 0.04)), radius: hovering ? 7 : 1, y: hovering ? 4 : 1)
        .offset(y: hovering ? -1 : 0)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .onHover { hovering = $0 }
    }

    /// 两行文字。窄卡片先保证名称：周期写短，再放不下就不显示（提示里有完整的）。
    @ViewBuilder
    private var texts: some View {
        if reason != nil || habit.isDue {
            let schedule = HabitTexts.schedule(habit)
            rows(ViewThatFits(in: .horizontal) {
                titleRow(schedule)
                titleRow(HabitTexts.shortSchedule(habit))
                titleRow(nil)
            }.help(schedule), reason: reason, short: reason.map { HabitTexts.shortReason(habit) ?? $0 })
        } else {
            // 没有传原因时，右上角是「今天不用打卡」的唯一说明：名称旁边放不下就移到第二行。
            let side = HabitTexts.side(habit)
            ViewThatFits(in: .horizontal) {
                rows(titleRow(side), reason: nil, short: nil)
                rows(titleRow(nil), reason: side.isEmpty ? nil : side, short: side.isEmpty ? nil : side)
            }
        }
    }

    private func rows(_ title: some View, reason: String?, short: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            title
            Spacer(minLength: 0)
            // 选哪种写法只看第一行。
            details(reason: reason, short: short).modifier(IdealWidth(0))
        }
    }

    /// 第一行：名称与周期。
    private func titleRow(_ side: String?) -> some View {
        HStack(spacing: 6) {
            Text(habit.name)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(t.onSurface)
                .lineLimit(1)
                .modifier(IdealWidth(90))
                .frame(maxWidth: .infinity, alignment: .leading)
            if let side {
                Text(side)
                    .font(.system(size: 12))
                    .foregroundStyle(t.onSurface.opacity(0.85))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        // 右上角留给多选的圆圈。
        .padding(.trailing, selected == nil ? 0 : 20)
    }

    private enum ChipStyle { case full, icon, none }

    /// 第二行：分类、进度、原因与备注。放不下时依次去掉备注、分类名称、分类图标，再省掉进度里的「本周」等范围；
    /// 最后不用打卡的只写原因，要打卡的只写进度（数字不截断，实在放不下写百分比）。完整内容在提示里。
    private func details(reason: String?, short: String?) -> some View {
        let full = HabitTexts.progress(habit), brief = HabitTexts.progress(habit, short: true)
        let all = [category?.name, full, reason, habit.note.isEmpty ? nil : habit.note].compactMap { $0 }.joined(separator: " · ")
        return ViewThatFits(in: .horizontal) {
            detailRow(full, reason: reason, note: habit.note)
            if reason == nil, !habit.note.isEmpty { detailRow(full, reason: nil, note: habit.note, chip: .icon) }
            if reason != nil, !habit.note.isEmpty { detailRow(full, reason: reason) }
            detailRow(full, reason: short)
            detailRow(full, reason: short, chip: .icon)
            detailRow(full, reason: short, chip: .none)
            detailRow(brief, reason: short, chip: .icon)
            detailRow(brief, reason: short, chip: .none)
            if let short {
                reasonOnly(short, size: 12, all: all)
                reasonOnly(short, size: 10.5, all: all)
                reasonOnly(short, size: 9, lines: 2, all: all)
            } else {
                pill(brief, size: 8.6)
                pill("\(habit.doneCount)/\(habit.targetCount)", size: 8.6)
                pill(HabitTexts.percent(habit))
            }
        }
        .help(all)
    }

    /// 分类名称至少留出一两个字、备注至少留出几个字，再窄就换下一种写法。
    private func detailRow(_ progress: String, reason: String?, note: String = "", chip: ChipStyle = .full) -> some View {
        HStack(spacing: 6) {
            if let category, chip != .none {
                CategoryChip(category: category, iconOnly: chip == .icon)
                    .modifier(IdealWidth(64, firm: true))
                    // 有备注时与备注平分空间，否则名称先占。
                    .layoutPriority(reason == nil && !note.isEmpty ? 0 : 1)
            }
            pill(progress)
            reasonText(reason, note: note)
        }
    }

    /// 只写原因：先缩小字号，最窄时折成两行，天数不能被截断。
    private func reasonOnly(_ text: String, size: CGFloat, lines: Int = 1, all: String) -> some View {
        Text(text)
            .font(.system(size: size))
            .foregroundStyle(t.onSurface)
            .lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 20)
            .accessibilityLabel(Text(verbatim: all))
    }

    private func pill(_ text: String, size: CGFloat = 11.5) -> some View {
        CountPill(text: text, size: size).accessibilityLabel(Text(verbatim: HabitTexts.progress(habit)))
    }

    /// 原因总是完整显示，后面的备注放不下时截断：先按「完整的原因 + 一小段备注」占好宽度，没有原因时备注至少占 40。
    private func reasonText(_ reason: String?, note: String) -> some View {
        HStack(spacing: 0) {
            if let reason { Text(reason).fixedSize() }
            if !note.isEmpty { Text(reason == nil ? note : " · \(note)").modifier(IdealWidth(reason == nil ? 40 : 60)).fixedSize() }
        }
            .hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                Text([reason, note.isEmpty ? nil : note].compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(reason == nil ? t.onSurfaceVariant : t.onSurface)
            }
            .font(.system(size: 12))
            .lineLimit(1)
    }

    @ViewBuilder
    private var actionIcon: some View {
        let enabled = habit.canApplyPrimaryAction
        if habit.actionKind == .addQuantity && !habit.isCompleted {
            Text("+\(habit.actionAmount)")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(enabled ? Color.white : t.onSurfaceVariant)
                .fixedSize()
                .padding(.horizontal, 5)
                .frame(minWidth: 30, minHeight: 22)
                .background(enabled ? t.primary : t.onSurfaceVariant.opacity(0.2), in: Capsule())
        } else {
            Image(systemName: habit.isCompleted ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 21))
                .foregroundStyle(habit.isCompleted ? t.completedCheck : t.onSurfaceVariant.opacity(enabled ? 0.9 : 0.35))
        }
    }
}

/// 完成度圆环。
struct ProgressRing: View {
    let fraction: Double
    var size: CGFloat = 92
    @Environment(\.palette) private var t

    var body: some View {
        // 线宽收在 size 之内（inset 半个线宽），不画到外面贴边或压住旁边的文字。
        ZStack {
            Circle().inset(by: 3.5).stroke(t.segmentedBg, lineWidth: 7)
            Circle().inset(by: 3.5)
                .trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(t.primary, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.5), value: fraction)
            Text("\(Int((fraction * 100).rounded()))%")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(t.onSurface)
        }
        .frame(width: size, height: size)
    }
}

/// 一周日期条中的一天：星期、日期，以及当天完成度的小圆环。
private struct WeekDayCell: View {
    let day: HabitDay
    let selected: Bool
    var action: () -> Void
    @Environment(\.palette) private var t

    var body: some View {
        let today = HabitDates.isToday(day.date)
        Button(action: action) {
            VStack(spacing: 6) {
                Text(HabitDates.weekday(day.date))
                    .font(.system(size: 11.5, weight: today ? .semibold : .regular))
                    .foregroundStyle(today ? t.primary : t.onSurfaceVariant)
                ZStack {
                    Circle().fill(selected ? t.primary : Color.clear)
                    Circle()
                        .trim(from: 0, to: selected ? 0 : day.fraction)
                        .stroke(t.primary.opacity(0.7), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(HabitDates.dayOfMonth(day.date))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(selected ? .white : t.onSurface)
                }
                .frame(width: 36, height: 36)
            }
            .frame(width: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 习惯日期（`yyyy-MM-dd`，本地日期）的显示。
enum HabitDates {
    private static let parser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // 应用开着时系统时区可能会变。
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// 当天的零点。有的地区在零点拨快时钟，那天没有零点，取当天的第一个时刻。
    static func date(_ raw: String) -> Date? { parser.date(from: raw) ?? CoreDates.parseLocal(raw + "T00:00") }
    static func string(_ date: Date) -> String { parser.string(from: date) }
    static func isToday(_ raw: String) -> Bool { raw == string(Date()) }

    static func weekday(_ raw: String) -> String {
        guard let date = date(raw) else { return "" }
        return [String(localized: "周日"), String(localized: "周一"), String(localized: "周二"), String(localized: "周三"), String(localized: "周四"), String(localized: "周五"), String(localized: "周六")][Calendar.current.component(.weekday, from: date) - 1]
    }

    static func dayOfMonth(_ raw: String) -> String {
        guard let date = date(raw) else { return "" }
        return String(Calendar.current.component(.day, from: date))
    }

    static func monthDay(_ raw: String) -> String {
        guard let date = date(raw) else { return raw }
        let calendar = Calendar.current
        return String(localized: "\(calendar.component(.month, from: date))月\(calendar.component(.day, from: date))日")
    }
}
