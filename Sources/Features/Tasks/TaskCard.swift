import AppKit
import SwiftUI

/// 任务卡片：76 高、28 圆角；纯色底 + 状态色浅层 + 剩余时间渐变进度（色块与 Android 一致）。
/// 第一行 星标 / 标题 / 分类 / 剩余时间，第二行 子任务进度 / 备注（没有备注时保留空行，标题位置固定）。
/// 不显示勾选框：完成等操作在悬停按钮、右键菜单与编辑器中。
struct TaskCard: View {
    /// 卡片上的操作；为 nil 时卡片只读（截图测试使用）。
    struct Actions {
        var toggleComplete: () -> Void
        var open: () -> Void
        var toggleStar: () -> Void
        var toggleGiveUp: () -> Void
        var archive: () -> Void
        var unarchive: () -> Void = {}
        var delete: () -> Void
        /// 延期：数量与单位（true 为小时）；「自定义…」打开延期窗口。
        var postpone: (Int, Bool) -> Void = { _, _ in }
        var postponeCustom: () -> Void = {}
        /// 选中 / 取消选中；只有能多选的任务页提供，其他页面不显示「选择」。
        var select: (() -> Void)? = nil
        /// 保留 v1 完整任务链接，另提供 Android v6 兼容草案。
        var share: () -> Void = {}
        var shareAndroid: (() -> Void)? = nil
        /// 查看详情；点按卡片时打开详情还是编辑窗口由任务页决定（`tap`）。
        var detail: (() -> Void)? = nil
        var tap: (() -> Void)? = nil
        /// 打开「添加到日历」（只有有截止时间的任务）。
        var addToCalendar: (() -> Void)? = nil
    }

    let task: TaskItem
    let category: CategoryItem?
    let now: Date
    var actions: Actions?
    /// 多选时是否选中；nil 表示不在多选状态。
    var selected: Bool?
    @AppStorage(TaskDisplaySettings.forwardProgressKey) private var forwardProgress = false
    @AppStorage(TaskDisplaySettings.detailedRemainingKey) private var detailedRemaining = true
    @Environment(\.palette) private var t
    @State private var hovering = false
    @State private var confirmAndroidShare = false

    var body: some View {
        let status = TaskStatus.indicator(task, now: now)
        let colors = status.colors(t)
        let progress = TaskStatus.displayedProgress(task, now: now, forward: forwardProgress)
        let remaining = TaskStatus.remainingText(task, now: now, detailed: detailedRemaining)
        let short = TaskStatus.shortRemainingText(task, now: now)

        // 窄卡片先保证标题：分类只留图标，再把时间写短，再把分类图标、星标依次移到第二行。
        ViewThatFits(in: .horizontal) {
            rows(status, remaining, remaining, chip: .full)
            rows(status, remaining, remaining, chip: .icon)
            rows(status, short, remaining, chip: .icon)
            rows(status, short, remaining, chip: .below)
            rows(status, short, remaining, chip: .below, starBelow: true)
        }
        .padding(.horizontal, MiuixCard.padX)
        .padding(.vertical, MiuixCard.padY)
        .frame(height: MiuixCard.height)
        .background { CardBackground(taskId: task.id, colors: colors, sweepFrom: IndicatorStatus.undergo.colors(t), progress: progress, forward: forwardProgress) }
        .overlay(alignment: .bottomTrailing) {
            if let actions, hovering, selected == nil { hoverActions(actions) }
        }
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
        .clipShape(RoundedRectangle(cornerRadius: MiuixRadius.card, style: .continuous))
        .shadow(color: .black.opacity(t.isDark ? 0 : (hovering ? 0.08 : 0.04)), radius: hovering ? 7 : 1, y: hovering ? 4 : 1)
        .offset(y: hovering ? -1 : 0)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .onHover { hovering = $0 }
        .contentShape(RoundedRectangle(cornerRadius: MiuixRadius.card, style: .continuous))
        .modifier(CardActivation(title: task.title, selected: selected, open: actions?.tap ?? actions?.open, select: actions?.select))
        .accessibilityActions {
            if let actions, selected == nil {
                if canToggleComplete {
                    Button(task.isCompleted ? "取消完成" : "标记完成", action: actions.toggleComplete)
                }
                Button("编辑", action: actions.open)
                Button(task.isStarred ? "取消标星" : "标星", action: actions.toggleStar)
                if let select = actions.select { Button("选择", action: select) }
            }
        }
        .contextMenu {
            if let actions {
                Button(task.isCompleted ? "取消完成" : "标记完成", systemImage: task.isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle",
                       action: actions.toggleComplete)
                    .disabled(!canToggleComplete)
                menu(actions)
            }
        }
        .confirmAndroidLink($confirmAndroidShare) { actions?.shareAndroid?() }
    }

    /// 分类标签的写法：图标加名称、只有图标、只有图标并移到第二行。
    private enum ChipStyle { case full, icon, below }

    private func rows(_ status: IndicatorStatus, _ time: String, _ fullTime: String, chip: ChipStyle, starBelow: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            titleRow(status, time, fullTime, chip: chip, star: !starBelow)
                .frame(minHeight: 24)
            HStack(spacing: 6) {
                if starBelow, task.isStarred { star(status).font(.caption) }
                // 高度按备注一行算，标题位置与其他卡片一致。
                if chip == .below, let category { CategoryChip(category: category, iconOnly: true).frame(height: 13) }
                if task.subtaskTotal > 0 { CountPill(text: "\(task.subtaskDone)/\(task.subtaskTotal)") }
                Text(task.note.isEmpty ? "\u{00A0}" : task.note)
                    .font(.caption)
                    .foregroundStyle(t.onSurfaceVariant)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // 选哪种写法只看第一行。
            .modifier(IdealWidth(0))
        }
    }

    private func star(_ status: IndicatorStatus) -> some View {
        Image(systemName: "star.fill").foregroundStyle(status.solid(t))
    }

    /// 第一行：星标、标题、分类、剩余时间。标题至少留出一两个字，越窄要求越低。
    private func titleRow(_ status: IndicatorStatus, _ time: String, _ fullTime: String, chip: ChipStyle, star showsStar: Bool) -> some View {
        HStack(spacing: 8) {
            if showsStar, task.isStarred { star(status).font(.title3) }
            Text(task.title)
                .font(.title3.weight(.bold))
                .foregroundStyle(t.onSurface.opacity(task.isCompleted || task.isAbandoned ? 0.6 : 1))
                .lineLimit(1)
                .truncationMode(.tail)
                .modifier(IdealWidth(chip == .full ? 90 : chip == .icon ? 60 : 40))
            Spacer(minLength: 0)
            if let category, chip != .below {
                CategoryChip(category: category, iconOnly: chip == .icon).modifier(IdealWidth(48))
            }
            if time == fullTime { timeText(time) } else { timeText(time).help(fullTime).accessibilityLabel(Text(verbatim: fullTime)) }
        }
    }

    @ViewBuilder
    private func timeText(_ text: String) -> some View {
        if !text.isEmpty {
            Text(text)
                .font(.caption)
                .foregroundStyle(t.onSurface.opacity(0.8))
                .lineLimit(1)
                .fixedSize()
        }
    }

    /// 已放弃、已归档的任务不能直接完成或取消完成。
    private var canToggleComplete: Bool { TaskCommands.canApply(.markComplete, to: task.state) }

    /// 悬停时浮在右下角的玻璃按钮：完成 / 取消完成，以及「更多」菜单（与右键菜单相同），不占用卡片布局。
    private func hoverActions(_ actions: Actions) -> some View {
        HStack(spacing: 6) {
            if canToggleComplete {
                // 窄卡片放不下文字时只显示图标，提示里仍有完整说明。
                ViewThatFits(in: .horizontal) {
                    completeButton(actions).labelStyle(.titleAndIcon)
                    completeButton(actions).labelStyle(.iconOnly)
                }
            }
            Menu { menu(actions) } label: {
                Image(systemName: "ellipsis")
                    .font(.caption.weight(.bold))
                    .frame(width: 28, height: 24)
                    .deadlinerGlass(in: Capsule(), interactive: true)
                    .contentShape(Capsule())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("更多操作")
            .help("更多操作")
        }
        .foregroundStyle(t.onSurface)
        .padding(.trailing, 12)
        .padding(.bottom, 8)
        .transition(.opacity)
    }

    private func completeButton(_ actions: Actions) -> some View {
        Button(action: actions.toggleComplete) {
            Label(task.isCompleted ? "取消完成" : "完成", systemImage: task.isCompleted ? "arrow.uturn.backward" : "checkmark")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .deadlinerGlass(in: Capsule(), interactive: true)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(task.isCompleted ? "取消完成" : "标记完成")
    }

    @ViewBuilder
    private func menu(_ actions: Actions) -> some View {
        if let detail = actions.detail { Button("查看详情", systemImage: "doc.text.magnifyingglass", action: detail) }
        Button("编辑", systemImage: "pencil", action: actions.open)
        Button(task.isStarred ? "取消标星" : "标星", systemImage: task.isStarred ? "star.slash" : "star", action: actions.toggleStar)
        if task.state == .active { FocusStartMenu(target: .init(id: task.id, isHabit: false)) }
        TaskStateMenu(task: task, actions: actions)
        Button("复制分享链接", systemImage: "link", action: actions.share)
        if actions.shareAndroid != nil {
            Button("复制 Android v6 链接…", systemImage: "link.badge.plus") { confirmAndroidShare = true }
                .disabled(task.dueAt == nil)
        }
        if let addToCalendar = actions.addToCalendar, task.dueAt != nil {
            Button("添加到日历…", systemImage: "calendar.badge.plus", action: addToCalendar)
        }
        Divider()
        if let select = actions.select { Button("选择", systemImage: "checkmark.circle", action: select) }
        Button("删除", systemImage: "trash", role: .destructive, action: actions.delete)
    }
}

/// 由任务状态决定的菜单项：延期、放弃、归档。卡片菜单与任务详情的「更多操作」共用，两处规则相同。
struct TaskStateMenu: View {
    let task: TaskItem
    let actions: TaskCard.Actions

    var body: some View {
        if task.state == .active, task.dueAt != nil {
            Menu("延期", systemImage: "calendar.badge.clock") {
                ForEach(TaskDisplaySettings.postponeOptions, id: \.title) { option in
                    Button(option.title) { actions.postpone(option.amount, option.hours) }
                }
                Divider()
                Button("自定义…", action: actions.postponeCustom)
            }
        }
        if TaskCommands.canApply(.markGiveUp, to: task.state) {
            Button(task.isAbandoned ? "取消放弃" : "放弃", systemImage: task.isAbandoned ? "arrow.uturn.backward" : "nosign", action: actions.toggleGiveUp)
        }
        if task.isArchived {
            Button("取消归档", systemImage: "arrow.uturn.backward", action: actions.unarchive)
        } else {
            let canArchive = TaskCommands.canApply(.markArchive, to: task.state)
            Button(canArchive ? "归档" : "归档（需先完成或放弃）", systemImage: "archivebox", action: actions.archive)
                .disabled(!canArchive)
        }
    }
}

/// 卡片背景：底色、状态色浅层、从左到右的剩余时间渐变。
///
/// 进度条不跟随数值做隐式动画（否则卡片换位置时色块会从旧位置飘过来）。
/// 只在三种情况下在卡片当前位置重新播放进度动画（`CardSweep`）：第一次打开、从其他页面切到任务页
/// （所有卡片），以及编辑并保存了某个任务（只有这一张）。其余刷新（取消编辑、专注结束、同步、切换排列、
/// 滚动出现）都只静默更新进度。
private struct CardBackground: View {
    let taskId: String
    let colors: IndicatorStatus.Colors
    let sweepFrom: IndicatorStatus.Colors
    let progress: Double
    var forward = false
    @Environment(\.cardSweep) private var sweep

    var body: some View {
        ZStack(alignment: .leading) {
            colors.base
            colors.overlay
            if progress > 0 {
                let key = sweep.key(for: taskId)
                SweepBar(token: "\(taskId)#\(key)", colors: colors, sweepFrom: sweepFrom, progress: progress, forward: forward)
                    // 新的 key 就是新的色块：不在新旧位置之间插值，也不做淡入淡出。
                    .id(key)
                    .transition(.identity)
            }
        }
    }
}

/// 一次性的进度色块：出现时为满格（「进行中」的颜色），排好位置后缩回当前进度并过渡到当前状态色。
/// 正向进度条（随时间增长）时反过来：从零开始向右增长到当前进度。
private struct SweepBar: View {
    /// 任务与动画轮次；同一轮已经播放过的（例如滚动后重新出现、切换排列）不再播放。
    let token: String
    let colors: IndicatorStatus.Colors
    let sweepFrom: IndicatorStatus.Colors
    let progress: Double
    var forward = false
    @State private var sweeping = true

    var body: some View {
        ZStack {
            gradient(sweepFrom)
            gradient(colors).opacity(sweeping ? 0 : 1)
        }
        .scaleEffect(x: sweeping ? (forward ? 0.001 : 1) : progress, y: 1, anchor: .leading)
        .onAppear {
            guard CardSweep.played.insert(token).inserted else {
                sweeping = false
                return
            }
            // 等卡片在当前位置排好之后再开始动画，否则位置变化会被一起动画化。
            DispatchQueue.main.async {
                withAnimation(.easeInOut(duration: 0.8)) { sweeping = false }
            }
        }
    }

    private func gradient(_ c: IndicatorStatus.Colors) -> some View {
        LinearGradient(colors: [c.indicatorStart, c.indicator], startPoint: .leading, endPoint: .trailing)
    }
}

/// 进度动画的轮次：`generation` 在第一次打开和切到任务页时加一（所有卡片），
/// `edited` 记录每个任务被编辑保存的次数（只有那一张）。
struct CardSweep: Equatable {
    var generation = 0
    var edited: [String: Int] = [:]

    func key(for taskId: String) -> String { "\(generation)-\(edited[taskId] ?? 0)" }

    /// 已经播放过的「任务#轮次」。
    @MainActor static var played: Set<String> = []
}

extension EnvironmentValues {
    @Entry var cardSweep = CardSweep()
}
