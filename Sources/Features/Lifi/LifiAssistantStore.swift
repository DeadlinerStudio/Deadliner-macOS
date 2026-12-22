import Foundation
import Observation
import Shared

/// Lifi AI 对话（与 iOS / 安卓相同的智能体）：通过 Core 的 `IosLifiCore` 运行，工具调用在 Mac 上执行。
/// 读取任务 / 习惯需要用户允许（可以只允许一次、记住本次会话或永久开启）；
/// AI 提出的新任务 / 习惯先显示为草案，用户点「添加」才写入（开启「静默添加」时直接添加并可以撤回）。
@MainActor
@Observable
final class LifiAssistantStore {
    struct Message: Identifiable, Equatable {
        enum Kind: Equatable {
            case user(String)
            case assistant(String)
            case notice(String)
            case error(String)
            case approval(id: String, title: String, detail: String, resolved: String?)
            case tasks([Proposal])
            case habits([HabitProposal])
        }
        let id = UUID()
        var kind: Kind
    }

    struct Proposal: Identifiable, Equatable {
        let id = UUID()
        var draft: TaskDraft
        /// 保留 Core 写入后的完整快照，撤回前核对编辑和打卡。不会发送给模型。
        var receipt: Task_?
        var addedId: String? { receipt?.uid }
    }

    struct HabitProposal: Identifiable, Equatable {
        let id = UUID()
        var draft: HabitDraft
        var receipt: Habit_?
        var addedId: String? { receipt?.uid }
    }

    private(set) var messages: [Message] = []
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
    private struct TaskKey: Hashable { let target: TaskTarget; let note: String }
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

    init(database: DeadlinerDatabase, taskCommands: TaskCommands, habitCommands: HabitCommands,
         provider: @escaping @MainActor (DeadlinerDatabase) throws -> LifiProvider = LifiProvider.configured,
         didChange: @escaping () -> Void) {
        self.provider = provider
        self.database = database
        self.taskCommands = taskCommands
        self.habitCommands = habitCommands
        self.didChange = didChange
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
                try await core.processInput(text: text)
            } catch {
                guard self.accepts(current) else { return }
                self.finish(error: String(localized: "请求失败：\(error.localizedDescription)"))
            }
        }
        return true
    }

    /// 「今天」页的「安排今天」：与在对话窗口里发送相同，只是不打开窗口，回复显示在卡片里。
    func sendBrief(_ prompt: String) {
        guard canSend else { return }
        applyPendingProviderChange()
        let index = messages.count
        send(prompt)
        guard messages.indices.contains(index), case .user = messages[index].kind else { return }
        briefMessageId = messages[index].id
        briefDate = Date()
    }

    /// 「安排今天」这一轮的状态（给「今天」页的卡片）；还没有安排过，或对话已经清空时为 nil。
    var brief: TodayLifiBrief? {
        guard let start = briefMessageId, let index = messages.firstIndex(where: { $0.id == start }) else { return nil }
        var reply = ""
        var proposals = 0
        var error: String?
        var approval: TodayLifiBrief.Approval?
        var isCurrent = true
        for message in messages[(index + 1)...] {
            switch message.kind {
            case .user: isCurrent = false
            case .assistant(let text): reply += text
            case .error(let text): error = text
            case .approval(let id, let title, let detail, nil):
                approval = .init(id: id, title: title, detail: detail, isRead: isReadApproval(id))
            case .tasks(let items): proposals += items.count
            case .habits(let items): proposals += items.count
            case .notice, .approval: break
            }
            if !isCurrent { break }
        }
        let phase: TodayLifiBrief.Phase
        if isCurrent, let approval { phase = .approval(approval) }
        else if isCurrent && isRunning { phase = .running(status) }
        else if let error, reply.isEmpty { phase = .failed(error) }
        else { phase = .done }
        return TodayLifiBrief(phase: phase, reply: reply, proposals: proposals, date: briefDate)
    }

    func cancel() {
        guard isRunning else { return }
        // close detaches Core's event listener and shuts down the old run synchronously.
        close()
        messages.append(Message(kind: .notice(String(localized: "已停止"))))
    }

    /// Closing a client does not rotate the persisted Core session. Keep old history locally
    /// but never load it into the next provider. A changed provider may have been saved before startup.
    @discardableResult
    func applyPendingProviderChange(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.bool(forKey: LifiSettings.rotationPendingKey) else { return false }
        reset()
        defaults.removeObject(forKey: LifiSettings.rotationPendingKey)
        return true
    }

    /// 清空对话并开始新的会话（记忆保留）。
    func reset() {
        close()
        _ = database.memory.startNewLifiSession()
        messages = []
        briefMessageId = nil
        briefDate = nil
    }

    func close() {
        generation &+= 1
        finish(error: nil)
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

    private func finish(error: String?) {
        turn = UUID()
        isRunning = false
        status = nil
        if !pendingCalls.isEmpty {
            pendingCalls.removeAll()
            for index in messages.indices {
                guard case .approval(let id, let title, let detail, nil) = messages[index].kind else { continue }
                messages[index].kind = .approval(id: id, title: title, detail: detail, resolved: String(localized: "已停止"))
            }
        }
        if let error { messages.append(Message(kind: .error(error))) }
    }

    // MARK: - 事件

    private func handle(_ event: CoreEvent, turn current: UUID) {
        guard accepts(current) else { return }
        switch event {
        case let event as CoreEvent.OnThinking:
            if !UserDefaults.standard.bool(forKey: LifiSettings.hideThinkingKey) {
                status = event.message ?? Self.phaseText(agent: event.agentName, phase: event.phase)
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
            finish(error: nil)
        case let event as CoreEvent.OnMemoryCommitted:
            for memory in event.addedMemories where !memory.trimmingCharacters(in: .whitespaces).isEmpty {
                messages.append(Message(kind: .notice(String(localized: "记住了：\(memory)"))))
            }
        case let event as CoreEvent.OnError:
            finish(error: event.message)
        default:
            break
        }
    }

    static func phaseText(agent: String, phase: String) -> String {
        switch phase.lowercased() {
        case "deciding", "thinking": String(localized: "\(agent) 正在思考…")
        case "tool", "waiting_tool", "awaiting_tool": String(localized: "\(agent) 正在等待工具结果…")
        case "responding", "streaming": String(localized: "\(agent) 正在组织回复…")
        default: String(localized: "\(agent) 正在处理（\(phase)）…")
        }
    }

    // MARK: - 工具

    private func handleTool(id: String, call: ToolCall, mode: CapabilityExecutionMode?) {
        // The effective mode can be present at either Core API boundary. Never trumps
        // all local preferences. Close this turn so a late summary cannot re-add a draft.
        guard mode != .never, call.executionMode != .never else {
            finish(error: String(localized: "当前策略不允许执行此操作。"))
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
            finish(error: String(localized: "任务已更改或删除，请重新确认截止时间。"))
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
        let result = LifiToolExecutor(database: database) { [taskCommands, didChange] in
            taskCommands.writes.afterWrite(didChange)
        }.execute(call)
        if !LifiToolExecutor.isRead(call) || !UserDefaults.standard.bool(forKey: LifiSettings.hideThinkingKey) {
            messages.append(Message(kind: .notice(result.message)))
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
                self.finish(error: String(localized: "工具结果回传失败：\(error.localizedDescription)"))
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
        let silent = UserDefaults.standard.bool(forKey: LifiSettings.silentAddKey)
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
            guard presentedTasks.insert(TaskKey(target: target, note: blank ? "" : draft.note)).inserted else { continue }
            var proposal = Proposal(draft: draft)
            if silent && !echo {
                attempted = true
                add(&proposal)
            }
            proposals.append(proposal)
        }
        if !proposals.isEmpty {
            messages.append(Message(kind: .tasks(proposals)))
            if attempted { messages.append(Message(kind: .notice(String(localized: "已静默添加 \(proposals.filter { $0.addedId != nil }.count) 条任务，若有误可以撤回")))) }
        }
        let newHabits = habits.filter { draft in
            let key = HabitKey(draft)
            return draft.validationError == nil && presentedHabits.insert(key).inserted
        }
        if !newHabits.isEmpty {
            var proposals = newHabits.map { HabitProposal(draft: $0) }
            if silent { for index in proposals.indices { add(&proposals[index]) } }
            messages.append(Message(kind: .habits(proposals)))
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
                if taskCommands.item(id) == nil { item.receipt = nil }
            } where: { $0.id == proposal }
        }
    }

    func addAllTasks(message: UUID) {
        updateTasks(message) { item in add(&item) } where: { $0.addedId == nil }
    }

    func toggleHabit(message: UUID, proposal: UUID) {
        habitCommands.writes.perform { [self] in
            guard let index = messages.firstIndex(where: { $0.id == message }), case .habits(var items) = messages[index].kind,
                  let row = items.firstIndex(where: { $0.id == proposal }) else { return }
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
                if habitCommands.draft(for: id) == nil { items[row].receipt = nil }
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
