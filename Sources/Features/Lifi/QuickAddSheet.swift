import SwiftUI
import Shared

/// Local parsing is synchronous. Only the latest AI request for an unmodified sheet may replace the preview.
@MainActor
@Observable
final class QuickAddState {
    /// 可以直接改的部分，每项对应一个标签。`content` 没有标签：一句话里有好几件事，只能到完整表单里拆开。
    enum Field: Hashable { case start, due, schedule, goal, reminder, note, category, content }

    /// 用户亲手改过的值，继续打字或重新识别时不会被覆盖。nil 表示没动过；内层的 nil 表示去掉。
    struct Edits: Equatable {
        var startAt: Date?
        var dueAt: Date??
        /// 只用其中的日程部分。
        var schedule: HabitDraft?
        /// 只用其中的目标和记录方式。
        var goal: HabitDraft?
        var reminder: Date??
        var note: String?
        var categoryId: String?
        /// 句子里有「每天」这样的词，但用户选了任务。
        var asTask = false
    }

    var text = "" { didSet { if text != oldValue { parse() } } }
    var kind = "TASK" { didSet { if kind != oldValue { parse() } } }
    private(set) var proposal: LifiDrafts.QuickProposal?
    private(set) var recognizing = false
    private(set) var edits = Edits()
    /// 识别结果里没有把握的部分。用户亲手改过或去掉后就不算猜测了。
    private var doubts: Set<Field> = []
    var message: String?
    @ObservationIgnored private var current = UUID()
    @ObservationIgnored private var work: _Concurrency.Task<Void, Never>?

    var canAdd: Bool {
        guard !recognizing, !needsReview, proposal != nil else { return false }
        return isHabit ? habitDraft.validationError == nil : taskDraft.isValid && !taskDraft.hasInvalidDates
    }

    /// 识别结果没有把握，不能直接保存：点标签逐项确认，或在完整表单里核对（手机上也不能直接添加）。
    /// AI 给出的截止时间无法解析时另有提示，仍可明确选择不设截止时间。
    var needsReview: Bool {
        guard !recognizing, let proposal, !proposal.title.isEmpty else { return false }
        return !pending.isEmpty && !invalidDeadline
    }

    /// 还要用户确认的部分。
    var pending: Set<Field> {
        var fields: Set<Field> = isHabit ? [.schedule, .goal, .reminder, .content] : [.due, .content]
        if edits.dueAt != nil { fields.remove(.due) }
        if edits.schedule != nil { fields.remove(.schedule) }
        if edits.goal != nil { fields.remove(.goal) }
        if edits.reminder != nil { fields.remove(.reminder) }
        return doubts.intersection(fields)
    }

    var invalidDeadline: Bool {
        guard let proposal, !isHabit, edits.dueAt == nil else { return false }
        return !LifiDrafts.isValidDue(proposal.dueAt)
    }

    /// 改过之后不能保存的原因。
    var problem: String? {
        guard let proposal, !proposal.title.isEmpty else { return nil }
        if isHabit { return habitDraft.validationError }
        return taskDraft.hasInvalidDates ? TaskCommandError.dueBeforeStart.errorDescription : nil
    }

    // MARK: - 识别结果加上用户的修改

    var isHabit: Bool { !edits.asTask && (proposal?.isHabit ?? (kind == "HABIT")) }

    /// 类型选择显示的是实际会添加成什么：句子里有「每天」时自动变成习惯，用户仍然可以改回任务。
    var type: String {
        get { isHabit ? "HABIT" : "TASK" }
        set {
            guard newValue != type else { return }
            edits.asTask = newValue == "TASK"
            if kind == newValue { settle() } else { kind = newValue }
        }
    }

    var taskDraft: TaskDraft {
        var draft = proposal?.taskDraft ?? TaskDraft()
        draft.startAt = edits.startAt
        if let dueAt = edits.dueAt { draft.dueAt = dueAt }
        if let note = edits.note { draft.note = note }
        draft.categoryId = edits.categoryId
        return draft
    }

    var habitDraft: HabitDraft {
        var draft = proposal?.habitDraft ?? HabitDraft()
        if let schedule = edits.schedule {
            draft.scheduleKind = schedule.scheduleKind
            draft.weekdaysMask = schedule.weekdaysMask
            // 只有「一次」能在标签里选日期并看到它，其他周期不沿用。
            if schedule.scheduleKind == .once { draft.startOn = schedule.startOn }
        }
        if let goal = edits.goal {
            draft.goalWindow = goal.goalWindow
            draft.targetCount = goal.targetCount
            draft.trackingMode = goal.trackingMode
            draft.unit = goal.unit
        }
        if let reminder = edits.reminder {
            draft.reminderEnabled = reminder != nil
            if let reminder { draft.reminderTime = reminder }
        }
        if let note = edits.note { draft.note = note }
        draft.categoryId = edits.categoryId
        return draft
    }

    var startAt: Date? {
        get { edits.startAt }
        set { edits.startAt = newValue }
    }

    // 日期面板关闭时会把没改过的时间原样写回一次，这不算用户的修改。
    var dueAt: Date? {
        get { taskDraft.dueAt }
        set {
            guard newValue != dueAt || pending.contains(.due) || invalidDeadline else { return }
            if invalidDeadline { message = nil }
            edits.dueAt = .some(newValue)
            settle()
        }
    }

    var reminder: Date? {
        get { habitDraft.reminderEnabled ? habitDraft.reminderTime : nil }
        set { if newValue != reminder || pending.contains(.reminder) { edits.reminder = .some(newValue); settle() } }
    }

    var note: String {
        get { isHabit ? habitDraft.note : taskDraft.note }
        set { if newValue != note { edits.note = newValue } }
    }

    var categoryId: String? {
        get { edits.categoryId }
        set { edits.categoryId = newValue }
    }

    func setSchedule(_ draft: HabitDraft) { edits.schedule = draft; settle() }
    func setGoal(_ draft: HabitDraft) { edits.goal = draft; settle() }

    /// 没把握的都确认过了，不再显示提醒。
    private func settle() {
        guard !doubts.isEmpty, pending.isEmpty else { return }
        doubts = []
        message = nil
    }

    func cancel() {
        current = UUID()
        work?.cancel()
        work = nil
        recognizing = false
    }

    private func parse() {
        cancel()
        doubts = []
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
            if let rules { doubts = Self.doubts(rules, input: input) }
            settle()
        }
    }

    /// 没有把握的句子要确认哪几项。时间按任务和习惯分别记，改了类型也不会漏掉。
    private static func doubts(_ rules: LifiDrafts.QuickProposal, input: String) -> Set<Field> {
        var result: Set<Field> = matches(input, #"[；;\n]|然后|以及|如果|或者|假如|\b(?:if|unless|then)\b"#) ? [.content] : []
        guard rules.isHabit else { return result.union([.due]) }
        result.insert(.schedule)
        if rules.targetCount != 1 || rules.period != "DAILY" { result.insert(.goal) }
        if rules.reminderTime != nil || matches(input, clockWords) { result.formUnion([.reminder, .due]) }
        return result
    }

    private static let clockWords =
        #"[0-9一二三四五六七八九十两半]\s*[点时:：]|早|晚|夜|上午|中午|下午|\d\s*[ap]\.?m\b|\b(?:at|noon|night|morning|evening|afternoon)\b"#

    /// 规则从句子里取走认识的时间，剩下的作标题。不认识的说法会留在标题里，时间却已经填好：
    /// 「明晚8点吃饭」得到今天 8:00 和标题「明晚 吃饭」。标题里还有时间词，或时间本身不合理，就要用户核对。
    private static func isReliable(_ rules: LifiDrafts.QuickProposal, input: String) -> Bool {
        guard rules.ready, !rules.needsAI, !matches(rules.title, leftoverTime) else { return false }
        guard let clock = rules.isHabit ? rules.reminderTime : rules.dueAt.map({ String($0.dropFirst(11)) }) else {
            // 句子里有星期几，却没有得到截止时间。
            return rules.isHabit || !matches(rules.title, weekday)
        }
        // 只有日期时规则填 23:59，不用再看几点。
        if !clock.hasPrefix("23:59"), let hour = Int(clock.prefix(2)) {
            // 时间段和「三点零五」只取走了一部分。
            if matches(input, partialClock) { return false }
            if hour <= 12, matches(input, #"晚上|傍晚|\b(?:night|evening|afternoon)\b"#) { return false }
            // 「3点开会」不会是凌晨，「整理一点东西」也不是 1:00。写明凌晨、早上或 03:00 的除外。
            if (1...5).contains(hour), !matches(input, #"凌晨|早|夜|\bmorning\b|0\d\s*[:：点时]"#) { return false }
        }
        guard let due = rules.taskDraft.dueAt else { return true }
        guard due >= Date() else { return false }
        // 规则不认识节日、周末和英文的日期，「元旦下午3点聚会」会填成今天；另外写了日期或「今天」的不受影响。
        return !Calendar.current.isDateInToday(due) || matches(input, #"今天|今日|\btoday\b"#)
            || !matches(rules.title, unknownDay) && !matches(input, abbreviatedWeekday)
    }

    private static let weekday = #"\b(?:mon|tues|wednes|thurs|fri|satur|sun)day\b"#

    /// 缩写只在紧挨着时间或 on 后面时才算星期几，“sun cream” 不算。
    private static let abbreviatedWeekday = {
        let names = "(?:mon|tues?|wed|thu(?:rs?)?|fri|sat|sun)"
        return #"\b\#(names)\b[.,]?\s+\d|\d\s+\#(names)\b|\bon\s+\#(names)\b"#
    }()

    /// 规则不认识、会留在标题里的日子。
    private static let unknownDay = {
        let days = "元旦|除夕|年三十|大年\\S{1,3}|跨年|春节|过年|元宵|情人节|清明|五一|劳动节|六一|儿童节|端午|七夕|中秋|国庆|十一|重阳|平安夜|圣诞"
            + "|母亲节|父亲节|\\S{0,4}生日|(?:这个|[这本])?周末|[年月][初中底末]"
        let months = "(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"
        return #"(?:^|\s)(?:\#(days))(?:节|夜|当天|那天|当晚|前|后|期间|假期|长假)*(?:\s|$)"#
            + #"|\#(weekday)|\bweekend\b|\b\#(months)\.?\s+\d{1,2}(?:st|nd|rd|th)?(?![\d:：])|\b\d{1,2}(?:st|nd|rd|th)?\s+\#(months)\b"#
    }()

    /// 「9 点到 10 点」「7-8点」「15:00-16:00」「三点零五」。没有写明几点的「作业3 - 第二部分」「3 - 5 公里」不算，
    /// 「8点到3号楼」「周五 - 下午3点」也不算。
    private static let partialClock = {
        let digits = "一二两三四五六七八九十", unit = #"(?:\s*[:：]\s*\d\d|\s*[点时])"#
        let number = "(?:\\d{1,2}|[\(digits)]{1,3})"
        let minutes = "(?:半|[一三]刻|\\s*\\d{1,2}\\s*分?|[\(digits)]{1,3}分?)?"
        let link = #"\s*[-–—~～到至]\s*(?:凌晨|早上|上午|中午|下午|傍晚|晚上)?\s*"#
        return "(?<![\\d.\\-/周期拜第\(digits)])\(number)(?:\(unit)\(minutes))?\(link)\(number)\(unit)|[点时]\\s*零[\(digits)]"
    }()

    /// 规则取走时间后会留下空格，所以单独的「晚」「昨天」「的」等只在空格旁边才算，「晚饭」「告别」不算。
    private static let leftoverTime = [
        "今晚|明早|明晚|后晚|明儿|明兒|今儿|今兒|后儿|礼拜|禮拜|天天|转钟|轉鐘|晌午|下晌|擦黑|天亮|下班|睡前|假如",
        #"(?:^|\s)[早晚夜](?:\s|$)|(?:昨天|昨日|昨晚|前天|前晚|夜里|夜间|晚间|半夜|深夜|午夜|清晨|清早|大早|一早)(?:\s|$)"#,
        #"(?:^|\s)(?:的|次|之前|以前|之后|以后)|(?:不|别|不用|不要|不是|无需)\s"#,
        // 句子里有两个时间，只取走了一个。
        #"\d\s*[:：]\s*\d\d"#,
        #"\b(?:tonight|noon|midday|midnight|eod|cob)\b|\d\s*[ap]\.?m\b|\b[ap]\.m\b|o['’]clock"#,
        #"\b(?:at|by|before|after|until|from)\s+\d|\b(?:not|at|by|on|before|after|until|from|since)$"#
    ].joined(separator: "|")

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    func recognize(using extract: @escaping @MainActor (String, String) async throws -> String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        cancel()
        let request = current, input = text, type = self.type
        recognizing = true
        message = nil
        work = _Concurrency.Task { [weak self] in
            guard !_Concurrency.Task.isCancelled else { return }
            do {
                let json = try await extract(input, type)
                guard let self, self.current == request, !_Concurrency.Task.isCancelled else { return }
                if var result = LifiDrafts.QuickProposal.decode(json), !result.title.isEmpty {
                    // Core 只认本地时间；只有日期或带时区的截止时间 Mac 也能正确读取，不必让用户修正。
                    if !result.isHabit, self.edits.dueAt != nil || LifiDrafts.isValidDue(result.dueAt) {
                        result.ready = true
                        result.message = ""
                    }
                    self.proposal = result
                    self.message = result.message.isEmpty ? nil : Self.localized(result.message)
                    // AI 识别到了单位、起止日期或特殊重复方式，但没有带过来。
                    self.doubts = result.isHabit && !result.ready ? [.schedule, .goal] : []
                    self.settle()
                } else if let reason = LifiDrafts.QuickProposal.decode(json)?.message, !reason.isEmpty {
                    // Core 不返回提案时会说明原因。一句话里有好几件事时，原来的预览也不能当成一件事直接添加。
                    self.message = Self.localized(reason)
                    if reason.hasPrefix("识别到多个") {
                        self.proposal = self.proposal?.unconfirmed(input.trimmingCharacters(in: .whitespacesAndNewlines))
                        self.doubts = [.content]
                    }
                } else {
                    self.message = String(localized: "AI 没有识别出内容，请修改后重试或展开补充")
                }
            } catch {
                guard let self, self.current == request, !_Concurrency.Task.isCancelled else { return }
                self.message = error is CancellationError ? nil : String(localized: "AI 识别失败：\(LifiErrorTexts.describe(error))")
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

/// 快速添加（与 iOS / 安卓相同）：输入一句话，实时预览成任务或习惯，时间、重复、提醒、备注和分类可以直接点标签改；
/// 本机先按规则识别（Core `QuickAddParser`），复杂表达可以点「AI 识别」；随时可以展开完整表单。
/// 不使用本地识别模型（Kivo）。
struct QuickAddSheet: View {
    let lifi: LifiAssistantStore
    let taskCommands: TaskCommands
    let habitCommands: HabitCommands
    let categoryCommands: CategoryCommands
    var openTaskEditor: (TaskDraft) -> Void
    var openHabitEditor: (HabitDraft) -> Void
    var onAdded: (String) -> Void
    var onClose: () -> Void

    @State var entry = QuickAddState()
    @FocusState private var focused: Bool
    @State private var finished = false
    @State private var categories: [CategoryItem] = []
    @State private var creatingCategory = false
    @Environment(\.palette) private var t

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("一句话，安排得明明白白", text: $entry.text, prompt: Text("例如：明天下午3点交报告 / 每天读书"))
                        .labelsHidden()
                        .focused($focused)
                        .onSubmit(submit)
                    Picker("类型", selection: $entry.type) {
                        Text("任务").tag("TASK")
                        Text("习惯").tag("HABIT")
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    if let title = entry.proposal?.title, !title.isEmpty {
                        LabeledContent(entry.isHabit ? "习惯" : "任务") {
                            Text(verbatim: title).lineLimit(3).help(title)
                        }
                    } else {
                        Text("输入后在这里实时预览").foregroundStyle(.secondary)
                    }
                    QuickAddChips(entry: entry, categories: categories, reloadCategories: reloadCategories) {
                        creatingCategory = true
                    }
                    if let problem = entry.problem { warning(problem) }
                    if let message = entry.message {
                        if entry.needsReview {
                            warning(message)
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
                // 底栏放不下四个带文字的按钮（弹窗会被撑宽），这个只用图标。
                ToolbarItem {
                    Button("展开完整表单", systemImage: "rectangle.expand.vertical") { expand() }
                        .labelStyle(.iconOnly)
                        .help("展开完整表单")
                }
                if LifiSettings.isEnabled {
                    ToolbarItem {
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
        .frame(width: 480, height: 420)
        .onAppear {
            focused = true
            reloadCategories()
        }
        .onDisappear { entry.cancel() }
        .sheet(isPresented: $creatingCategory) {
            NewCategorySheet(commands: categoryCommands, onCreated: { id in
                reloadCategories()
                entry.categoryId = id
                creatingCategory = false
            }, onCancel: { creatingCategory = false })
                .deadlinerTheme()
        }
    }

    private func warning(_ text: String) -> some View {
        Label { Text(text).foregroundStyle(.secondary) } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(t.error)
        }
        .font(.callout)
    }

    /// 选好的分类可能刚在别处删除，这时不再使用它。
    private func reloadCategories() {
        let latest = categoryCommands.list()
        categories = latest
        if let id = entry.categoryId, !latest.contains(where: { $0.id == id }) { entry.categoryId = nil }
    }

    private func expand() {
        guard !finished else { return }
        finished = true
        entry.cancel()
        reloadCategories()
        if entry.isHabit {
            var draft = entry.habitDraft
            if draft.name.isEmpty { draft.name = entry.text }
            openHabitEditor(draft)
        } else {
            var draft = entry.taskDraft
            if draft.title.isEmpty { draft.title = entry.text }
            openTaskEditor(draft)
        }
    }

    /// 输入框的回车和默认按钮可能先后触发，关闭前也可能又按一次回车：只添加或展开一次。
    private func submit() { entry.needsReview ? expand() : add() }

    private func add() {
        guard !finished, entry.canAdd else { return }
        reloadCategories()
        do {
            if entry.isHabit {
                let draft = entry.habitDraft
                try habitCommands.save(draft)
                finished = true
                onAdded(String(localized: "已开启习惯：\(draft.name)"))
            } else {
                let draft = entry.taskDraft
                try taskCommands.save(draft)
                finished = true
                onAdded(String(localized: "已添加任务：\(draft.title)"))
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
