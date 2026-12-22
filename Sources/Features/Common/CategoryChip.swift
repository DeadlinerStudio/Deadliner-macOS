import SwiftUI

/// 手机端共享的分类图标语义 ID → SF Symbols。
enum CategoryIcons {
    static let symbols: [String: String] = [
        "folder": "folder", "inbox_tray": "tray", "briefcase": "briefcase", "office_building": "building.2",
        "book": "book", "education": "graduationcap", "edit": "pencil", "home": "house",
        "shopping": "cart", "dining": "fork.knife", "coffee": "cup.and.saucer", "health": "heart",
        "medical": "stethoscope", "running": "figure.run", "fitness": "dumbbell", "payment_card": "creditcard",
        "cash": "banknote", "analytics": "chart.bar", "group": "person.3", "family": "figure.2.and.child.holdinghands",
        "creativity": "paintpalette", "camera": "camera", "music": "music.note", "reading": "book.closed",
        "inspiration": "sparkles", "calendar": "calendar", "time": "clock", "flag": "flag",
        "idea": "lightbulb", "travel": "globe", "flight": "airplane", "gaming": "gamecontroller",
        "tools": "wrench.and.screwdriver", "construction": "hammer", "nature": "leaf", "tag": "tag",
    ]

    static func symbol(for key: String) -> String { symbols[key] ?? "folder" }
}

/// 分类小标签：图标 + 名称，使用分类色的浅色底（对齐安卓卡片元数据行，最宽 128）。
struct CategoryChip: View {
    let category: CategoryItem
    /// 窄卡片里只留图标，名称放进提示。
    var iconOnly = false
    @Environment(\.palette) private var t

    var body: some View {
        if iconOnly { chip.help(category.name) } else { chip }
    }

    private var chip: some View {
        let color = Color(hexString: category.colorHex) ?? t.primary
        return HStack(spacing: 4) {
            Image(systemName: CategoryIcons.symbol(for: category.iconKey))
                .font(.system(size: 10, weight: .semibold))
            if !iconOnly {
                Text(category.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .frame(height: 20)
        .background(color.opacity(t.isDark ? 0.22 : 0.14), in: RoundedRectangle(cornerRadius: 10))
        .modifier(MaxWidth(128))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: category.name))
    }
}

/// 只限制最大宽度、按内容收缩（`.frame(maxWidth:)` 在 HStack 里会撑满到上限）。
struct MaxWidth: ViewModifier {
    let limit: CGFloat
    init(_ limit: CGFloat) { self.limit = limit }

    func body(content: Content) -> some View {
        MaxWidthLayout(limit: limit) { content }
    }
}

private struct MaxWidthLayout: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let width = min(proposal.width ?? limit, limit)
        return child.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// 给 `ViewThatFits` 用：能截断的文字最多按 `limit` 计算所需宽度，短的按实际宽度；排版时仍可以更宽或更窄，
/// `firm` 时不会比这个宽度更窄。
struct IdealWidth: ViewModifier {
    let limit: CGFloat
    let firm: Bool
    init(_ limit: CGFloat, firm: Bool = false) { self.limit = limit; self.firm = firm }

    func body(content: Content) -> some View {
        IdealWidthLayout(limit: limit, firm: firm) { content }
    }
}

private struct IdealWidthLayout: Layout {
    let limit: CGFloat
    let firm: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        var proposal = proposal
        if firm, let width = proposal.width { proposal.width = max(width, min(child.sizeThatFits(.unspecified).width, limit)) }
        var size = child.sizeThatFits(proposal)
        if proposal.width == nil { size.width = min(size.width, limit) }
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// 一行文字，放不下时缩小字号；行高仍按原字号算，同一排的数字和格子保持对齐。字体在外层设置。
struct ShrinkToLine: ViewModifier {
    let scale: CGFloat
    var alignment = Alignment.leading

    func body(content: Content) -> some View {
        ZStack(alignment: alignment) {
            Text(verbatim: " ").hidden()
            // 只按宽度缩小：网格会把高度平分给各行，按高度算会把大字号误缩小。
            content.lineLimit(1).minimumScaleFactor(scale).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 小胶囊（子任务进度、打卡次数等）。
struct CountPill: View {
    let text: String
    var size: CGFloat = 11.5
    @Environment(\.palette) private var t

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(t.onSurfaceVariant)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: 20)
            .background((t.isDark ? Color.white : Color.black).opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            .fixedSize()
    }
}
