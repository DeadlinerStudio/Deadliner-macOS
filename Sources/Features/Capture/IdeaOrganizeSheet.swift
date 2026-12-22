import SwiftUI

/// 正在整理的一条或几条灵感。直接整理时按原文填表单；AI 整理时先提取名称、时间、重复和提醒。
/// 保存成功之前灵感一直留在列表里，取消不改动任何内容。
@MainActor
@Observable
final class IdeaOrganizer: Identifiable {
    enum Target { case task, habit }
    enum Phase: Equatable {
        case recognizing
        /// 可以编辑。`notice` 只在 AI 整理时有，说明哪些内容需要核对。
        case editing(notice: String?)
        case failed(String, Failure)
    }
    /// `setup`：还没启用或填好 AI；`outdated`：灵感在别处变了，结果没有使用。
    enum Failure { case setup, outdated, other }
    typealias Extract = @MainActor (String, String) async throws -> String

    let target: Target
    private(set) var phase = Phase.editing(notice: nil)
    private(set) var ideas: [CaptureStore.Idea]
    private(set) var task = TaskDraft()
    private(set) var habit = HabitDraft()
    @ObservationIgnored private var work: _Concurrency.Task<Void, Never>?

    var text: String { CaptureStore.mergedText(ideas) }

    init?(ideas: [CaptureStore.Idea], target: Target) {
        guard !ideas.isEmpty else { return nil }
        self.ideas = ideas
        self.target = target
        fillFromText()
    }

    /// 出错后改为直接整理，用灵感现在的正文。
    func organizeDirectly(in store: CaptureStore) {
        cancel()
        if reload(from: store) { fillFromText() }
    }

    /// 直接整理：第一行作名称，其余作备注。
    private func fillFromText(notice: String? = nil) {
        let parts = CaptureStore.titleAndNote(text)
        task = TaskDraft(title: parts.title, note: parts.note)
        habit = HabitDraft(name: parts.title, note: parts.note)
        phase = .editing(notice: notice)
    }

    func recognize(in store: CaptureStore, using extract: @escaping Extract) {
        cancel()
        guard reload(from: store) else { return }
        phase = .recognizing
        // 与 iOS 相同，几条之间只用换行连接：分隔线会让 AI 当成互不相关的几件事。
        let input = ideas.map(\.text).joined(separator: "\n"), kind = target == .habit ? "HABIT" : "TASK"
        work = _Concurrency.Task { [weak self] in
            let result: Result<String, Error>
            do { result = .success(try await extract(input, kind)) } catch { result = .failure(error) }
            guard let self, !_Concurrency.Task.isCancelled else { return }
            self.work = nil
            switch result {
            case .success(let json):
                self.dropIfOutdated(store)
                if self.phase == .recognizing { self.fill(json) }
            case .failure(let error):
                self.phase = .failed(Self.describe(error), error is LifiAssistantStore.LifiError ? .setup : .other)
            }
        }
    }

    /// 识别期间灵感在别处被修改、整理或删除时，不等结果，直接停下。
    func dropIfOutdated(_ store: CaptureStore) {
        guard phase == .recognizing else { return }
        let started = ideas
        if reload(from: store), ideas == started { return }
        cancel()
        phase = .failed(Self.outdated, .outdated)
    }

    /// 换成灵感现在的正文，几条里已经删掉或整理过的不再包含。一条都不剩时返回 false。
    private func reload(from store: CaptureStore) -> Bool {
        ideas = store.latest(Set(ideas.map(\.id)))
        if ideas.isEmpty { phase = .failed(Self.outdated, .outdated) }
        return !ideas.isEmpty
    }

    func cancel() {
        work?.cancel()
        work = nil
    }

    private func fill(_ json: String) {
        guard let result = LifiDrafts.QuickProposal.decode(json), !result.title.isEmpty else {
            let several = LifiDrafts.QuickProposal.decode(json)?.message.hasPrefix("识别到多个") == true
            fillFromText(notice: several
                ? String(localized: "AI 从原文里识别出好几件事，没有替你选。下面按原文填好，请补充时间；想分开记，可以取消后逐条整理。")
                : String(localized: "AI 没有识别出可用的内容。下面按原文填好，请补充后保存。"))
            return
        }
        // AI 没有写备注时，不止一行的原文整段放进备注，避免漏掉细节。
        let original = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = result.note.isEmpty && original.contains(where: \.isNewline) ? original : result.note
        task = result.taskDraft
        task.note = note
        habit = result.habitDraft
        habit.note = note
        let notice: String
        if target == .habit, !result.ready {
            notice = String(localized: "AI 识别到单位、起止日期或特殊的重复方式，但没有填进来，请对照原文补充。")
        } else if target == .task, !LifiDrafts.isValidDue(result.dueAt) {
            notice = String(localized: "AI 给出的截止时间无法识别，请对照原文设置。")
        } else {
            notice = String(localized: "由 AI 根据灵感填写，请核对后保存。")
        }
        phase = .editing(notice: notice)
    }

    private static var outdated: String { String(localized: "灵感已在别处修改、整理或删除，没有使用 AI 的结果。") }

    /// AI 出错时给用户看的说明。
    private static func describe(_ error: Error) -> String {
        if error is CancellationError { return String(localized: "AI 服务或对话已更改，没有使用这次的结果。请重试。") }
        return LifiErrorTexts.describe(error)
    }
}

/// 整理灵感的弹窗：AI 识别中、出错和编辑表单在同一个弹窗里切换。
struct IdeaOrganizeSheet: View {
    let organizer: IdeaOrganizer
    let store: CaptureStore
    let taskCommands: TaskCommands
    let categoryCommands: CategoryCommands
    let habitCommands: HabitCommands
    let categories: [CategoryItem]
    /// 没有时不能用 AI（直接整理）。
    var extract: IdeaOrganizer.Extract?
    var openAISettings: () -> Void = {}
    var onSaved: () -> Void
    var onClose: () -> Void
    @Environment(\.palette) private var t

    var body: some View {
        Group {
            switch organizer.phase {
            case .recognizing: progress
            case .failed(let message, let reason): failure(message, reason)
            case .editing(let notice): editor(notice.map { AIFilledNotice(message: $0, original: organizer.text) })
            }
        }
        .onChange(of: store.items) { organizer.dropIfOutdated(store) }
        .onDisappear { organizer.cancel() }
    }

    @ViewBuilder
    private func editor(_ notice: AIFilledNotice?) -> some View {
        switch organizer.target {
        case .task:
            let sheet = TaskEditorSheet(commands: taskCommands, categoryCommands: categoryCommands, draft: organizer.task,
                                        onSaved: onSaved, onClose: onClose)
            with(sheet) { $0.aiNotice = notice }
        case .habit:
            let sheet = HabitEditorSheet(commands: habitCommands, categories: categories, draft: organizer.habit,
                                         onSaved: onSaved, onClose: onClose)
            with(sheet) { $0.aiNotice = notice }
        }
    }

    private func with<V>(_ view: V, _ change: (inout V) -> Void) -> V {
        var copy = view
        change(&copy)
        return copy
    }

    private var progress: some View {
        page {
            Section {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(organizer.target == .habit ? "AI 正在提取名称、重复、目标和提醒…" : "AI 正在提取名称、截止时间和备注…")
                }
            } footer: {
                Text("原文会发送到「设置 → Lifi AI」中填写的服务。填好后由你核对，保存后灵感才移出列表。")
            }
        }
    }

    private func failure(_ message: String, _ reason: IdeaOrganizer.Failure) -> some View {
        page {
            Section {
                Label { Text(message).textSelection(.enabled) } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(t.error)
                }
                if !organizer.ideas.isEmpty {
                    HStack {
                        Spacer()
                        Button("直接整理") { organizer.organizeDirectly(in: store) }
                        if reason == .setup {
                            Button("打开设置", action: openAISettings).keyboardShortcut(.defaultAction)
                        } else if let extract {
                            Button("重试") { organizer.recognize(in: store, using: extract) }.keyboardShortcut(.defaultAction)
                        }
                    }
                }
            } footer: {
                if reason != .outdated { Text("灵感原样保留在列表中。") }
            }
        }
    }

    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        NavigationStack {
            Form {
                content()
                if !organizer.ideas.isEmpty {
                    Section("原文") {
                        Text(verbatim: organizer.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(organizer.target == .habit ? "AI 整理成习惯" : "AI 整理成任务")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: onClose) } }
        }
        // 与随后出现的编辑表单一样大，切换时弹窗不跳动。
        .frame(width: organizer.target == .habit ? 540 : 520, height: organizer.target == .habit ? 700 : 640)
    }
}

/// 编辑表单顶部：说明内容由 AI 填写，并附上原文以便对照。
struct AIFilledNotice: View {
    let message: String
    let original: String
    @State private var expanded = false

    var body: some View {
        Label(message, systemImage: "sparkles").fixedSize(horizontal: false, vertical: true)
        DisclosureGroup("原文", isExpanded: $expanded) {
            Text(verbatim: original).textSelection(.enabled).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
