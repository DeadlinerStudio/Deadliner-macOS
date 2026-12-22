import SwiftUI

extension NSText {
    /// 输入框获得焦点时系统会全选文字，接着打字就把没写完的草稿整段替换了。全选时改把光标放到末尾。
    func moveCursorAfterDraft() {
        let length = (string as NSString).length
        if selectedRange.length == length { selectedRange = NSRange(location: length, length: 0) }
    }
}

/// 放在有草稿的输入框后面：`focused` 变成 true 时把光标移到文字末尾。
struct DraftCursor: NSViewRepresentable {
    let focused: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        guard focused else { return }
        // 等焦点真正换过来。不用主队列：在主队列任务里嵌套跑 RunLoop 时（截图测试）它不会执行。
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated { (view.window?.firstResponder as? NSText)?.moveCursorAfterDraft() }
        }
    }
}
