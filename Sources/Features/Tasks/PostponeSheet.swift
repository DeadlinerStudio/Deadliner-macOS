import SwiftUI

/// 延期的「自定义…」：选小时或天，确认前看到原截止和延后到的具体时间（用 Core 的计算预览）。
struct PostponeSheet: View {
    let taskId: String
    let commands: TaskCommands
    /// 关闭窗口；延期成功时传入新的截止时间，取消时为 nil。
    var onClose: (Date?) -> Void

    @State private var task: TaskItem?
    @State private var inHours = true
    @State private var amount = "12"
    @State private var errorMessage: String?
    @FocusState private var amountFocused: Bool

    private var maximum: Int { TaskCommands.maximumDelay(inHours: inHours) }
    private var value: Int? { Int(amount.trimmingCharacters(in: .whitespaces)).flatMap { (1...maximum).contains($0) ? $0 : nil } }
    private var postponed: Date? { value.flatMap { TaskCommands.postponed(task?.dueAt, amount: $0, inHours: inHours) } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(task?.title ?? "")
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                }
                Section {
                    Picker("单位", selection: Binding(get: { inHours }, set: { setUnit($0) })) {
                        Text("小时").tag(true)
                        Text("天").tag(false)
                    }
                    .pickerStyle(.segmented)
                    LabeledContent("延期") {
                        HStack(spacing: 6) {
                            TextField("延期", text: $amount)
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 64)
                                .focused($amountFocused)
                            Stepper("延期", value: Binding(get: { value ?? 1 }, set: { amount = String($0) }), in: 1...maximum)
                                .labelsHidden()
                        }
                    }
                    if value == nil {
                        Text(inHours ? "请输入 1～\(maximum) 小时" : "请输入 1～\(maximum) 天").font(.callout).foregroundStyle(.red)
                    }
                }
                Section {
                    LabeledContent("原截止", value: task?.dueAt.map(TaskDetailSheet.format) ?? String(localized: "未设置"))
                    LabeledContent("延后至") {
                        Text(postponed.map(TaskDetailSheet.format) ?? "–").fontWeight(.semibold).foregroundStyle(.primary)
                    }
                    if let postponed, postponed <= Date() {
                        Text("延后的时间也已经过去，任务仍是逾期").font(.callout).foregroundStyle(.secondary)
                    }
                    if let errorMessage {
                        Text(errorMessage).font(.callout).foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("自定义延期")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { onClose(nil) } }
                ToolbarItem(placement: .confirmationAction) { Button("延期", action: postpone).disabled(postponed == nil) }
            }
        }
        .frame(width: 420, height: 360)
        .onAppear {
            task = commands.item(taskId)
            amountFocused = true
        }
        .onChange(of: amount) { errorMessage = nil }
    }

    /// 换单位时按差不多的长度换算，不让数字超出范围。
    private func setUnit(_ hours: Bool) {
        guard hours != inHours else { return }
        let current = value ?? 1
        inHours = hours
        amount = String(hours ? current * 24 : max(1, Int((Double(current) / 24).rounded())))
    }

    private func postpone() {
        guard let value else { return }
        do {
            onClose(try commands.postpone(taskId, amount: value, inHours: inHours, from: task?.dueAt))
        } catch {
            // 在别处改过时显示新的原截止，用户看过后再确认。
            task = commands.item(taskId)
            errorMessage = error.localizedDescription
        }
    }
}
