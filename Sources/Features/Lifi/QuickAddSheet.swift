import SwiftUI
import Shared

/// Local parsing is synchronous. Only the latest AI request for an unmodified sheet may replace the preview.
@MainActor
@Observable
final class QuickAddState {
    var text = "" { didSet { if text != oldValue { parse() } } }
    var kind = "TASK" { didSet { if kind != oldValue { parse() } } }
    private(set) var proposal: LifiDrafts.QuickProposal?
    private(set) var recognizing = false
    var message: String?
    @ObservationIgnored private var current = UUID()
    @ObservationIgnored private var work: _Concurrency.Task<Void, Never>?

    var canAdd: Bool {
        guard !recognizing, !needsReview, let proposal, !proposal.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return proposal.isHabit ? proposal.habitDraft.validationError == nil : true
    }

    /// 识别结果没有把握，不能直接保存：先在完整表单里核对（手机上也不能直接添加）。
    /// AI 给出的截止时间无法解析时另有提示，仍可明确选择不设截止时间。
    var needsReview: Bool {
        guard !recognizing, let proposal, !proposal.title.isEmpty else { return false }
        return (proposal.needsAI || !proposal.ready) && !invalidDeadline
    }

    var invalidDeadline: Bool {
        guard let proposal, !proposal.isHabit else { return false }
        return !LifiDrafts.isValidDue(proposal.dueAt)
    }

    func cancel() {
        current = UUID()
        work?.cancel()
        work = nil
        recognizing = false
    }

    private func parse() {
        cancel()
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { proposal = nil; message = nil; return }
        let json = QuickAddParser().parseJson(text: input, preferredKind: kind, timezone: TimeZone.current.identifier)
        let rules = LifiDrafts.QuickProposal.decode(json)
        if let rules, Self.isReliable(rules, input: input) {
            proposal = rules
            message = nil
        } else {
            proposal = rules?.unconfirmed(input)
            message = String(localized: "不能确定这句话的时间或含义，请核对后再添加")
        }
    }

    /// 规则从句子里取走认识的时间，剩下的作标题。不认识的说法会留在标题里，时间却已经填好：
    /// 「明晚8点吃饭」得到今天 8:00 和标题「明晚 吃饭」。标题里还有时间词，或时间本身不合理，就要用户核对。
    private static func isReliable(_ rules: LifiDrafts.QuickProposal, input: String) -> Bool {
        guard rules.ready, !rules.needsAI, !matches(rules.title, leftoverTime) else { return false }
        guard let clock = rules.isHabit ? rules.reminderTime : rules.dueAt.map({ String($0.dropFirst(11)) }) else {
            // 句子里有星期几，却没有得到截止时间。
            return rules.isHabit || !matches(rules.title, #"\b(?:mon|tues|wednes|thurs|fri|satur|sun)day\b"#)
        }
        // 只有日期时规则填 23:59，不用再看几点。
        if !clock.hasPrefix("23:59"), let hour = Int(clock.prefix(2)) {
            if hour <= 12, matches(input, #"晚上|傍晚|\b(?:night|evening|afternoon)\b"#) { return false }
            // 「3点开会」不会是凌晨，「整理一点东西」也不是 1:00。写明凌晨、早上或 03:00 的除外。
            if (1...5).contains(hour), !matches(input, #"凌晨|早|夜|\bmorning\b|0\d\s*[:：点时]"#) { return false }
        }
        return rules.taskDraft.dueAt.map { $0 >= Date() } ?? true
    }

    /// 规则取走时间后会留下空格，所以单独的「晚」「昨天」「的」等只在空格旁边才算，「晚饭」「告别」不算。
    private static let leftoverTime = [
        "今晚|明早|明晚|后晚|明儿|明兒|今儿|今兒|后儿|礼拜|禮拜|天天|转钟|轉鐘|晌午|下晌|擦黑|天亮|下班|睡前|假如",
        #"(?:^|\s)[早晚夜](?:\s|$)|(?:昨天|昨日|昨晚|前天|前晚|夜里|夜间|晚间|半夜|深夜|午夜|清晨|清早|大早|一早)(?:\s|$)"#,
        #"(?:^|\s)(?:的|次|之前|以前|之后|以后)|(?:不|别|不用|不要|不是|无需)\s"#,
        #"\b(?:tonight|noon|midday|midnight|eod|cob)\b|\d\s*[ap]\.?m\b|\b[ap]\.m\b|o['’]clock"#,
        #"\b(?:at|by|before|after|until|from)\s+\d|\b(?:not|at|by|on|before|after|until|from|since)$"#
    ].joined(separator: "|")

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    func recognize(using extract: @escaping @MainActor (String, String) async throws -> String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        cancel()
        let request = current, input = text, type = kind
        recognizing = true
        message = nil
        work = _Concurrency.Task { [weak self] in
            guard !_Concurrency.Task.isCancelled else { return }
            do {
                let json = try await extract(input, type)
                guard let self, self.current == request, !_Concurrency.Task.isCancelled else { return }
                if var result = LifiDrafts.QuickProposal.decode(json), !result.title.isEmpty {
                    // Core 只认本地时间；只有日期或带时区的截止时间 Mac 也能正确读取，不必让用户修正。
                    if !result.isHabit, LifiDrafts.isValidDue(result.dueAt) {
                        result.ready = true
                        result.message = ""
                    }
                    self.proposal = result
                    self.message = result.message.isEmpty ? nil : Self.localized(result.message)
                } else if let reason = LifiDrafts.QuickProposal.decode(json)?.message, !reason.isEmpty {
                    // Core 不返回提案时会说明原因。一句话里有好几件事时，原来的预览也不能当成一件事直接添加。
                    self.message = Self.localized(reason)
                    if reason.hasPrefix("识别到多个") {
                        self.proposal = self.proposal?.unconfirmed(input.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                } else {
                    self.message = String(localized: "AI 没有识别出内容，请修改后重试或展开补充")
                }
            } catch {
                guard let self, self.current == request, !_Concurrency.Task.isCancelled else { return }
                self.message = error is CancellationError ? nil : String(localized: "AI 识别失败：\(error.localizedDescription)")
            }
            self?.recognizing = false
            self?.work = nil
        }
    }
}

private extension QuickAddState {
    /// Core 的说明只有中文，英文界面在文案表里查译文；没有收录的原样显示。
    static func localized(_ message: String) -> String {
        Bundle.main.localizedString(forKey: message, value: message, table: nil)
    }
}

/// 快速添加（与 iOS / 安卓相同）：输入一句话，实时预览成任务或习惯；
/// 本机先按规则识别（Core `QuickAddParser`），复杂表达可以点「AI 识别」；随时可以展开完整表单。
/// 不使用本地识别模型（Kivo）。
struct QuickAddSheet: View {
    let lifi: LifiAssistantStore
    let taskCommands: TaskCommands
    let habitCommands: HabitCommands
    var openTaskEditor: (TaskDraft) -> Void
    var openHabitEditor: (HabitDraft) -> Void
    var onAdded: (String) -> Void
    var onClose: () -> Void

    @State var entry = QuickAddState()
    @FocusState private var focused: Bool
    @State private var expanding = false
    @Environment(\.palette) private var t

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("一句话，安排得明明白白", text: $entry.text, prompt: Text("例如：明天下午3点交报告 / 每天读书"))
                        .labelsHidden()
                        .focused($focused)
                        .onSubmit(submit)
                    Picker("类型", selection: $entry.kind) {
                        Text("任务").tag("TASK")
                        Text("习惯").tag("HABIT")
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    if let proposal = entry.proposal, !proposal.title.isEmpty {
                        preview(proposal)
                    } else {
                        Text("输入后在这里实时预览").foregroundStyle(.secondary)
                    }
                    if let message = entry.message {
                        if entry.needsReview {
                            Label { Text(message).foregroundStyle(.secondary) } icon: {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(t.error)
                            }
                            .font(.callout)
                        } else {
                            Text(message).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text(entry.proposal?.source == "AI" ? "AI 识别结果" : "规则识别")
                } footer: {
                    if LifiSettings.isEnabled {
                        Text("复杂表达可以点「AI 识别」。识别结果只是预览，点「添加」后才保存。")
                    } else {
                        Text("复杂表达需要 AI（在「设置 → Lifi AI」中启用），也可以展开完整表单添加。")
                    }
                }
            }
            .formStyle(.grouped)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if entry.invalidDeadline {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(t.error).accessibilityHidden(true)
                        Text("无法解析截止时间。直接添加将不设截止时间。")
                            .font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(.bar)
                    .accessibilityElement(children: .combine)
                }
            }
            .navigationTitle("快速添加")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { entry.cancel(); onClose() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("展开完整表单", systemImage: "rectangle.expand.vertical") { expand() }
                }
                if LifiSettings.isEnabled {
                    ToolbarItem(placement: .primaryAction) {
                        Button(entry.recognizing ? "识别中…" : "AI 识别", systemImage: "sparkles") {
                            entry.recognize { input, kind in try await lifi.extractQuickAdd(input, kind: kind) }
                        }
                        .disabled(entry.recognizing || entry.text.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(entry.needsReview ? "核对后添加…" : "添加", action: submit).disabled(!entry.canAdd && !entry.needsReview)
                        .accessibilityHint(entry.invalidDeadline ? Text("无法解析截止时间。直接添加将不设截止时间。") : Text(""))
                }
            }
        }
        .frame(width: 460, height: 380)
        .onAppear { focused = true }
        .onDisappear { entry.cancel() }
    }

    @ViewBuilder
    private func preview(_ proposal: LifiDrafts.QuickProposal) -> some View {
        LabeledContent(proposal.isHabit ? "习惯" : "任务", value: proposal.title)
        if proposal.isHabit {
            LabeledContent("目标", value: LifiAssistantView.habitSummary(proposal.habitDraft))
        } else {
            LabeledContent("截止", value: proposal.taskDraft.dueAt.map { $0.formatted(.dateTime.year().month().day().weekday(.abbreviated).hour().minute()) } ?? String(localized: "未指定"))
        }
        if !proposal.note.isEmpty { LabeledContent("备注", value: proposal.note) }
    }

    private func expand() {
        // 输入框的回车和默认按钮可能先后触发，完整表单只打开一次。
        guard !expanding else { return }
        expanding = true
        entry.cancel()
        let text = entry.text, kind = entry.kind
        let current = entry.proposal ?? LifiDrafts.QuickProposal.decode(#"{"kind":"\#(kind)","title":""}"#)
        if (current?.isHabit ?? false) || (current == nil && kind == "HABIT") {
            var draft = current?.habitDraft ?? HabitDraft()
            if draft.name.isEmpty { draft.name = text }
            openHabitEditor(draft)
        } else {
            var draft = current?.taskDraft ?? TaskDraft()
            if draft.title.isEmpty { draft.title = text }
            openTaskEditor(draft)
        }
    }

    private func submit() { entry.needsReview ? expand() : add() }

    private func add() {
        guard entry.canAdd, let proposal = entry.proposal else { return }
        do {
            if proposal.isHabit {
                try habitCommands.save(proposal.habitDraft)
                onAdded(String(localized: "已开启习惯：\(proposal.title)"))
            } else {
                try taskCommands.save(proposal.taskDraft)
                onAdded(String(localized: "已添加任务：\(proposal.title)"))
            }
        } catch {
            entry.message = String(localized: "保存失败：\(error.localizedDescription)")
        }
    }
}

/// 记忆管理（与 iOS / 安卓相同）：用户画像与碎片记忆，供 Lifi 了解你的偏好。随同步在设备之间保持一致。
struct LifiMemorySheet: View {
    let database: DeadlinerDatabase
    var onClose: () -> Void

    @State private var profile = ""
    @State private var fragments: [MemoryFragment] = []
    @State private var editing: MemoryFragment?
    @State private var editingText = ""
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $profile)
                        .font(.body)
                        .frame(minHeight: 90)
                    HStack {
                        Spacer()
                        Button("保存画像") {
                            database.memory.updateUserProfile(profile: profile.trimmingCharacters(in: .whitespacesAndNewlines))
                        }
                        .disabled(profile == database.memory.getUserProfile())
                    }
                } header: {
                    Text("用户画像")
                } footer: {
                    Text("画像用于给 Lifi 提供稳定的偏好与背景，建议控制在几百字以内。")
                }
                Section {
                    if fragments.isEmpty { Text("暂无碎片记忆").foregroundStyle(.secondary) }
                    ForEach(fragments, id: \.uid) { fragment in
                        HStack(alignment: .firstTextBaseline) {
                            Text(fragment.content).textSelection(.enabled)
                            Spacer()
                            Button("编辑") { editing = fragment; editingText = fragment.content }
                            Button("删除", role: .destructive) {
                                database.memory.delete(uid: fragment.uid, updatedAt: CoreClock.now())
                                reload()
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                } header: {
                    Text("碎片记忆（\(fragments.count)）")
                } footer: {
                    Text("建议把碎片记忆写成可复用的事实、偏好或约束，避免情绪化的长文本。")
                }
                Section {
                    Button("清空所有记忆", role: .destructive) { confirmClear = true }
                        .disabled(fragments.isEmpty && profile.isEmpty)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("记忆管理")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成", action: onClose) } }
        }
        .frame(width: 500, height: 560)
        .onAppear(perform: reload)
        .sheet(item: Binding(get: { editing.map { EditingFragment(fragment: $0) } }, set: { if $0 == nil { editing = nil } })) { item in
            NavigationStack {
                Form { TextEditor(text: $editingText).frame(minHeight: 120) }
                    .formStyle(.grouped)
                    .navigationTitle("编辑碎片记忆")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { editing = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存") {
                                let content = editingText.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !content.isEmpty {
                                    let f = item.fragment
                                    database.memory.update(fragment: MemoryFragment(uid: f.uid, content: content, category: f.category,
                                                                                    createdAt: f.createdAt, importance: f.importance,
                                                                                    updatedAt: CoreClock.now(), isDeleted: false))
                                }
                                editing = nil
                                reload()
                            }
                        }
                    }
            }
            .frame(width: 420, height: 260)
        }
        .confirmationDialog("确认清空所有记忆？", isPresented: $confirmClear) {
            Button("清空", role: .destructive) {
                let now = CoreClock.now()
                for fragment in fragments { database.memory.delete(uid: fragment.uid, updatedAt: now) }
                database.memory.updateUserProfile(profile: "")
                reload()
            }
        } message: {
            Text("这会清空用户画像和所有碎片记忆，且不可恢复。启用同步后也会同步到其他设备。")
        }
    }

    private struct EditingFragment: Identifiable {
        let fragment: MemoryFragment
        var id: String { fragment.uid }
    }

    private func reload() {
        profile = database.memory.getUserProfile()
        fragments = database.memory.list().filter { !$0.isDeleted }
    }
}
