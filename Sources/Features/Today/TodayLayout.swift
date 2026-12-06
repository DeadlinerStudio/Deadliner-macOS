import SwiftUI

/// 「今天」页上一个模块的位置：本来在哪一栏、栏内的先后，以及能不能挪到另一栏。
struct TodayBlock: Equatable {
    enum Column { case main, side }
    var home: Column
    /// 栏内按它从小到大排列；窄窗口只有一栏时也按它排列。
    var rank: Double
    /// 两栏高度相差较大时可以挪到另一栏的末尾（任务分组、灵感、Lifi）。
    var movable = false
    /// 任务分组之间的间距小一些。
    var isGroup = false
}

private struct TodayBlockKey: LayoutValueKey {
    static let defaultValue = TodayBlock(home: .main, rank: 0)
}

extension View {
    func todayBlock(_ block: TodayBlock) -> some View {
        layoutValue(key: TodayBlockKey.self, value: block)
    }
}

/// 「今天」页的分栏。宽窗口两栏：任务在左（宽），日程、习惯等在右（`sideWidth`）。
/// 两栏高度相差超过 `tolerance` 时，从长的一栏末尾开始，把可以挪动的模块挪到短的一栏末尾，
/// 直到再挪反而更不平衡为止（左边长时挪「尚未开始」「今天已完成」等任务分组，右边长时挪灵感与 Lifi）。
/// 窄窗口一栏，按 `rank` 上下排列。
struct TodayColumns: Layout {
    var twoColumns: Bool
    var sideWidth: CGFloat
    var columnSpacing: CGFloat = 28
    var spacing: CGFloat = 22
    var groupSpacing: CGFloat = 16
    var tolerance: CGFloat = 120

    struct Placement {
        var index: Int
        var origin: CGPoint
        var size: CGSize
    }

    // 不缓存：模块内部变化（收起分组、Lifi 回复逐字出现）时高度会变，每次重新量。
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? (twoColumns ? sideWidth * 3 : sideWidth)
        let placements = arrange(subviews, width: width)
        let height = placements.map { $0.origin.y + $0.size.height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for placement in arrange(subviews, width: bounds.width) {
            subviews[placement.index].place(at: CGPoint(x: bounds.minX + placement.origin.x, y: bounds.minY + placement.origin.y),
                                            anchor: .topLeading,
                                            proposal: ProposedViewSize(placement.size))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Placement] {
        let blocks = subviews.map { $0[TodayBlockKey.self] }
        let mainWidth = twoColumns ? max(0, width - sideWidth - columnSpacing) : width
        var heights: [Int: [Bool: CGFloat]] = [:]
        func height(_ index: Int, onSide: Bool) -> CGFloat {
            if let known = heights[index]?[onSide] { return known }
            let value = subviews[index].sizeThatFits(ProposedViewSize(width: onSide ? sideWidth : mainWidth, height: nil)).height
            heights[index, default: [:]][onSide] = value
            return value
        }

        var onSide = blocks.map { twoColumns && $0.home == .side }
        func column(_ side: Bool) -> [Int] {
            subviews.indices.filter { onSide[$0] == side && height($0, onSide: side) > 0 }.sorted { blocks[$0].rank < blocks[$1].rank }
        }
        func columnHeight(_ side: Bool) -> CGFloat {
            var total: CGFloat = 0
            var previous: Int?
            for index in column(side) {
                if let previous { total += gap(blocks[previous], blocks[index]) }
                total += height(index, onSide: side)
                previous = index
            }
            return total
        }

        if twoColumns {
            var difference = columnHeight(false) - columnHeight(true)
            if abs(difference) > tolerance {
                // 只朝一个方向挪：长的一栏 → 短的一栏。
                let fromSide = difference < 0
                while true {
                    let candidates = column(fromSide).filter { blocks[$0].movable }
                    guard let pick = candidates.max(by: { blocks[$0].rank < blocks[$1].rank }) else { break }
                    // 左栏至少留一个任务分组。
                    if !fromSide && blocks[pick].isGroup && column(false).filter({ blocks[$0].isGroup }).count <= 1 { break }
                    onSide[pick].toggle()
                    let next = columnHeight(false) - columnHeight(true)
                    if abs(next) < abs(difference) {
                        difference = next
                    } else {
                        onSide[pick].toggle()
                        break
                    }
                }
            }
        }

        var placements: [Placement] = []
        for side in twoColumns ? [false, true] : [false] {
            let x = side ? mainWidth + columnSpacing : 0
            let columnWidth = side ? sideWidth : mainWidth
            var y: CGFloat = 0
            var previous: Int?
            for index in column(side) {
                if let previous { y += gap(blocks[previous], blocks[index]) }
                let h = height(index, onSide: side)
                placements.append(Placement(index: index, origin: CGPoint(x: x, y: y), size: CGSize(width: columnWidth, height: h)))
                y += h
                previous = index
            }
        }
        // 高度为 0 的模块（没有内容）也要放置，避免残留在旧位置。
        for index in subviews.indices where !placements.contains(where: { $0.index == index }) {
            placements.append(Placement(index: index, origin: .zero, size: .zero))
        }
        return placements
    }

    private func gap(_ a: TodayBlock, _ b: TodayBlock) -> CGFloat {
        a.isGroup && b.isGroup ? groupSpacing : spacing
    }
}

/// 任务卡片网格：最多 `maxColumns` 列，每张卡片至少 `TodayContent.minCardWidth` 宽；
/// 挪到较窄的右栏时自动变成一列。
struct TodayCardGrid: Layout {
    var maxColumns: Int
    var spacing: CGFloat = MiuixCard.gap

    static func columns(width: CGFloat, maxColumns: Int) -> Int {
        let fitting = Int((width + MiuixCard.gap) / (TodayContent.minCardWidth + MiuixCard.gap))
        return max(1, min(maxColumns, fitting))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? TodayContent.minCardWidth
        let rows = self.rows(subviews, width: width)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let count = Self.columns(width: bounds.width, maxColumns: maxColumns)
        let cellWidth = (bounds.width - spacing * CGFloat(count - 1)) / CGFloat(count)
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            for (column, index) in row.indices.enumerated() {
                subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(column) * (cellWidth + spacing), y: y),
                                      anchor: .topLeading,
                                      proposal: ProposedViewSize(width: cellWidth, height: row.height))
            }
            y += row.height + spacing
        }
    }

    private func rows(_ subviews: Subviews, width: CGFloat) -> [(indices: [Int], height: CGFloat)] {
        let count = Self.columns(width: width, maxColumns: maxColumns)
        let cellWidth = (width - spacing * CGFloat(count - 1)) / CGFloat(count)
        return stride(from: 0, to: subviews.count, by: count).map { start in
            let indices = Array(start..<min(start + count, subviews.count))
            let height = indices.map { subviews[$0].sizeThatFits(ProposedViewSize(width: cellWidth, height: nil)).height }.max() ?? 0
            return (indices, height)
        }
    }
}
