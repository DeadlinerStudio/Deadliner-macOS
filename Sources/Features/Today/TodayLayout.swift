import SwiftUI

/// 「今天」页两栏的平衡：任务固定在左栏，日程、习惯固定在右栏；
/// 只有灵感与 Lifi（附加内容，放在哪一栏都不影响阅读顺序）会在右栏明显更长时，从末尾开始挪到左栏底部。
enum TodayBalance {
    /// 右栏比左栏长出这么多才开始挪。
    static let threshold: CGFloat = 120
    /// 防抖：换一种放法要让两栏的差距至少缩小这么多，避免内容稍有变化就来回跳。
    static let margin: CGFloat = 60

    /// 右栏末尾有几个模块放到左栏底部。`main`、`side` 是两栏各自固定内容的高度，
    /// `extras` 是右栏末尾可以挪动的模块（灵感、Lifi）按顺序的高度，`current` 是现在挪过去的个数。
    static func moved(current: Int, main: CGFloat, side: CGFloat, extras: [CGFloat], gap: CGFloat = 22) -> Int {
        guard main > 0, !extras.isEmpty else { return 0 }
        func difference(_ count: Int) -> CGFloat {
            let split = extras.count - count
            let kept = extras[..<split].reduce(0) { $0 + gap + $1 }
            let moved = extras[split...].reduce(0) { $0 + gap + $1 }
            return (main + moved) - (side + kept)   // 正数：左栏更长
        }
        let current = min(max(0, current), extras.count)
        let best = (0...extras.count).min { abs(difference($0)) < abs(difference($1)) } ?? 0
        guard best != current, abs(difference(best)) + margin < abs(difference(current)) else { return current }
        // 从不挪开始挪，要右栏确实明显更长。
        if current == 0 && difference(0) > -threshold { return 0 }
        return best
    }
}

/// 右栏随页面滚动保持可见（参照 X 的右栏）：比可见区域矮时，滚过去后贴在顶部；
/// 比可见区域高时，先跟着页面滚，底部露出来后贴在底部。只在左栏更长时移动，不会超出左栏的底部。
struct TodayStickyColumn<Content: View>: View {
    static var space: String { "today.scroll" }

    /// 可见区域：顶部被工具栏遮住的高度，以及整个滚动区域的高度。
    var viewportTop: CGFloat
    var viewportHeight: CGFloat
    /// 左栏的高度：右栏最多移到和它底部对齐。
    var containerHeight: CGFloat
    @ViewBuilder var content: Content
    @State private var top: CGFloat = 0
    @State private var height: CGFloat = 0

    var body: some View {
        let coordinateSpace = Self.space
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .offset(y: Self.shift(top: top, height: height, containerHeight: containerHeight,
                                  viewportTop: viewportTop, viewportHeight: viewportHeight))
            .frame(maxWidth: .infinity, alignment: .topLeading)
            // 量的是没有移动时的位置（在 offset 外面）。
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(coordinateSpace)).minY } action: { top = $0 }
    }

    /// 右栏应该往下移多少。`top` 是右栏原本的顶部在滚动区域中的位置（往下滚时变成负数）。
    static func shift(top: CGFloat, height: CGFloat, containerHeight: CGFloat,
                      viewportTop: CGFloat, viewportHeight: CGFloat, spacing: CGFloat = 16) -> CGFloat {
        let room = containerHeight - height
        guard room > 1, height > 0 else { return 0 }
        let visible = viewportHeight - viewportTop
        let wanted = height + spacing * 2 <= visible
            ? viewportTop + spacing - top                    // 放得下：贴在顶部
            : viewportHeight - spacing - height - top        // 放不下：底部露出来后贴在底部
        return min(max(0, wanted), room)
    }
}

extension View {
    /// 量出高度（变化时回调）。
    func measuredHeight(_ action: @escaping (CGFloat) -> Void) -> some View {
        onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: action)
    }
}
