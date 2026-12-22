import SwiftUI

/// 一条专注记录的详情：精确到秒的时长、起止时间、目标现在的状态、习惯归属日期和打卡数量、结束原因。
/// 时长可以在这里直接改短，也可以删除记录。
struct FocusSessionSheet: View {
    let store: FocusStore
    var onClose: () -> Void

    /// 随数据变化更新；在别处删除后为 nil。
    @State private var session: FocusStore.Session?
    private let id: String
    @State private var adjusting: Bool
    @State private var minutes: String
    @State private var seconds: String
    @State private var isBusy = false
    @State private var errorMessage: String?
    @State private var pendingDelete: FocusStore.Session?
    @FocusState private var minutesFocused: Bool
    @Environment(\.palette) private var t

    init(store: FocusStore, session: FocusStore.Session, adjusting: Bool = false, onClose: @escaping () -> Void) {
        self.store = store
        self.onClose = onClose
        id = session.id
        _session = State(initialValue: session)
        _adjusting = State(initialValue: adjusting)
        _minutes = State(initialValue: String(session.durationSeconds / 60))
        _seconds = State(initialValue: String(session.durationSeconds % 60))
    }

    var body: some View {
        NavigationStack {
            Group {
                if let session {
                    content(session)
                } else {
                    ContentUnavailableView("记录已不存在", systemImage: "timer", description: Text("可能已在其他设备上删除。"))
                }
            }
            .navigationTitle("专注记录")
            .toolbar {
                // 正在调整时长时，Esc 先取消调整，再按一次才关闭。
                ToolbarItem(placement: .cancellationAction) {
                    Button(adjusting && session != nil ? "取消" : "关闭") { if adjusting, session != nil { endAdjusting() } else { onClose() } }
                        .disabled(isBusy)
                }
                if adjusting, let session {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { save(session) }.disabled(isBusy || newDuration(session) == nil || newDuration(session) == session.durationSeconds)
                    }
                }
            }
        }
        .frame(width: 440, height: 520)
        .interactiveDismissDisabled(isBusy)
        .task(id: store.version) {
            let latest = await store.session(id)
            guard !_Concurrency.Task.isCancelled, latest != nil || store.loadError == nil else { return }
            if adjusting, !isBusy, let latest, latest.durationSeconds != session?.durationSeconds {
                endAdjusting()
                errorMessage = String(localized: "这条记录的时长刚在别处改过，请确认后重试")
            }
            session = latest
        }
        .focusDeletion($pendingDelete, store: store) { message in
            if let message { errorMessage = message } else { onClose() }
        }
    }

    private func content(_ session: FocusStore.Session) -> some View {
        Form {
            Section {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    FocusTargetIcon(isHabit: session.target.isHabit)
                    Text(verbatim: session.displayTitle).font(.title3.weight(.bold)).textSelection(.enabled)
                    Spacer(minLength: 8)
                    HStack(spacing: 5) {
                        Circle().fill(session.status.color(t)).frame(width: 8, height: 8)
                        Text(session.status.title)
                    }
                    .font(.callout)
                    .fixedSize()
                    .accessibilityElement(children: .combine)
                }
                if session.originalTitle != session.title {
                    LabeledContent("计时时的名称") { Text(verbatim: session.originalTitle).textSelection(.enabled) }
                }
            }
            Section {
                if adjusting {
                    LabeledContent("时长") {
                        HStack(spacing: 6) {
                            timeField($minutes, label: "分钟").focused($minutesFocused)
                            Text("分")
                            timeField($seconds, label: "秒")
                            Text("秒")
                        }
                    }
                    Text("只能改短，最多 \(FocusTexts.exact(session.maximumSeconds))。")
                        .font(.caption)
                        .foregroundStyle(newDuration(session) == nil ? AnyShapeStyle(t.error) : AnyShapeStyle(.secondary))
                } else {
                    LabeledContent("时长") {
                        Text(FocusTexts.exact(session.durationSeconds)).font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(t.onSurface)
                    }
                }
                LabeledContent("开始", value: Self.format(session.startedAt))
                LabeledContent("结束", value: Self.format(session.endedAt))
                LabeledContent("计时方式", value: session.isCountdown ? String(localized: "倒计时") : String(localized: "正计时"))
                LabeledContent("结束原因", value: FocusTexts.endReason(session))
            }
            if let date = session.habitDate {
                Section {
                    LabeledContent("归属日期", value: HabitDates.date(date)?.formatted(.dateTime.year().month().day().weekday(.abbreviated)) ?? date)
                    if let amount = session.habitAmount { LabeledContent("当时打卡数量", value: amount.formatted()) }
                }
            }
            if let errorMessage {
                Section { Label(errorMessage, systemImage: "exclamationmark.triangle").foregroundStyle(t.error) }
            }
            if !adjusting {
                Section {
                    Button("调整时长…") { beginAdjusting(session) }.disabled(session.maximumSeconds <= 1)
                    Button("删除记录…", role: .destructive) { pendingDelete = session }
                }
                .disabled(isBusy)
            }
        }
        .formStyle(.grouped)
        .onAppear { if adjusting { minutesFocused = true } }
    }

    private func timeField(_ text: Binding<String>, label: LocalizedStringKey) -> some View {
        TextField(label, text: text)
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(width: 56)
            .disabled(isBusy)
    }

    /// 输入的时长；不是有效数字或超出范围时为 nil。
    private func newDuration(_ session: FocusStore.Session) -> Int? {
        Self.duration(minutes: minutes, seconds: seconds, maximum: session.maximumSeconds)
    }

    /// 秒数留空算 0；分钟可以大于 60，秒只能是 0～59。
    static func duration(minutes: String, seconds: String, maximum: Int) -> Int? {
        func number(_ text: String) -> Int? {
            let text = text.trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? 0 : (text.allSatisfy { $0.isASCII && $0.isNumber } ? Int(text) : nil)
        }
        guard let m = number(minutes), let s = number(seconds), s < 60, m <= maximum / 60 else { return nil }
        let total = m * 60 + s
        return (1...max(1, maximum)).contains(total) ? total : nil
    }

    private func beginAdjusting(_ session: FocusStore.Session) {
        minutes = String(session.durationSeconds / 60)
        seconds = String(session.durationSeconds % 60)
        errorMessage = nil
        adjusting = true
        minutesFocused = true
    }

    private func endAdjusting() {
        adjusting = false
        errorMessage = nil
    }

    private func save(_ session: FocusStore.Session) {
        guard let duration = newDuration(session) else { return }
        isBusy = true
        errorMessage = nil
        store.adjust(session, seconds: duration) { message in
            isBusy = false
            adjusting = false
            errorMessage = message
        }
    }

    private static func format(_ date: Date?) -> String {
        date?.formatted(.dateTime.year().month().day().weekday(.abbreviated).hour().minute().second()) ?? String(localized: "未知")
    }
}
