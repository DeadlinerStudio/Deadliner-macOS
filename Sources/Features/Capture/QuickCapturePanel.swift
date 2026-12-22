import AppKit
import SwiftUI

/// 「记灵感」小窗（与 iOS 的「快速记录灵感」相同）：写一条就走，不打开主窗口，也不离开正在用的应用。
@MainActor
final class QuickCapturePanel {
    private var panel: NSPanel?

    func show(store: CaptureStore) {
        let panel = panel ?? make(store)
        self.panel = panel
        if !panel.isVisible, let area = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: area.midX - panel.frame.width / 2, y: area.maxY - area.height / 4))
        }
        panel.orderFrontRegardless()
        panel.makeKey()
        // SwiftUI 只在窗口第一次出现时能设置焦点；关掉再打开也要能直接打字。
        if let field = panel.contentView.flatMap(Self.textField) {
            // 已经在输入时不重新聚焦，光标留在原处。
            if field.currentEditor() == nil { panel.makeFirstResponder(field) }
            field.currentEditor()?.moveCursorAfterDraft()
        }
    }

    private static func textField(in view: NSView) -> NSTextField? {
        view as? NSTextField ?? view.subviews.lazy.compactMap(textField).first
    }

    private func make(_ store: CaptureStore) -> NSPanel {
        let hosting = NSHostingView(rootView: QuickCaptureView(store: store) { [weak self] in self?.panel?.close() }
            .modifier(AppearancePreferences())
            .deadlinerTheme())
        hosting.sizingOptions = [.preferredContentSize, .minSize, .maxSize]
        let panel = NSPanel(contentRect: .zero,
                            styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = String(localized: "记灵感")
        panel.contentView = hosting
        panel.layoutIfNeeded()
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        return panel
    }
}

struct QuickCaptureView: View {
    @Bindable var store: CaptureStore
    var close: () -> Void
    @Environment(\.palette) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("例如：也许可以开始每周复盘……", text: $store.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.title3)
                .lineLimit(3...10)
                .onSubmit(save)
                .padding(12)
                .background(t.fieldBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack(spacing: 8) {
                Text("按回车保存，⌥回车换行").font(.caption).foregroundStyle(t.onSurfaceVariant)
                Spacer()
                Button("关闭", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button("保存灵感", action: save)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func save() {
        if store.saveDraft() { close() }
    }
}
