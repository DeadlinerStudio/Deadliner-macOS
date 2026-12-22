import SwiftUI

/// 与系统分组表单一致的尺寸。
enum FocusBlockLayout {
    static let radius: CGFloat = 12
    static let inset: CGFloat = 10
    static let spacing: CGFloat = 22
}

extension View {
    /// 分组块的底色。一块由多行拼成时，只有第一行和最后一行有圆角。
    func focusBlockBackground(top: Bool = true, bottom: Bool = true) -> some View {
        let (top, bottom) = (top ? FocusBlockLayout.radius : 0, bottom ? FocusBlockLayout.radius : 0)
        let shape = UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom,
                                           topTrailingRadius: top, style: .continuous)
        return background(.quinary.opacity(0.6)).clipShape(shape).contentShape(shape)
    }
}

/// 与系统分组表单外观相同的一块：标题在块外，右侧可以放控件。
struct FocusBlock<Trailing: View, Content: View>: View {
    var title: String?
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack(spacing: 12) {
                    Text(verbatim: title).font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    trailing
                }
                .padding(.horizontal, FocusBlockLayout.inset)
            }
            VStack(spacing: 0) { content }
                .frame(maxWidth: .infinity)
                .focusBlockBackground()
        }
    }
}

extension FocusBlock where Trailing == EmptyView {
    init(title: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, trailing: { EmptyView() }, content: content)
    }
}

/// 块里可以点的一行：悬停和按下时底色稍深。
struct FocusRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: Configuration
        @State private var hovering = false
        @Environment(\.palette) private var t

        var body: some View {
            configuration.label
                .padding(.horizontal, FocusBlockLayout.inset)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(t.onSurface.opacity(configuration.isPressed ? 0.10 : hovering ? 0.05 : 0))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// 任务与习惯的图标和颜色，专注页各处一致。
struct FocusTargetIcon: View {
    let isHabit: Bool
    @Environment(\.palette) private var t

    static func color(isHabit: Bool, _ t: DeadlinerPalette) -> Color { isHabit ? Color(hex: 0x10B981) : t.primary }

    var body: some View {
        Image(systemName: isHabit ? "target" : "checklist")
            .foregroundStyle(Self.color(isHabit: isHabit, t))
            .frame(width: 18)
            .accessibilityLabel(isHabit ? "习惯" : "任务")
    }
}

/// 累计专注里任务和习惯各占多少。
struct FocusSplitRow: View {
    let summary: FocusStore.Summary
    @Environment(\.palette) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("累计专注").foregroundStyle(t.onSurfaceVariant)
                Spacer(minLength: 8)
                part(isHabit: false, seconds: summary.taskSeconds)
                Text(verbatim: "·").foregroundStyle(t.onSurfaceVariant)
                part(isHabit: true, seconds: summary.habitSeconds)
            }
            .font(.callout)
            .lineLimit(1)
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach([false, true], id: \.self) { isHabit in
                        let seconds = isHabit ? summary.habitSeconds : summary.taskSeconds
                        if seconds > 0 {
                            FocusTargetIcon.color(isHabit: isHabit, t)
                                .frame(width: max(4, (proxy.size.width - 2) * CGFloat(seconds) / CGFloat(max(1, summary.totalSeconds))))
                        }
                    }
                }
                .frame(width: proxy.size.width, alignment: .leading)
                .clipShape(Capsule())
            }
            .frame(height: 8)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 6)
    }

    private func part(isHabit: Bool, seconds: Int) -> some View {
        HStack(spacing: 5) {
            Circle().fill(FocusTargetIcon.color(isHabit: isHabit, t)).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(isHabit ? "习惯 \(FocusTexts.duration(seconds))" : "任务 \(FocusTexts.duration(seconds))").monospacedDigit()
        }
    }
}

/// 时间投入：全部时间里每个任务、习惯或分类的时长、占比和次数。点任务或习惯打开它自己的专注历史。
struct FocusAllocationBlock: View {
    let allocation: FocusStore.Allocation
    var onOpen: (FocusRoute) -> Void = { _ in }
    @State private var byCategory = false
    @State private var showsAll = false
    @Environment(\.palette) private var t
    private static let collapsedCount = 5

    init(allocation: FocusStore.Allocation, byCategory: Bool = false, showsAll: Bool = false, onOpen: @escaping (FocusRoute) -> Void = { _ in }) {
        self.allocation = allocation
        self.onOpen = onOpen
        _byCategory = State(initialValue: byCategory)
        _showsAll = State(initialValue: showsAll)
    }

    var body: some View {
        let items = byCategory ? allocation.categories : allocation.targets
        FocusBlock(title: String(localized: "时间投入")) {
            Picker("统计方式", selection: $byCategory) {
                Text("按目标").tag(false)
                Text("按分类").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        } content: {
            // 目标可能有几百个，展开后也只建看得见的行。
            LazyVStack(spacing: 0) {
                ForEach(showsAll ? items : Array(items.prefix(Self.collapsedCount))) { item in
                    if item.id != items.first?.id { Divider().padding(.horizontal, FocusBlockLayout.inset) }
                    if let target = item.target {
                        Button { onOpen(.history(target, title: item.title)) } label: { row(item) }
                            .buttonStyle(FocusRowButtonStyle())
                            .help("查看它的全部专注记录")
                    } else {
                        row(item).padding(.horizontal, FocusBlockLayout.inset).padding(.vertical, 8)
                    }
                }
                if items.count > Self.collapsedCount {
                    Divider().padding(.horizontal, FocusBlockLayout.inset)
                    Button { showsAll.toggle() } label: {
                        Text(showsAll ? "收起" : "查看全部 \(items.count) 项").foregroundStyle(t.primary).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(FocusRowButtonStyle())
                }
            }
        }
        .onChange(of: byCategory) { showsAll = false }
    }

    private func row(_ item: FocusStore.Allocation.Item) -> some View {
        let color = color(item)
        return HStack(spacing: 10) {
            if let target = item.target {
                FocusTargetIcon(isHabit: target.isHabit)
            } else {
                Image(systemName: item.category.map { CategoryIcons.symbol(for: $0.iconKey) } ?? "tray")
                    .foregroundStyle(color)
                    .frame(width: 18)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: item.title.isEmpty ? String(localized: "（未命名）") : item.title).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(FocusTexts.duration(item.seconds)).font(.callout.weight(.semibold)).monospacedDigit().fixedSize()
                }
                GeometryReader { proxy in
                    Capsule().fill(t.onSurface.opacity(0.08))
                        .overlay(alignment: .leading) {
                            Capsule().fill(color)
                                .frame(width: max(5, proxy.size.width * CGFloat(item.seconds) / CGFloat(max(1, allocation.totalSeconds))))
                        }
                }
                .frame(height: 5)
                .accessibilityHidden(true)
                Text([FocusTexts.counted(FocusTexts.share(item.seconds, of: allocation.totalSeconds), item.count),
                      item.isDeleted ? FocusStore.TargetStatus.deleted.title : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(t.onSurfaceVariant)
            }
            if item.target != nil { FocusChevron() }
        }
    }

    private func color(_ item: FocusStore.Allocation.Item) -> Color {
        if let target = item.target { return FocusTargetIcon.color(isHabit: target.isHabit, t) }
        return item.category.flatMap { Color(hexString: $0.colorHex) } ?? t.abandoned
    }
}

/// 行尾的箭头：表示点开后还有内容。
struct FocusChevron: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
    }
}
