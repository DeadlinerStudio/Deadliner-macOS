import Foundation
import Observation
import Shared

/// Lifi AI 对话（与 iOS / 安卓相同的智能体）：通过 Core 的 `IosLifiCore` 运行，工具调用在 Mac 上执行。
/// 读取任务 / 习惯需要用户允许（可以只允许一次、记住本次会话或永久开启）；
/// AI 提出的新任务 / 习惯先显示为草案，用户点「添加」才写入（开启「静默添加」时直接添加并可以撤回）。
/// 对话自动保存在本机（`LifiConversation`）：重新打开应用能接着聊，开始新对话或更换服务后存进历史，只能查看。
@MainActor
@Observable
final class LifiAssistantStore {
    struct Message: Identifiable, Equatable, Codable {
        enum Kind: Equatable, Codable {
            case user(String)
            case assistant(String)
            case notice(String)
            case error(String)
            /// 这一轮出错结束，可以重试。
            case failed(String)
            /// 这一轮被用户停止，或回答时应用退出了。
            case stopped
            case approval(id: String, title: String, detail: String, resolved: String?)
            case tasks([Proposal])
            case habits([HabitProposal])
        }
        var id = UUID()
        var kind: Kind
        /// 这条提示对应一次已经写入的修改（改了截止时间）。
        var wrote = false
    }

    struct Proposal: Identifiable, Equatable, Codable {
        let id = UUID()
        var draft: TaskDraft
        /// 保留 Core 写入后的完整快照，撤回前核对编辑和打卡。不会发送给模型。
        var receipt: Task_?
        private var savedId: String?
        /// 只显示结果，不能再添加或撤回：对话是恢复的、在历史里，或已经由重新处理的结果代替。
        private(set) var isClosed = false
        var addedId: String? { receipt?.uid ?? savedId }

        init(draft: TaskDraft) { self.draft = draft }

        mutating func close(added id: String?) {
            savedId = id
            receipt = nil
            isClosed = true
        }

        private enum CodingKeys: String, CodingKey { case draft, savedId, isClosed }
    }

    struct HabitProposal: Identifiable, Equatable, Codable {
        let id = UUID()
        var draft: HabitDraft
        var receipt: Habit_?
        private var savedId: String?
        private(set) var isClosed = false
        var addedId: String? { receipt?.uid ?? savedId }

        init(draft: HabitDraft) { self.draft = draft }

        mutating func close(added id: String?) {
            savedId = id
            receipt = nil
            isClosed = true
        }

        private enum CodingKeys: String, CodingKey { case draft, savedId, isClosed }
    }

    private(set) var messages: [Message] = [] { didSet { updatedAt = Date(); changed() } }
    /// 输入框里还没发出去的文字。
    var draft = "" { didSet { if draft != oldValue { changed() } } }
    /// 以前的对话，从新到旧。
    private(set) var history: [LifiConversation] = []
    private(set) var isRunning = false
    /// 正在进行的阶段（「正在思考」等）；开启「隐藏思考过程」时不显示。
    private(set) var status: String?
    /// 「今天」页「安排今天」发出的那条消息与时间：之后的回复直接显示在「今天」页的卡片里（也留在对话中，可以接着聊）。
    private(set) var briefMessageId: UUID?
    private(set) var briefDate: Date?

    @ObservationIgnored private let database: DeadlinerDatabase
    @ObservationIgnored private let taskCommands: TaskCommands
    @ObservationIgnored private let habitCommands: HabitCommands
    @ObservationIgnored private let didChange: () -> Void
    @ObservationIgnored private let provider: @MainActor (DeadlinerDatabase) throws -> LifiProvider
    @ObservationIgnored private var core: (any LifiClient)?
    @ObservationIgnored private var listener: Listener?
    @ObservationIgnored private var fingerprint: String?
    @ObservationIgnored private var generation = 0
    private struct ApprovalRequest {
        let toolID: String
        let call: ToolCall
        let task: Task_?
        let canRememberRead: Bool
    }
    private struct TaskTarget: Hashable { let title: String; let due: Date? }
    private struct TaskKey: Hashable {
        let target: TaskTarget
        let note: String

        init(_ draft: TaskDraft) {
            target = TaskTarget(title: draft.title, due: draft.dueAt)
            note = draft.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : draft.note
        }
    }
    private struct HabitKey: Hashable {
        let name, schedule, goal, tracking, unit, start: String
        let end, reminder: String?
        let count, increment, mask: Int

        @MainActor init(_ draft: HabitDraft) {
            name = draft.name
            schedule = draft.scheduleKind.rawValue
            start = HabitDates.string(draft.startOn)
            end = draft.endOn.map(HabitDates.string)
            mask = draft.scheduleKind == .weeklyDays ? draft.weekdaysMask : 0
            goal = draft.goalWindow.rawValue
            count = draft.targetCount
            tracking = draft.trackingMode.rawValue
            increment = draft.defaultIncrement
            unit = draft.unit
            reminder = draft.reminderEnabled ? HabitCommands.localTime(draft.reminderTime) : nil
        }
    }
    @ObservationIgnored private var pendingCalls: [String: ApprovalRequest] = [:]
    @ObservationIgnored private var handledTools = Set<String>()
    @ObservationIgnored private var presentedTasks = Set<TaskKey>()
    @ObservationIgnored private var presentedHabits = Set<HabitKey>()
    @ObservationIgnored private var turn = UUID()
    /// 本次会话已允许读取（「记住本会话」）。
    @ObservationIgnored private var sessionAllowsRead = false
    @ObservationIgnored private var streamedReply = false
    @ObservationIgnored private var conversationId = UUID()
    @ObservationIgnored private var updatedAt = Date()
    @ObservationIgnored private var saving: _Concurrency.Task<Void, Never>?
    /// 重新处理时，同一句话之前没有完成的几轮（消息标识），以及其中已经添加、现在还在的内容。
    @ObservationIgnored private var earlierAttempts = Set<UUID>()
    @ObservationIgnored private var addedTasks: [TaskKey: String] = [:]
    @ObservationIgnored private var addedHabits: [HabitKey: String] = [:]
    /// 之前已经写入过内容时，这一轮不静默添加，避免换个说法又加一遍。
    @ObservationIgnored private var holdsSilentAdd = false

    init(database: DeadlinerDatabase, taskCommands: TaskCommands, habitCommands: HabitCommands,
         provider: @escaping @MainActor (DeadlinerDatabase) throws -> LifiProvider = LifiProvider.configured,
         didChange: @escaping () -> Void) {
        self.provider = provider
        self.database = database
        self.taskCommands = taskCommands
        self.habitCommands = habitCommands
        self.didChange = didChange
        restore()
    }

    var canSend: Bool { !isRunning }

    // MARK: - 会话

    /// 配置变化时重新创建会话；没有配置时返回错误文字。
    private func ensureCore() -> String? {
        let source: LifiProvider
        do { source = try provider(database) }
        catch { close(); return error.localizedDescription }
        if core != nil && fingerprint == source.identity { return nil }
        close()
        core = source.connect()
        fingerprint = source.identity
        return nil
    }

    /// 快速添加用的 AI 识别（与 iOS 相同，走 Core 的 `IosQuickAddBridge`）。返回 `QuickAddProposal` 的 JSON。
    func extractQuickAdd(_ text: String, kind: String) async throws -> String {
        applyPendingProviderChange()
        if let problem = ensureCore() { throw LifiError(message: problem) }
        guard let core else { throw LifiError(message: String(localized: "Lifi 尚未初始化")) }
        let current = generation
        let json = try await core.extract(LifiSettings.extractionInput(text), kind: kind)
        guard generation == current, !_Concurrency.Task.isCancelled else { throw CancellationError() }
        return json
    }

    /// False means the composer must keep the user's unsent text.
    @discardableResult
    func send(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isRunning else { return false }
        applyPendingProviderChange()
        if let problem = ensureCore() {
            messages.append(Message(kind: .error(problem)))
            return false
        }
        guard let core else { return false }
        let prompt = prepareAttempt(text)
        messages.append(Message(kind: .user(text)))
        turn = UUID()
        let current = turn
        let listener = Listener { [weak self] event in
            _Concurrency.Task { @MainActor in self?.handle(event, turn: current) }
        }
        self.listener = listener
        core.start(listener: listener)
        handledTools.removeAll()
        presentedTasks.removeAll()
        presentedHabits.removeAll()
        isRunning = true
        streamedReply = false
        status = String(localized: "Lifi 正在思考…")
        _Concurrency.Task { [weak self] in
            guard let self, self.accepts(current) else { return }
            do {
                try await core.processInput(text: prompt)
            } catch {
                guard self.accepts(current) else { return }
                self.finish(.failed(LifiErrorTexts.describe(error)))
            }
        }
        return true
    }

    /// 最近一轮没有完成时，可以在这条消息下面重新处理。
    var retryMessageId: UUID? {
        guard !isRunning, let start = messages.lastIndex(where: \.isUser) else { return nil }
        return messages[start...].last(where: \.isUnfinished)?.id
    }

    /// 用上一句话再发一次。
    func retry() {
        guard retryMessageId != nil, let last = messages.last(where: \.isUser), case .user(let text) = last.kind,
              // 等待更换的服务在这里生效：旧对话已经存进历史，不能再发给新服务。
              !applyPendingProviderChange() else { return }
        let index = messages.count
        // 以前的「安排今天」写着当天的日期和日程，重试后也不是今天的建议。
        if send(text), last.id == briefMessageId, briefDate.map(Calendar.current.isDateInToday) == true { followBrief(from: index) }
    }

    /// 最近几轮（同一句话）里已经写入的内容会保留，重新处理前要告诉用户。
    var retryKeepsWrites: Bool {
        guard case .user(let text)? = messages.last(where: \.isUser)?.kind else { return false }
        return messages[attempts(text).start...].contains { message in
            switch message.kind {
            case .tasks(let items): items.contains { $0.addedId != nil }
            case .habits(let items): items.contains { $0.addedId != nil }
            default: message.wrote
            }
        }
    }

    /// 同一句话已经连续几轮没有完成，以及第一轮从哪条消息开始。
    private func attempts(_ text: String) -> (count: Int, start: Int) {
        var count = 0, start = messages.count
        while let index = messages[..<start].lastIndex(where: \.isUser), messages[index].kind == .user(text),
              messages[index..<start].contains(where: \.isUnfinished) {
            (count, start) = (count + 1, index)
        }
        return (count, start)
    }

    /// 发送前记下同一句话之前做到了哪里，返回真正发给模型的文字。
    /// 之前已经提出过草案或改过数据时要多说一句：Core 会拦住同一句话里重复的操作并报错，
    /// 而没添加的草案在重新打开应用后已经失效，不说明就再也要不回来。
    private func prepareAttempt(_ text: String) -> String {
        let (count, start) = attempts(text)
        earlierAttempts = Set(messages[start...].map(\.id))
        addedTasks = [:]
        addedHabits = [:]
        var acted = false
        for message in messages[start...] {
            switch message.kind {
            case .tasks(let items):
                acted = true
                for item in items {
                    guard let id = item.addedId, database.tasks.find(uid: id)?.isDeleted == false else { continue }
                    addedTasks[TaskKey(item.draft)] = id
                }
            case .habits(let items):
                acted = true
                for item in items {
                    guard let id = item.addedId, database.habits.find(uid: id)?.isDeleted == false else { continue }
                    addedHabits[HabitKey(item.draft)] = id
                }
            default: acted = acted || message.wrote
            }
        }
        holdsSilentAdd = retryKeepsWrites && count > 0
        guard acted else { return text }
        return text + "\n\n" + String(localized: "（第 \(count + 1) 次处理这条请求。已经添加或修改成功的内容不要重复；没有添加的草案已经作废，需要时请重新给出。）")
    }

    /// 「今天」页的「安排今天」：与在对话窗口里发送相同，只是不打开窗口，回复显示在卡片里。
    func sendBrief(_ prompt: String) {
        guard canSend else { return }
        applyPendingProviderChange()
        let index = messages.count
        send(prompt)
        followBrief(from: index)
    }

    /// 没能发出去时，这里是说明原因的那条消息，卡片一样会显示。
    private func followBrief(from index: Int) {
        guard messages.indices.contains(index) else { return }
        briefMessageId = messages[index].id
        briefDate = Date()
    }

    /// 「安排今天」这一轮的状态（给「今天」页的卡片）；还没有安排过，或对话已经清空时为 nil。
    var brief: TodayLifiBrief? {
        guard let start = briefMessageId, let index = messages.firstIndex(where: { $0.id == start }) else { return nil }
        var reply = ""
        var proposals = 0
        var stopped = false
        var error: String?
        var failure: String?
        var approval: TodayLifiBrief.Approval?
        var isCurrent = true
        for message in messages[index...] {
            switch message.kind {
            case .user: isCurrent = message.id == start
            case .assistant(let text): reply += text
            case .error(let text): error = text
            case .failed(let text): failure = text
            case .stopped: stopped = true
            case .approval(let id, let title, let detail, nil):
                approval = .init(id: id, title: title, detail: detail, isRead: isReadApproval(id))
            case .tasks(let items): proposals += items.filter { !$0.isClosed }.count
            case .habits(let items): proposals += items.filter { !$0.isClosed }.count
            case .notice, .approval: break
            }
            if !isCurrent { break }
        }
        let phase: TodayLifiBrief.Phase
        if isCurrent, let approval { phase = .approval(approval) }
        else if isCurrent && isRunning { phase = .running(status) }
        else if let failure = failure ?? (reply.isEmpty ? error : nil) { phase = .failed(failure) }
        else { phase = .done }
        return TodayLifiBrief(phase: phase, reply: reply, proposals: proposals, stopped: stopped, date: briefDate)
    }

    func cancel() {
        guard isRunning else { return }
        // close detaches Core's event listener and shuts down the old run synchronously.
        close()
    }

    /// Closing a client does not rotate the persisted Core session. The old conversation moves to the
    /// read-only history and is never sent to the next provider. A changed provider may have been saved before startup.
    @discardableResult
    func applyPendingProviderChange(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.bool(forKey: LifiSettings.rotationPendingKey) else { return false }
        reset()
        defaults.removeObject(forKey: LifiSettings.rotationPendingKey)
        return true
    }

    /// 把当前对话存进历史，开始新的对话（记忆保留）。
    func reset() {
        close()
        archive(LifiConversation(id: conversationId, updatedAt: updatedAt, messages: LifiConversation.sealed(messages)))
        startOver()
    }

    /// 清空当前对话、历史和输入框里的文字（记忆保留）。
    func clearAll() {
        close()
        draft = ""
        clearHistory()
        startOver()
    }

    func deleteHistory(_ id: UUID) {
        history.removeAll { $0.id == id }
        LifiConversation.write(history, key: LifiConversation.historyKey, to: database)
    }

    func clearHistory() {
        history = []
        LifiConversation.write(history, key: LifiConversation.historyKey, to: database)
    }

    private func archive(_ conversation: LifiConversation) {
        guard conversation.hasContent else { return }
        history = Array(([conversation] + history.filter { $0.id != conversation.id }).prefix(LifiConversation.historyLimit))
        LifiConversation.write(history, key: LifiConversation.historyKey, to: database)
    }

    private func startOver() {
        startSession()
        conversationId = UUID()
        messages = []
        briefMessageId = nil
        briefDate = nil
        save()
    }

    /// 换一个 Core 会话。旧会话里存着发给过模型的上下文，以后不会再用，一起抹掉。
    /// 必须先换再抹：Core 读到空的会话内容会直接崩溃。
    private func startSession() {
        let memory = database.memory
        let old = memory.activeLifiSessionId()
        _ = memory.startNewLifiSession()
        for key in [old, "runtime_" + old, "runtime_v2_" + old] where memory.readSession(sessionId: key) != nil {
            memory.saveSession(sessionId: key, payload: "")
        }
    }

    // MARK: - 保存与恢复

    /// 逐字回答时改动很密，合并成最多每秒写一次。
    private func changed() {
        guard saving == nil else { return }
        saving = _Concurrency.Task { [weak self] in
            try? await _Concurrency.Task.sleep(for: .seconds(1))
            guard !_Concurrency.Task.isCancelled else { return }
            self?.save()
        }
    }

    private func save() {
        saving?.cancel()
        saving = nil
        // 正在回答时按「已停止」保存：应用意外退出后，恢复的对话不会一直显示在处理。
        let shown = isRunning ? messages + [Message(kind: .stopped)] : messages
        let conversation = LifiConversation(id: conversationId, updatedAt: updatedAt, messages: LifiConversation.sealed(shown))
        LifiConversation.write(LifiConversation.Current(sessionId: database.memory.activeLifiSessionId(), conversation: conversation,
                                                        draft: String(draft.prefix(LifiConversation.textLimit)),
                                                        briefId: briefMessageId, briefDate: briefDate),
                               key: LifiConversation.currentKey, to: database)
    }

    private func restore() {
        typealias Lossy = LifiConversation.Lossy
        history = (LifiConversation.read([Lossy<LifiConversation>].self, key: LifiConversation.historyKey, from: database) ?? [])
            .compactMap(\.value)
        let active = database.memory.activeLifiSessionId()
        var outdated = false
        if let saved = LifiConversation.read(LifiConversation.Current.self, key: LifiConversation.currentKey, from: database) {
            draft = saved.draft
            if saved.sessionId == active {
                conversationId = saved.conversation.id
                history.removeAll { $0.id == conversationId }
                messages = saved.conversation.messages
                updatedAt = saved.conversation.updatedAt
                briefMessageId = saved.briefId
                briefDate = saved.briefDate
            } else {
                archive(saved.conversation)
                outdated = true
            }
        }
        // 窗口里没有对话，模型却还留着以前的上下文（更新前没有保存，或内容已损坏）：看不到的话不能再发出去。
        if messages.isEmpty, database.memory.readSession(sessionId: active) != nil {
            startSession()
            outdated = true
        }
        saving?.cancel()
        saving = nil
        if outdated { save() }
    }

    func close() {
        generation &+= 1
        if isRunning { finish(.stopped) }
        if saving != nil { save() }
        sessionAllowsRead = false
        listener = nil
        fingerprint = nil
        let previous = core
        core = nil
        previous?.close()
    }

    private func accepts(_ current: UUID) -> Bool {
        isRunning && turn == current
    }

    private func finish(_ end: Message.Kind? = nil) {
        turn = UUID()
        isRunning = false
        status = nil
        if !pendingCalls.isEmpty {
            pendingCalls.removeAll()
            for index in messages.indices {
                guard case .approval(let id, let title, let detail, nil) = messages[index].kind else { continue }
                messages[index].kind = .approval(id: id, title: title, detail: detail, resolved: String(localized: "已失效"))
            }
        }
        if let end { messages.append(Message(kind: end)) }
    }

    // MARK: - 事件

    private func handle(_ event: CoreEvent, turn current: UUID) {
        guard accepts(current) else { return }
        switch event {
        case let event as CoreEvent.OnThinking:
            // 网络重试不算思考过程，隐藏思考过程时也要说明为什么在等。
            if event.phase == "retrying" || !UserDefaults.standard.bool(forKey: LifiSettings.hideThinkingKey) {
                status = event.message ?? Self.phaseText(agent: event.agentName, phase: event.phase)
            } else if status == Self.phaseText(agent: event.agentName, phase: "retrying") {
                status = String(localized: "Lifi 正在思考…")
            }
        case let event as CoreEvent.OnTextStream:
            streamedReply = true
            if case .assistant(let text) = messages.last?.kind {
                messages[messages.count - 1].kind = .assistant(text + event.chunk)
            } else {
                messages.append(Message(kind: .assistant(event.chunk)))
            }
        case let event as CoreEvent.OnToolRequest:
            handleTool(id: event.id, call: event.tool, mode: event.executionMode)
        case let event as CoreEvent.OnFinish:
            let result = event.result
            if !streamedReply, let reply = result.chatResponse?.trimmingCharacters(in: .whitespacesAndNewlines), !reply.isEmpty {
                messages.append(Message(kind: .assistant(reply)))
            }
            let valid = result.tasks.filter { LifiDrafts.isValidDue($0.dueAt) }
            if valid.count != result.tasks.count {
                messages.append(Message(kind: .error(String(localized: "任务草案无效"))))
            }
            present(tasks: valid.map(LifiDrafts.task), habits: result.habits.map(LifiDrafts.habit), isSummary: true)
            finish()
        case let event as CoreEvent.OnMemoryCommitted:
            for memory in event.addedMemories where !memory.trimmingCharacters(in: .whitespaces).isEmpty {
                messages.append(Message(kind: .notice(String(localized: "记住了：\(memory)"))))
            }
        case let event as CoreEvent.OnError:
            finish(.failed(LifiErrorTexts.describe(code: event.message)))
        default:
            break
        }
    }

    static func phaseText(agent: String, phase: String) -> String {
        switch phase.lowercased() {
        case "deciding", "thinking": String(localized: "\(agent) 正在思考…")
        case "tool", "waiting_tool", "awaiting_tool": String(localized: "\(agent) 正在等待工具结果…")
        case "responding", "streaming": String(localized: "\(agent) 正在组织回复…")
        case "retrying": String(localized: "网络暂时不可用，正在重试…")
        default: String(localized: "\(agent) 正在处理…")
        }
    }

    // MARK: - 工具

    private func handleTool(id: String, call: ToolCall, mode: CapabilityExecutionMode?) {
        // The effective mode can be present at either Core API boundary. Never trumps
        // all local preferences. Close this turn so a late summary cannot re-add a draft.
        guard mode != .never, call.executionMode != .never else {
            finish(.error(String(localized: "当前策略不允许执行此操作。")))
            close()
            return
        }
        // Even a replay can revoke a pending request with this id.
        guard handledTools.insert(id).inserted else { return }
        let read = LifiToolExecutor.isRead(call)
        let mayRemember = read && mode != .askuser && call.executionMode != .askuser
        let autoRead = mayRemember && (sessionAllowsRead || UserDefaults.standard.bool(forKey: LifiSettings.autoApproveReadKey))
        // Core marks normal create requests AskUser. These produce a confirmation card
        // unless the user has explicitly enabled silent creation. Updates always ask.
        if (read && !autoRead) || LifiToolExecutor.isWrite(call) {
            // Core tool IDs can be reused across runs. Only this specific, still visible approval can execute.
            let token = UUID().uuidString
            let target = (call as? ToolCall.UpdateDeadline).flatMap { database.tasks.find(uid: $0.taskId) }.flatMap { $0.isDeleted ? nil : $0 }
            pendingCalls[token] = ApprovalRequest(toolID: id, call: call, task: target, canRememberRead: mayRemember)
            var detail = Self.approvalDetail(call, canRememberRead: mayRemember)
            if let target {
                detail = String(localized: "任务：\(target.title)") + "\n" + detail
            }
            messages.append(Message(kind: .approval(id: token, title: Self.approvalTitle(call), detail: detail, resolved: nil)))
            status = String(localized: "等待你的确认")
            return
        }
        run(id: id, call: call)
    }

    enum Approval { case once, session, always, deny }

    func isReadApproval(_ token: String) -> Bool {
        pendingCalls[token]?.canRememberRead == true
    }

    func resolve(_ id: String, _ answer: Approval) {
        guard let call = pendingCalls[id]?.call else { return }
        if LifiToolExecutor.isWrite(call), answer == .once {
            taskCommands.writes.perform { [self] in resolveCurrent(id, answer) }
        } else {
            resolveCurrent(id, answer)
        }
    }

    private func resolveCurrent(_ id: String, _ answer: Approval) {
        guard isRunning, let request = pendingCalls[id] else { return }
        let call = request.call
        guard request.canRememberRead || answer == .once || answer == .deny else { return }
        if answer != .deny, let update = call as? ToolCall.UpdateDeadline,
           request.task == nil || database.tasks.find(uid: update.taskId) != request.task {
            finish(.failed(String(localized: "任务已更改或删除，请重新确认截止时间。")))
            close()
            return
        }
        pendingCalls[id] = nil
        let resolved: String
        switch answer {
        case .once: resolved = String(localized: "已允许一次")
        case .session: sessionAllowsRead = true; resolved = String(localized: "已允许（本次会话）")
        case .always: UserDefaults.standard.set(true, forKey: LifiSettings.autoApproveReadKey); resolved = String(localized: "已永久允许读取")
        case .deny: resolved = String(localized: "已拒绝")
        }
        if let index = messages.firstIndex(where: { if case .approval(let key, _, _, nil) = $0.kind { return key == id }; return false }),
           case .approval(_, let title, let detail, _) = messages[index].kind {
            messages[index].kind = .approval(id: id, title: title, detail: detail, resolved: resolved)
        }
        status = String(localized: "Lifi 正在思考…")
        if answer == .deny {
            submit(id: request.toolID, result: LifiToolExecutor.denied(call))
        } else {
            run(id: request.toolID, call: call)
        }
    }

    private func run(id: String, call: ToolCall) {
        var wrote = false
        let result = LifiToolExecutor(database: database) { [taskCommands, didChange] in
            wrote = true
            taskCommands.writes.afterWrite(didChange)
        }.execute(call)
        if !LifiToolExecutor.isRead(call) || !UserDefaults.standard.bool(forKey: LifiSettings.hideThinkingKey) {
            messages.append(Message(kind: .notice(result.message), wrote: wrote))
        }
        // The locked Core may emit the draft only through the tool request, with no draft in OnFinish.
        if result.pendingUserConfirmation {
            if let tool = call as? ToolCall.CreateTask {
                present(tasks: [LifiDrafts.task(title: tool.name, dueAt: tool.dueTime, note: tool.note)], habits: [])
            } else if let tool = call as? ToolCall.CreateHabit {
                let proposal = AiHabitProposal(name: tool.name, schedule: tool.schedule, goal: tool.goal,
                                              tracking: tool.tracking, reminder: tool.reminder)
                present(tasks: [], habits: [LifiDrafts.habit(proposal)])
            }
        }
        submit(id: id, result: result)
    }

    private func submit(id: String, result: LifiToolExecutor.Result) {
        guard let core else { return }
        let current = turn
        _Concurrency.Task { [weak self] in
            guard let self, self.accepts(current) else { return }
            do {
                try await core.submitToolResult(toolCallId: id, tool: result.tool, payload: result.json)
            } catch {
                guard self.accepts(current) else { return }
                self.finish(.failed(LifiErrorTexts.describe(error)))
            }
        }
    }

    static func approvalTitle(_ call: ToolCall) -> String {
        switch call {
        case is ToolCall.ReadTasks: String(localized: "允许读取任务列表？")
        case is ToolCall.ReadHabits: String(localized: "允许读取习惯列表？")
        case is ToolCall.UpdateDeadline: String(localized: "允许修改截止时间？")
        default: String(localized: "允许执行这次操作？")
        }
    }

    static func approvalDetail(_ call: ToolCall, canRememberRead: Bool = true) -> String {
        var lines: [String] = []
        if let reason = call.reason, !reason.isEmpty { lines.append(reason) }
        if let update = call as? ToolCall.UpdateDeadline {
            lines.append(String(localized: "新的截止时间：\(update.newDueTime)"))
        } else if LifiToolExecutor.isRead(call) {
            if let tasks = call as? ToolCall.ReadTasks {
                if let days = tasks.timeRangeDays?.intValue, days > 0 {
                    // 与 LifiToolExecutor.readTasks 的筛选一致，用户据此决定是否允许。
                    switch LifiToolExecutor.readStatus(tasks.status) {
                    case "OPEN": lines.append(String(localized: "包括今后 \(days) 天内到期、已逾期和没有截止时间的任务。"))
                    case "DONE": lines.append(String(localized: "时间范围为当前时间前后各 \(days) 天。"))
                    default: lines.append(String(localized: "进行中的任务包括今后 \(days) 天内到期、已逾期和没有截止时间的；其他任务只包括前后各 \(days) 天。"))
                    }
                } else {
                    lines.append(String(localized: "可能包含任意日期的任务。"))
                }
                lines.append(String(localized: "将发送最多 \(min(50, max(1, Int(tasks.limit)))) 个任务的标识、标题、截止时间、状态和备注前 40 个字符。"))
            } else {
                lines.append(String(localized: "将发送匹配习惯的标识、名称、目标和状态，包括已归档的习惯。"))
            }
            if canRememberRead {
                lines.append(String(localized: "为了回答你的问题，Lifi 需要查看相关内容。你可以只允许本次，也可以记住本会话，或直接永久开启自动确认。"))
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 提案

    private func present(tasks: [TaskDraft], habits: [HabitDraft], isSummary: Bool = false) {
        let silent = UserDefaults.standard.bool(forKey: LifiSettings.silentAddKey) && !holdsSilentAdd
        // Compare a summary with the preceding tool requests, never with its own siblings.
        let toolTargets = isSummary ? Set(presentedTasks.map(\.target)) : []
        var proposals: [Proposal] = []
        var attempted = false
        for draft in tasks where draft.isValid {
            let target = TaskTarget(title: draft.title, due: draft.dueAt)
            let echo = toolTargets.contains(target)
            let blank = draft.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            // Core sometimes omits notes in OnFinish. A changed note might be a correction:
            // keep it for review without silently duplicating the earlier write.
            if echo && blank { continue }
            let key = TaskKey(draft)
            guard presentedTasks.insert(key).inserted else { continue }
            var proposal = Proposal(draft: draft)
            if let id = addedTasks[key] {
                proposal.close(added: id)
            } else if silent && !echo {
                attempted = true
                add(&proposal)
            }
            proposals.append(proposal)
        }
        if !proposals.isEmpty {
            if proposals.contains(where: { !$0.isClosed }) { closeEarlierDrafts() }
            messages.append(Message(kind: .tasks(proposals)))
            if attempted { messages.append(Message(kind: .notice(String(localized: "已静默添加 \(proposals.filter { $0.addedId != nil }.count) 条任务，若有误可以撤回")))) }
        }
        let newHabits = habits.filter { draft in
            let key = HabitKey(draft)
            return draft.validationError == nil && presentedHabits.insert(key).inserted
        }
        if !newHabits.isEmpty {
            var proposals = newHabits.map { HabitProposal(draft: $0) }
            for index in proposals.indices {
                if let id = addedHabits[HabitKey(proposals[index].draft)] { proposals[index].close(added: id) }
                else if silent { add(&proposals[index]) }
            }
            if proposals.contains(where: { !$0.isClosed }) { closeEarlierDrafts() }
            messages.append(Message(kind: .habits(proposals)))
        }
    }

    /// 重新处理给出了新的草案：之前几轮里没添加的不再有效，免得同一件事添加两次。
    private func closeEarlierDrafts() {
        expire(addedId: nil) { [earlierAttempts] in earlierAttempts.contains($0.id) }
        earlierAttempts = []
    }

    private func expire(addedId: String?, in scope: (Message) -> Bool = { _ in true }) {
        for index in messages.indices where scope(messages[index]) {
            switch messages[index].kind {
            case .tasks(var items) where items.contains { $0.addedId == addedId }:
                for row in items.indices where items[row].addedId == addedId { items[row].close(added: nil) }
                messages[index].kind = .tasks(items)
            case .habits(var items) where items.contains { $0.addedId == addedId }:
                for row in items.indices where items[row].addedId == addedId { items[row].close(added: nil) }
                messages[index].kind = .habits(items)
            default: break
            }
        }
    }

    private func add(_ proposal: inout Proposal) {
        let draft = proposal.draft
        do {
            proposal.receipt = try taskCommands.writes.checked { [self] in
                let id = try taskCommands.save(draft)
                return database.tasks.find(uid: id)
            }
        } catch { messages.append(Message(kind: .error(error.localizedDescription))) }
    }

    private func add(_ proposal: inout HabitProposal) {
        let draft = proposal.draft
        do {
            proposal.receipt = try habitCommands.writes.checked { [self] in
                let id = try habitCommands.save(draft)
                return database.habits.find(uid: id)
            }
        } catch { messages.append(Message(kind: .error(error.localizedDescription))) }
    }

    /// 添加或撤回一条任务提案。
    func toggleTask(message: UUID, proposal: UUID) {
        taskCommands.writes.perform { [self] in
            updateTasks(message) { item in
                guard let receipt = item.receipt else { add(&item); return }
                let id = receipt.uid
                guard let task = database.tasks.find(uid: id), !task.isDeleted else { item.receipt = nil; return }
                guard task == receipt, TimerConflict.history(database, id: id, isHabit: false).isEmpty else {
                    messages.append(Message(kind: .notice(String(localized: "任务已有变更或专注记录，未撤回。请到任务页查看。"))))
                    return
                }
                do { try taskCommands.delete(id) }
                catch { messages.append(Message(kind: .error(error.localizedDescription))) }
                guard taskCommands.item(id) == nil else { return }
                item.receipt = nil
                // 重新处理时列出的同一条「已添加」也不再成立。
                expire(addedId: id)
            } where: { $0.id == proposal && !$0.isClosed }
        }
    }

    func addAllTasks(message: UUID) {
        updateTasks(message) { item in add(&item) } where: { $0.addedId == nil && !$0.isClosed }
    }

    func toggleHabit(message: UUID, proposal: UUID) {
        habitCommands.writes.perform { [self] in
            guard let index = messages.firstIndex(where: { $0.id == message }), case .habits(var items) = messages[index].kind,
                  let row = items.firstIndex(where: { $0.id == proposal && !$0.isClosed }) else { return }
            if let receipt = items[row].receipt {
                let id = receipt.uid
                if let habit = database.habits.find(uid: id), !habit.isDeleted {
                    guard habit == receipt, database.habits.records(habitUid: id).isEmpty,
                          TimerConflict.history(database, id: id, isHabit: true).isEmpty else {
                        messages.append(Message(kind: .notice(String(localized: "习惯已有变更、打卡或专注记录，未撤回。请到习惯页查看。"))))
                        return
                    }
                    habitCommands.delete(id)
                }
                if habitCommands.draft(for: id) == nil {
                    items[row].receipt = nil
                    expire(addedId: id)
                }
            } else {
                add(&items[row])
            }
            messages[index].kind = .habits(items)
        }
    }

    private func updateTasks(_ message: UUID, _ body: (inout Proposal) -> Void, where match: (Proposal) -> Bool) {
        guard let index = messages.firstIndex(where: { $0.id == message }), case .tasks(var items) = messages[index].kind else { return }
        for row in items.indices where match(items[row]) { body(&items[row]) }
        messages[index].kind = .tasks(items)
    }

    struct LifiError: LocalizedError { let message: String; var errorDescription: String? { message } }

    private final class Listener: IosLifiEventListener {
        let handler: (CoreEvent) -> Void
        init(handler: @escaping (CoreEvent) -> Void) { self.handler = handler }
        func onEvent(event: CoreEvent) { handler(event) }
    }
}
