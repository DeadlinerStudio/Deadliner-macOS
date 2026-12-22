import Foundation
import Shared

/// 执行 Lifi 请求的工具（与 iOS 的 ToolCallExecutor 相同的结果格式，回传给模型）。
/// - 读取任务 / 习惯：只读，返回摘要；
/// - 创建任务 / 习惯：只校验并生成草案（`pendingUserConfirmation`），真正写入由用户在对话中确认；
/// - 修改截止时间：直接写入（执行前已经征得用户同意）。
@MainActor
struct LifiToolExecutor {
    let database: DeadlinerDatabase
    let didChange: () -> Void

    struct Result: Equatable {
        let tool: String
        let json: String
        let message: String
        var pendingUserConfirmation = false
    }

    static func name(of call: ToolCall) -> String {
        switch call {
        case is ToolCall.ReadTasks: "read_tasks"
        case is ToolCall.CreateTask: "create_task"
        case is ToolCall.UpdateDeadline: "update_deadline"
        case is ToolCall.ReadHabits: "read_habits"
        case is ToolCall.CreateHabit: "create_habit"
        default: "unknown"
        }
    }

    /// 只读的工具（需要「允许读取」）。
    static func isRead(_ call: ToolCall) -> Bool { call is ToolCall.ReadTasks || call is ToolCall.ReadHabits }

    /// 会直接修改数据的工具（需要用户确认）。
    static func isWrite(_ call: ToolCall) -> Bool { call is ToolCall.UpdateDeadline }

    func execute(_ call: ToolCall, now: Date = Date()) -> Result {
        switch call {
        case let tool as ToolCall.ReadTasks:
            return readTasks(days: tool.timeRangeDays.map { Int(truncating: $0) }, status: tool.status, keywords: tool.keywords,
                             limit: Int(tool.limit), sort: tool.sort, now: now)
        case let tool as ToolCall.CreateTask:
            let name = tool.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return failure("create_task", "INVALID_ARGS", String(localized: "create_task 需要非空任务名称")) }
            let due = (tool.dueTime ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !due.isEmpty && LifiDrafts.parseDue(due) == nil {
                return encode("create_task", CreateTaskPayload(ok: false, task: nil, createdTasks: [],
                                                               items: [.init(ok: false, item: nil, message: String(localized: "dueTime 格式无效，需为 yyyy-MM-dd HH:mm"))],
                                                               summary: .init(total: 1, success: 0, failed: 1), pendingUserConfirmation: false),
                              message: String(localized: "任务草案无效"))
            }
            let item = TaskItemPayload(id: nil, name: name, due: due, note: tool.note ?? "")
            return encode("create_task", CreateTaskPayload(ok: true, task: item, createdTasks: [item], items: [.init(ok: true, item: item, message: nil)],
                                                           summary: .init(total: 1, success: 1, failed: 0), pendingUserConfirmation: true),
                          message: String(localized: "已生成任务草案，请确认是否创建"), pendingUserConfirmation: true)
        case let tool as ToolCall.UpdateDeadline:
            return updateDeadline(uid: tool.taskId, newDue: tool.newDueTime)
        case let tool as ToolCall.ReadHabits:
            return readHabits(keywords: tool.keywords)
        case let tool as ToolCall.CreateHabit:
            let name = tool.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return failure("create_habit", "INVALID_ARGS", String(localized: "create_habit 需要非空习惯名称")) }
            let lifetime = tool.goal.window.name == "LIFETIME"
            let item = HabitItemPayload(id: nil, name: name, period: Self.period(tool), timesPerPeriod: max(1, Int(tool.goal.targetCount)),
                                        goalType: lifetime ? "TOTAL" : "PER_PERIOD", totalTarget: lifetime ? Int(tool.goal.targetCount) : nil)
            return encode("create_habit", CreateHabitPayload(ok: true, habit: item, createdHabits: [item], items: [.init(ok: true, item: item, message: nil)],
                                                             summary: .init(total: 1, success: 1, failed: 0), pendingUserConfirmation: true),
                          message: String(localized: "已生成习惯草案，请确认是否创建"), pendingUserConfirmation: true)
        default:
            return failure("unknown", "UNSUPPORTED_TOOL", String(localized: "Lifi 请求了未支持的工具"))
        }
    }

    /// 回传给模型的旧版周期名（与 iOS 的结果格式相同），由新的 schedule / goal 推出，与 Core 的兼容字段规则一致。
    static func period(_ tool: ToolCall.CreateHabit) -> String {
        if tool.schedule.kind.name == "ONCE" { return "ONCE" }
        if tool.schedule.algorithmKey == HabitAlgorithms.shared.EBBINGHAUS_CLASSIC_V1 { return "EBBINGHAUS" }
        switch tool.goal.window.name {
        case "WEEK": return "WEEKLY"
        case "MONTH": return "MONTHLY"
        default: return "DAILY"
        }
    }

    static func denied(_ call: ToolCall) -> Result {
        let tool = name(of: call)
        let json = (try? String(data: JSONEncoder().encode(Failure(ok: false, errorCode: "USER_DENIED", message: String(localized: "用户拒绝了这次操作"))), encoding: .utf8))
            ?? #"{"ok":false,"errorCode":"USER_DENIED"}"#
        return Result(tool: tool, json: json, message: String(localized: "已拒绝"))
    }

    // MARK: - 读取任务（默认进行中、按截止时间升序、最多 20 条）
    // 进行中的任务与 Core `LifiToolExecutor`、安卓相同：天数只限制将来，已逾期和没有截止时间的总会读到。
    // 已完成和已放弃的任务仍只看前后各这么多天，否则最早完成的会占满名额。

    private func readTasks(days: Int?, status: String?, keywords: [String], limit: Int, sort: String?, now: Date) -> Result {
        let all = database.tasks.list().filter { !$0.isDeleted }.map(TaskItem.init(core:))
            .filter { $0.state != .archived && $0.state != .abandonedArchived }
        guard (days ?? 7) >= 0 else {
            return failure("read_tasks", "INVALID_ARGS", String(localized: "查询天数不能为负数。"))
        }
        let range = TimeInterval(days ?? 7) * 86400
        let words = keywords.map { $0.lowercased() }.filter { !$0.isEmpty }
        let want = Self.readStatus(status)
        func statusMatches(_ task: TaskItem) -> Bool {
            want == "OPEN" ? task.state == .active : want == "DONE" ? task.isCompleted : true
        }
        func keywordMatches(_ task: TaskItem) -> Bool {
            words.isEmpty || words.allSatisfy { "\(task.title) \(task.note)".lowercased().contains($0) }
        }
        var picked = all.filter { task in
            guard statusMatches(task), keywordMatches(task) else { return false }
            if days == 0 { return true }  // Core uses zero for an unrestricted date range.
            if task.state == .active { return task.dueAt.map { $0 <= now + range } ?? true }
            if let due = task.dueAt { return due >= now - range && due <= now + range }
            if let updated = task.updatedAt ?? task.createdAt { return updated >= now - range && updated <= now + range }
            return days == nil && !words.isEmpty
        }
        // Preserve the implicit query's fallback. Never expand an explicitly approved window.
        if days == nil && picked.isEmpty && words.isEmpty { picked = all.filter(statusMatches) }
        let cap = min(50, max(1, limit))
        if (sort ?? "").uppercased() == "UPDATED_DESC" {
            picked.sort { ($0.updatedAt ?? $0.dueAt ?? .distantPast) > ($1.updatedAt ?? $1.dueAt ?? .distantPast) }
        } else {
            // 放不下时留下离现在最近的：很久以前逾期的、没有截止时间的都不能挤掉快到期的。
            if picked.count > cap {
                func distance(_ task: TaskItem) -> TimeInterval { task.dueAt.map { abs($0.timeIntervalSince(now)) } ?? .infinity }
                picked.sort { (distance($0), $1.updatedAt ?? .distantPast) < (distance($1), $0.updatedAt ?? .distantPast) }
                picked = Array(picked.prefix(cap))
            }
            picked.sort {
                ($0.dueAt ?? .distantFuture, $1.updatedAt ?? .distantPast) < ($1.dueAt ?? .distantFuture, $0.updatedAt ?? .distantPast)
            }
        }
        picked = Array(picked.prefix(cap))
        // 已完成和已放弃的不算逾期或快到期。
        let dues = picked.filter { $0.state == .active }.compactMap(\.dueAt)
        let overdue = dues.filter { $0 < now }.count
        let soon = dues.filter { $0 >= now && $0 <= now + 86400 }.count
        let payload = ReadTasksPayload(
            tasks: picked.map { TaskDigest(id: $0.id, name: $0.title, due: $0.dueAt.map { TaskShareLink.localString($0) } ?? "",
                                           status: $0.isCompleted ? "DONE" : "OPEN", notePreview: String($0.note.prefix(40))) },
            summary: .init(count: picked.count, overdue: overdue, dueSoon24h: soon))
        return encode("read_tasks", payload, message: String(localized: "已读取任务 \(picked.count) 条（逾期 \(overdue)，24 小时内 \(soon)）"))
    }

    /// 没有指定或不认识的状态按「进行中」处理。
    static func readStatus(_ status: String?) -> String {
        let requested = (status ?? "OPEN").uppercased()
        return ["OPEN", "DONE", "ALL"].contains(requested) ? requested : "OPEN"
    }

    private func readHabits(keywords: [String]) -> Result {
        let words = keywords.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        let habits = database.habits.list().filter { habit in
            !habit.isDeleted && (words.isEmpty || words.allSatisfy { "\(habit.name) \(habit.description_ ?? "")".lowercased().contains($0) })
        }
        let payload = ReadHabitsPayload(
            habits: habits.map { HabitDigest(id: $0.uid, name: $0.name, period: $0.goal.window.name, timesPerPeriod: Int($0.goal.targetCount),
                                             goalType: $0.goal.window.name == "LIFETIME" ? "TOTAL" : "PER_PERIOD",
                                             totalTarget: $0.goal.window.name == "LIFETIME" ? Int($0.goal.targetCount) : nil,
                                             status: $0.status.name) },
            summary: .init(count: habits.count, active: habits.filter { $0.status.name == "ACTIVE" }.count,
                           archived: habits.filter { $0.status.name == "ARCHIVED" }.count))
        return encode("read_habits", payload, message: String(localized: "已读取习惯 \(habits.count) 条"))
    }

    private func updateDeadline(uid: String, newDue: String) -> Result {
        guard !uid.trimmingCharacters(in: .whitespaces).isEmpty else { return failure("update_deadline", "INVALID_ARGS", String(localized: "update_deadline 需要任务 ID")) }
        guard let due = LifiDrafts.parseDue(newDue) else { return failure("update_deadline", "INVALID_DATE", String(localized: "newDueTime 无法解析")) }
        guard let task = database.tasks.find(uid: uid), !task.isDeleted else { return failure("update_deadline", "TASK_NOT_FOUND", String(localized: "未找到任务 \(uid)")) }
        let updated = task.doCopy(uid: task.uid, title: task.title, note: task.note, startAt: task.startAt, dueAt: CoreClock.local(due),
                                  state: task.state, completedAt: task.completedAt, categoryUid: task.categoryUid, isStarred: task.isStarred,
                                  calendarEventId: task.calendarEventId, createdAt: task.createdAt, updatedAt: CoreClock.now(),
                                  isDeleted: false, subtasks: task.subtasks)
        let outcome = database.tasks.update(task: updated).outcome.name
        guard outcome == "APPLIED" || outcome == "NO_OP" else { return failure("update_deadline", outcome, String(localized: "无法修改这个任务的截止时间")) }
        didChange()
        // The user approved a date change. Keep the tool schema, but never attach private local notes.
        let item = TaskItemPayload(id: task.uid, name: task.title, due: TaskShareLink.localString(due), note: "")
        return encode("update_deadline", UpdateDeadlinePayload(ok: true, task: item), message: String(localized: "已更新截止时间：\(task.title)"))
    }

    private func failure(_ tool: String, _ code: String, _ message: String) -> Result {
        encode(tool, Failure(ok: false, errorCode: code, message: message), message: String(localized: "工具执行失败：\(message)"))
    }

    private func encode<T: Encodable>(_ tool: String, _ payload: T, message: String, pendingUserConfirmation: Bool = false) -> Result {
        let json = (try? String(data: JSONEncoder().encode(payload), encoding: .utf8)) ?? #"{"ok":false}"#
        return Result(tool: tool, json: json, message: message, pendingUserConfirmation: pendingUserConfirmation)
    }

    // MARK: - 结果格式（与 iOS 相同）

    private struct Failure: Codable { let ok: Bool; let errorCode: String; let message: String }
    struct TaskItemPayload: Codable { let id: String?; let name: String; let due: String; let note: String }
    private struct Summary: Codable { let total: Int; let success: Int; let failed: Int }
    private struct TaskResultItem: Codable { let ok: Bool; let item: TaskItemPayload?; let message: String? }
    private struct CreateTaskPayload: Codable {
        let ok: Bool; let task: TaskItemPayload?; let createdTasks: [TaskItemPayload]; let items: [TaskResultItem]
        let summary: Summary; let pendingUserConfirmation: Bool
    }
    private struct UpdateDeadlinePayload: Codable { let ok: Bool; let task: TaskItemPayload }
    private struct TaskDigest: Codable { let id: String; let name: String; let due: String; let status: String; let notePreview: String }
    private struct TaskSummary: Codable { let count: Int; let overdue: Int; let dueSoon24h: Int }
    private struct ReadTasksPayload: Codable { let tasks: [TaskDigest]; let summary: TaskSummary }
    struct HabitItemPayload: Codable {
        let id: String?; let name: String; let period: String; let timesPerPeriod: Int; let goalType: String; let totalTarget: Int?
    }
    private struct HabitResultItem: Codable { let ok: Bool; let item: HabitItemPayload?; let message: String? }
    private struct CreateHabitPayload: Codable {
        let ok: Bool; let habit: HabitItemPayload?; let createdHabits: [HabitItemPayload]; let items: [HabitResultItem]
        let summary: Summary; let pendingUserConfirmation: Bool
    }
    private struct HabitDigest: Codable {
        let id: String; let name: String; let period: String; let timesPerPeriod: Int; let goalType: String; let totalTarget: Int?; let status: String
    }
    private struct HabitSummary: Codable { let count: Int; let active: Int; let archived: Int }
    private struct ReadHabitsPayload: Codable { let habits: [HabitDigest]; let summary: HabitSummary }
}
