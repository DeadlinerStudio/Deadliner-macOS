import Foundation
import Shared

/// 编辑器里的任务草稿。新建时 `id` 为 nil。
struct TaskDraft: Equatable {
    struct Subtask: Identifiable, Equatable {
        let id: String
        var content: String
        var isCompleted: Bool
    }

    var id: String?
    var title = ""
    var note = ""
    var startAt: Date?
    var dueAt: Date?
    var categoryId: String?
    var isStarred = false
    var subtasks: [Subtask] = []
    /// 是否进行中（只有进行中的任务可以开始专注）。
    var isActive = true
    /// 打开编辑时数据库里的内容。保存时与它比较，只写入用户改过的部分；
    /// 期间经同步或其他窗口改动的字段与子任务会被保留（三方合并）。新建任务时为 nil。
    var baseline: Baseline?

    /// 可编辑字段在打开编辑时的值。
    struct Baseline: Equatable {
        var title: String
        var note: String
        var startAt: Date?
        var dueAt: Date?
        var categoryId: String?
        var isStarred: Bool
        var subtasks: [Subtask]
    }

    var isValid: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

enum TaskCommandError: LocalizedError, Equatable {
    case notFound
    case invalidTransition
    case focusTimerRunning
    case emptyTitle
    case noDeadline

    var errorDescription: String? {
        switch self {
        case .notFound: String(localized: "任务不存在，可能已在其他设备上删除")
        case .invalidTransition: String(localized: "当前状态下不能执行这个操作")
        case .focusTimerRunning: String(localized: "这个任务正在专注计时，请先结束计时")
        case .emptyTitle: String(localized: "标题不能为空")
        case .noDeadline: String(localized: "这个任务没有有效的截止时间")
        }
    }
}

/// 任务或习惯正在专注计时、又要改变状态（完成、放弃、归档、删除）时，由界面确认是否先结束计时。
struct TimerConflict: Identifiable {
    let id = UUID()
    let targetId: String
    let title: String
    let isHabit: Bool
    let action: TaskAction?
    let delete: Bool
}

/// 任务的写入命令。所有规则都由 Core 决定：
/// 状态转换走 `TaskRepository.applyAction`（内部是 TaskStateMachine），
/// 保存走 `create` / `update`（子任务随任务一起写入），删除走软删除。
@MainActor
final class TaskCommands {
    private let database: DeadlinerDatabase
    private let didChange: () -> Void
    /// 任务正在专注计时时由界面接手（确认后先结束计时再执行）；没有设置时报错。
    var onTimerConflict: ((TimerConflict) -> Void)?
    /// 进行中的任务被勾选完成后调用（完成动画）。取消完成、放弃等不调用。
    var onCompleted: ((String) -> Void)?

    init(database: DeadlinerDatabase, didChange: @escaping () -> Void) {
        self.database = database
        self.didChange = didChange
    }

    /// 读取一条任务为草稿，供编辑器使用。
    func draft(for uid: String) -> TaskDraft? {
        guard let task = database.tasks.find(uid: uid), !task.isDeleted else { return nil }
        var draft = TaskDraft(
            id: task.uid,
            title: task.title,
            note: task.note,
            startAt: CoreDates.parseLocal(task.startAt),
            dueAt: CoreDates.parseLocal(task.dueAt),
            categoryId: task.categoryUid,
            isStarred: task.isStarred,
            subtasks: task.subtasks
                .filter { !$0.isDeleted }
                .sorted { $0.sortOrder < $1.sortOrder }
                .map { TaskDraft.Subtask(id: $0.uid, content: $0.content, isCompleted: $0.isCompleted) },
            isActive: task.state == TaskState.active
        )
        draft.baseline = TaskDraft.Baseline(title: draft.title, note: draft.note, startAt: draft.startAt, dueAt: draft.dueAt,
                                            categoryId: draft.categoryId, isStarred: draft.isStarred, subtasks: draft.subtasks)
        return draft
    }

    /// 读取一条任务（任务页列表中没有时使用，例如已归档）。
    func item(_ uid: String) -> TaskItem? {
        database.tasks.find(uid: uid).flatMap { $0.isDeleted ? nil : TaskItem(core: $0) }
    }

    /// 新建或保存任务，返回任务 uid。
    @discardableResult
    func save(_ draft: TaskDraft) throws -> String {
        guard draft.isValid else { throw TaskCommandError.emptyTitle }
        let now = CoreClock.now()
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)

        if let uid = draft.id {
            guard let existing = database.tasks.find(uid: uid), !existing.isDeleted else { throw TaskCommandError.notFound }
            // 三方合并：用户没改的字段沿用数据库里的当前值（可能刚经同步更新），改过的字段用草稿。
            let base = draft.baseline
            func changed<T: Equatable>(_ mine: T, _ original: T?) -> Bool { base == nil || mine != original }
            let updated = existing.doCopy(
                uid: existing.uid,
                title: changed(draft.title, base?.title) ? title : existing.title,
                note: changed(draft.note, base?.note) ? draft.note : existing.note,
                startAt: changed(draft.startAt, base?.startAt) ? CoreClock.local(draft.startAt) : existing.startAt,
                dueAt: changed(draft.dueAt, base?.dueAt) ? CoreClock.local(draft.dueAt) : existing.dueAt,
                state: existing.state, completedAt: existing.completedAt,
                categoryUid: changed(draft.categoryId, base?.categoryId) ? draft.categoryId : existing.categoryUid,
                isStarred: changed(draft.isStarred, base?.isStarred) ? draft.isStarred : existing.isStarred,
                calendarEventId: existing.calendarEventId,
                createdAt: existing.createdAt, updatedAt: now, isDeleted: false,
                subtasks: mergedSubtasks(existing: existing.subtasks, draft: draft.subtasks, baseline: base?.subtasks, taskUid: uid, now: now)
            )
            try check(database.tasks.update(task: updated).outcome)
            didChange()
            return uid
        }

        let uid = PlatformIdentity.shared.doNewId()
        let task = Task_(
            uid: uid, title: title, note: draft.note,
            startAt: CoreClock.local(draft.startAt), dueAt: CoreClock.local(draft.dueAt),
            state: TaskState.active, completedAt: nil, categoryUid: draft.categoryId,
            isStarred: draft.isStarred, calendarEventId: nil, createdAt: now, updatedAt: now, isDeleted: false,
            subtasks: mergedSubtasks(existing: [], draft: draft.subtasks, baseline: nil, taskUid: uid, now: now)
        )
        database.tasks.create(task: task)
        didChange()
        return uid
    }

    /// 勾选完成 / 取消完成（Core 中 MARK_COMPLETE 在两者之间切换）。
    func toggleComplete(_ uid: String) throws {
        let wasActive = database.tasks.find(uid: uid)?.state == TaskState.active
        guard try apply(TaskAction.markComplete, to: uid) else { return }
        if wasActive, database.tasks.find(uid: uid)?.state == TaskState.completed { onCompleted?(uid) }
    }

    /// 放弃 / 取消放弃（Core 中 MARK_GIVE_UP 在两者之间切换）。
    func toggleGiveUp(_ uid: String) throws { try apply(TaskAction.markGiveUp, to: uid) }

    func archive(_ uid: String) throws { try apply(TaskAction.markArchive, to: uid) }

    func unarchive(_ uid: String) throws { try apply(TaskAction.unarchive, to: uid) }

    /// 自动归档：把完成超过 `days` 天的任务一次归档，最后只通知一次刷新。返回归档的数量。
    @discardableResult
    func archiveExpired(days: Int, now: Date = Date()) -> Int {
        let tasks = database.tasks.list().filter { !$0.isDeleted }.map(TaskItem.init(core:))
        var archived = 0
        for uid in AutoArchive.due(tasks, days: days, now: now) {
            let outcome = database.tasks.applyAction(uid: uid, action: TaskAction.markArchive, occurredAt: CoreClock.now()).outcome
            if outcome.name == "APPLIED" { archived += 1 }
        }
        if archived > 0 { didChange() }
        return archived
    }

    /// 延期：Core 规定 1～168 小时或 1～7 天。
    func postpone(_ uid: String, amount: Int, inHours: Bool) throws {
        let delay = TaskDeadlineDelay(amount: Int32(amount), unit: inHours ? TaskDeadlineUnit.hours : TaskDeadlineUnit.days)
        guard delay.isValid else { throw TaskCommandError.invalidTransition }
        let result = database.tasks.postpone(taskUid: uid, delay: delay, occurredAt: CoreClock.now())
        switch result.outcome.name {
        case "APPLIED": didChange()
        case "NOT_FOUND": throw TaskCommandError.notFound
        case "INVALID_DEADLINE": throw TaskCommandError.noDeadline
        default: throw TaskCommandError.invalidTransition
        }
    }

    func setStarred(_ uid: String, _ starred: Bool) throws {
        guard var draft = draft(for: uid) else { throw TaskCommandError.notFound }
        draft.isStarred = starred
        try save(draft)
    }

    /// 生成任务的分享链接（与安卓相同的格式），复制到剪贴板。
    @discardableResult
    func copyShareLink(_ uid: String) throws -> String {
        guard let draft = draft(for: uid) else { throw TaskCommandError.notFound }
        let link = try TaskShareLink.encode(draft)
        TaskShareLink.copy(link)
        TaskShareLink.lastCopied = link
        return link
    }

    func delete(_ uid: String) throws {
        let outcome = database.tasks.delete(uid: uid, updatedAt: CoreClock.now()).outcome
        if handledTimerConflict(outcome, uid: uid, action: nil, delete: true) { return }
        try check(outcome)
        didChange()
    }

    /// Core 的状态机是否允许这个操作（用于决定菜单项是否可用）。
    static func canApply(_ action: TaskAction, to state: TaskItem.State) -> Bool {
        guard let coreState = TaskState.entries.first(where: { $0.name == state.rawValue }) else { return false }
        return TaskStateMachine.shared.apply(current: coreState, action: action) != nil
            && !TaskStateMachine.shared.isNoOp(state: coreState, action: action)
    }

    /// 返回是否已经执行（正在计时、交给界面确认时为 false）。
    @discardableResult
    private func apply(_ action: TaskAction, to uid: String) throws -> Bool {
        let outcome = database.tasks.applyAction(uid: uid, action: action, occurredAt: CoreClock.now()).outcome
        if handledTimerConflict(outcome, uid: uid, action: action, delete: false) { return false }
        try check(outcome)
        didChange()
        return true
    }

    private func handledTimerConflict(_ outcome: TaskActionOutcome, uid: String, action: TaskAction?, delete: Bool) -> Bool {
        guard outcome.name == "TIMER_REQUIRES_RESOLUTION", let onTimerConflict else { return false }
        let title = database.tasks.find(uid: uid)?.title ?? ""
        onTimerConflict(TimerConflict(targetId: uid, title: title, isHabit: false, action: action, delete: delete))
        return true
    }

    private func check(_ outcome: TaskActionOutcome) throws {
        switch outcome.name {
        case "APPLIED", "NO_OP": return
        case "NOT_FOUND": throw TaskCommandError.notFound
        case "TIMER_REQUIRES_RESOLUTION": throw TaskCommandError.focusTimerRunning
        default: throw TaskCommandError.invalidTransition
        }
    }

    /// 草稿中的子任务与数据库里的子任务合并。
    ///
    /// 有 `baseline`（打开编辑时的子任务）时按三方合并：
    /// - 用户删掉的（打开时有、草稿里没有）才标记删除；打开之后在别处新增的保留，排在后面；
    /// - 用户没改的子任务沿用数据库里的当前内容与完成状态（例如手机上刚勾选完成）；
    /// - 别处删掉、而用户没改过的，保持删除。
    /// 没有 `baseline` 时以草稿为准（草稿里没有的都标记删除）。顺序以草稿为准，sortOrder 依次编号。
    private func mergedSubtasks(existing: [TaskSubtask], draft: [TaskDraft.Subtask], baseline: [TaskDraft.Subtask]?,
                                taskUid: String, now: String) -> [TaskSubtask] {
        let byId = Dictionary(existing.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        let original = baseline.map { Dictionary($0.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
        var result: [TaskSubtask] = []
        var order: Int32 = 0
        func append(_ uid: String, content: String, isCompleted: Bool, createdAt: String, old: TaskSubtask?) {
            let changed = old.map { $0.content != content || $0.isCompleted != isCompleted || $0.sortOrder != order || $0.isDeleted } ?? true
            result.append(TaskSubtask(uid: uid, taskUid: taskUid, content: content, isCompleted: isCompleted, sortOrder: order,
                                      createdAt: createdAt, updatedAt: changed ? now : (old?.updatedAt ?? now), isDeleted: false))
            order += 1
        }
        for item in draft {
            let content = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { continue }
            let old = byId[item.id]
            let untouched = original?[item.id] == item
            if untouched {
                // 用户没动过：保留数据库里的当前状态。打开时有、现在没有（Core 读取时不返回已删除的子任务）
                // 或已标记删除，说明在别处删掉了，保持删除。
                guard let old, !old.isDeleted else { continue }
                append(old.uid, content: old.content, isCompleted: old.isCompleted, createdAt: old.createdAt, old: old)
            } else {
                append(item.id, content: content, isCompleted: item.isCompleted, createdAt: old?.createdAt ?? now, old: old)
            }
        }
        let kept = Set(result.map(\.uid))
        for old in existing.sorted(by: { $0.sortOrder < $1.sortOrder }) where !old.isDeleted && !kept.contains(old.uid) {
            let addedElsewhere = original != nil && original?[old.uid] == nil
            if addedElsewhere {
                append(old.uid, content: old.content, isCompleted: old.isCompleted, createdAt: old.createdAt, old: old)
            } else {
                result.append(TaskSubtask(uid: old.uid, taskUid: taskUid, content: old.content, isCompleted: old.isCompleted,
                                          sortOrder: old.sortOrder, createdAt: old.createdAt, updatedAt: now, isDeleted: true))
            }
        }
        return result
    }
}
