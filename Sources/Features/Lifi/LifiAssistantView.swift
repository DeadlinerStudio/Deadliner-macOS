import SwiftUI

/// Lifi AI 对话窗口（⌘L）：和 Deadliner 聊聊接下来要做什么，让它安排任务、建立习惯或回答关于任务的问题。
/// 对话会保存，以前的对话在工具栏「对话历史」里查看。
struct LifiAssistantView: View {
    @Bindable var store: LifiAssistantStore
    var openSettings: () -> Void
    @State private var showsHistory = false
    @State private var viewingId: UUID?
    @State private var pendingDelete: LifiConversation?
    @State private var confirmClear = false
    @FocusState private var inputFocused: Bool
    @Environment(\.palette) private var t

    private let examples = [String(localized: "明天下午 3 点和产品开评审会"), String(localized: "每周 3 次力量训练，每次 40 分钟"), String(localized: "这周有什么快到期的任务？"), String(localized: "把这周要交付的任务排一下优先级")]

    var body: some View {
        VStack(spacing: 0) {
            if let viewing = store.history.first(where: { $0.id == viewingId }) {
                LifiHistoryDetail(conversation: viewing, delete: { pendingDelete = viewing }, close: { viewingId = nil })
            } else {
                LifiTranscript(messages: store.messages, store: store) { welcome }
                Divider()
                composer
            }
        }
        .frame(minWidth: 420, idealWidth: 480, minHeight: 480, idealHeight: 640)
        .background(t.pageBg)
        .toolbar {
            ToolbarItem {
                Button("对话历史", systemImage: "clock.arrow.circlepath") { showsHistory.toggle() }
                    .help("查看以前的对话")
                    .popover(isPresented: $showsHistory, arrowEdge: .bottom) {
                        LifiHistoryList(history: store.history,
                                        open: { viewingId = $0.id; showsHistory = false },
                                        delete: { pendingDelete = $0; showsHistory = false },
                                        clear: { confirmClear = true; showsHistory = false })
                    }
            }
            ToolbarItem {
                Button("新对话", systemImage: "square.and.pencil") {
                    store.reset()
                    viewingId = nil
                    inputFocused = true
                }
                .help("开始新的对话，当前这段存进对话历史（记忆保留）")
            }
        }
        .confirmationDialog("删除这段对话？", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { conversation in
            Button("删除", role: .destructive) { store.deleteHistory(conversation.id) }
            Button("取消", role: .cancel) {}
        } message: { conversation in
            Text("「\(conversation.title)」会从对话历史中删除，不能恢复。对话里添加过的任务和习惯不受影响。")
        }
        .confirmationDialog("清空全部对话历史？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) { store.clearHistory() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("\(store.history.count) 段历史对话会被删除，不能恢复。当前对话和添加过的任务、习惯不受影响。")
        }
        .onAppear { inputFocused = true }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("我是 Lifi，你可以这样问我", systemImage: "sparkles").font(.headline)
            ForEach(examples, id: \.self) { example in
                Button(example) { store.send(example) }
                    .buttonStyle(.bordered)
                    .disabled(!store.canSend)
            }
            if !LifiSettings.isEnabled {
                HStack {
                    Text(LifiSettings.isAvailable ? "还没有启用 Lifi AI。" : "当前构建未包含 Lifi AI。")
                        .foregroundStyle(.secondary)
                    if LifiSettings.isAvailable { Button("打开设置", action: openSettings) }
                }
                .font(.callout)
            }
        }
        .padding(.bottom, 8)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("和 Deadliner 聊聊你接下来想做什么", text: $store.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .focused($inputFocused)
                .background(DraftCursor(focused: inputFocused))
                .onSubmit(send)
                .padding(10)
                .background(t.fieldBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if store.isRunning {
                Button("停止", systemImage: "stop.fill") { store.cancel() }
                    .labelStyle(.iconOnly)
                    .help("停止这次回答")
            } else {
                Button("发送", systemImage: "arrow.up.circle.fill", action: send)
                    .labelStyle(.iconOnly)
                    .font(.title2)
                    .buttonStyle(.plain)
                    .foregroundStyle(store.draft.trimmingCharacters(in: .whitespaces).isEmpty ? Color.secondary : t.primary)
                    .disabled(store.draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    .keyboardShortcut(.return, modifiers: [.command])
                    .help("发送（⌘↩）")
            }
        }
        .padding(12)
    }

    private func send() {
        if store.send(store.draft) { store.draft = "" }
    }

    /// 确认添加前的摘要：目标、单位、哪几天、起止日期和提醒都要写出来，与将要保存的内容一致。
    static func habitSummary(_ draft: HabitDraft) -> String {
        let window = switch draft.goalWindow {
        case .scheduledDay: String(localized: "每个打卡日")
        case .week: String(localized: "每周")
        case .month: String(localized: "每月")
        case .lifetime: String(localized: "累计")
        }
        let unit = draft.trackingMode == .quantity ? draft.unit.trimmingCharacters(in: .whitespaces) : ""
        var text = !unit.isEmpty ? "\(window) \(draft.targetCount) \(unit)"
            : draft.targetCount == 1 ? String(localized: "\(window) 1 次") : String(localized: "\(window) \(draft.targetCount) 次")
        if draft.trackingMode == .quantity, draft.defaultIncrement != 1 {
            let amount = unit.isEmpty ? String(draft.defaultIncrement) : "\(draft.defaultIncrement) \(unit)"
            text += String(localized: " · 每次记录 \(amount)")
        }
        func day(_ date: Date) -> String { date.formatted(.dateTime.year().month().day()) }
        switch draft.scheduleKind {
        case .weeklyDays: if draft.weekdaysMask != 0b111_1111 { text += " · " + HabitTexts.schedule(.weeklyDays, mask: draft.weekdaysMask) }
        case .once: text += " · " + HabitTexts.schedule(.once, mask: nil) + " " + day(draft.startOn)
        case .algorithm: text += " · " + HabitTexts.schedule(.algorithm, mask: nil)
        }
        if draft.scheduleKind != .once {
            if !Calendar.current.isDateInToday(draft.startOn) { text += String(localized: " · \(day(draft.startOn))开始") }
            if let end = draft.endOn { text += String(localized: " · \(day(end))结束") }
        }
        if draft.reminderEnabled { text += String(localized: " · 提醒 ") + draft.reminderTime.formatted(.dateTime.hour().minute()) }
        return text
    }
}
