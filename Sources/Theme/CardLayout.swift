import AppKit
import SwiftUI

/// 卡片列表的显示模式：列数固定，不随窗口宽度变化（任务页工具栏可切换，习惯与归档沿用同一设置）。
enum CardLayout: String, CaseIterable, Identifiable {
    case single, double, triple

    static let storageKey = "cards.layout"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .single: String(localized: "单列")
        case .double: String(localized: "双列")
        case .triple: String(localized: "三列")
        }
    }

    var systemImage: String {
        switch self {
        case .single: "rectangle.grid.1x2"
        case .double: "square.grid.2x2"
        case .triple: "square.grid.3x2"
        }
    }

    var columnCount: Int {
        switch self {
        case .single: 1
        case .double: 2
        case .triple: 3
        }
    }

    /// 内容最大宽度：单列时避免卡片在宽屏上被拉得过长。
    var maxContentWidth: CGFloat {
        switch self {
        case .single: 760
        case .double: 1320
        case .triple: 1800
        }
    }

    var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: MiuixCard.gap), count: columnCount)
    }
}

extension View {
    /// 限制内容宽度并在可用空间中居中。
    func readableWidth(_ width: CGFloat) -> some View {
        frame(maxWidth: width).frame(maxWidth: .infinity)
    }
}

/// 传统样式的滚动条（接了鼠标、或「显示滚动条」设为「始终」时）会占用宽度：内容超过一屏时才出现，
/// 页面随之变窄、整体左移。需要稳定布局的页面先扣掉这段宽度。浮动样式（触控板）不占宽度，为 0。
@MainActor
enum ScrollerGutter {
    static var width: CGFloat {
        NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }
}

/// Cards that contain their own controls cannot be wrapped in another Button. Keep those controls
/// reachable and give the card itself the same default action for pointer, keyboard, and VoiceOver.
struct CardActivation: ViewModifier {
    let title: String
    var selected: Bool?
    let open: (() -> Void)?
    var select: (() -> Void)?
    @FocusState private var focused: Bool

    func activate(command: Bool) {
        if let select, selected != nil || command { select() }
        else { open?() }
    }

    func handle(key: KeyEquivalent, modifiers: EventModifiers) -> KeyPress.Result {
        guard open != nil, key == .return || key == .space,
              modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return .ignored }
        activate(command: false)
        return .handled
    }

    @ViewBuilder func body(content: Content) -> some View {
        if open != nil {
            content
                .onTapGesture { activate(command: NSEvent.modifierFlags.contains(.command)) }
                .focusable()
                .focused($focused)
                .onKeyPress(keys: [.return, .space], phases: .down) { press in
                    guard focused else { return .ignored }
                    return handle(key: press.key, modifiers: press.modifiers)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityAddTraits(selected == true ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { activate(command: false) }
        } else {
            content
        }
    }
}
