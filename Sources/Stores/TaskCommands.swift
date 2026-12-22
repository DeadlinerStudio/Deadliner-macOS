import Foundation
import Shared

/// 编辑器里的任务草稿。新建时 `id` 为 nil。
struct TaskDraft: Equatable, Codable {
    struct Subtask: Identifiable, Equatable, Codable {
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
    struct Baseline: Equatable, Codable {
        var title: String
        var note: String
        var startAt: Date?
        var dueAt: Date?
        var categoryId: String?
        var isStarred: Bool
        var subtasks: [Subtask]
    }

    var isValid: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// 这次编辑把截止时间排到了开始时间之前。其他设备同步来的旧数据可能本来就这样，
    /// 只要这次没有改时间，就仍然可以编辑标题、子任务等其他内容。
    var hasInvalidDates: Bool {
        datesEdited && Self.isReversed(start: startAt, due: dueAt)
    }

    /// 界面只显示到分钟：打开日期面板又原样确认会去掉秒，不算改了时间。
    var datesEdited: Bool {
        guard let baseline else { return true }
        func same(_ a: Date?, _ b: Date?) -> Bool {
            guard let a, let b else { return a == nil && b == nil }
            return Calendar.current.isDate(a, equalTo: b, toGranularity: .minute)
        }
        return !same(startAt, baseline.startAt) || !same(dueAt, baseline.dueAt)
    }

    /// 与手机相同：截止早于开始才算错，两者相同可以保存。界面只显示到分钟，所以按分钟比较。
    static func isReversed(start: Date?, due: Date?) -> Bool {
        guard let start, let due else { return false }
        return Calendar.current.compare(due, to: start, toGranularity: .minute) == .orderedAscending
    }
}

enum TaskCommandError: LocalizedError, Equatable {
    case changedDuringShare
    case notFound
    case invalidTransition
    case focusTimerRunning
    case emptyTitle
    case dueBeforeStart
    case datesChangedElsewhere
    case noDeadline
    case deadlineChanged
    case subtaskNotFound

    var errorDescription: String? {
        switch self {
        case .changedDuringShare: String(localized: "任务已更新，请重新复制分享链接。")
        case .notFound: String(localized: "任务不存在，可能已在其他设备上删除")
        case .invalidTransition: String(localized: "当前状态下不能执行这个操作")
        case .focusTimerRunning: String(localized: "这个任务正在专注计时，请先结束计时")
        case .emptyTitle: String(localized: "标题不能为空")
        case .dueBeforeStart: String(localized: "截止时间不能早于开始时间")
        case .datesChangedElsewhere: String(localized: "编辑期间这个任务的时间已在别处改动，请取消后重新打开再修改")
        case .noDeadline: String(localized: "这个任务没有有效的截止时间")
        case .deadlineChanged: String(localized: "截止时间已在别处改动，请看过新的时间后再确认")
        case .subtaskNotFound: String(localized: "这条子任务已在别处删除，刚才的修改没有保存")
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
    private let session: String?
    private let task: Task_?
    private let habit: Habit_?
    private let records: [HabitRecord]
    private let focusIDs: Set<String>

    @MainActor
    init(targetId: String, title: String, isHabit: Bool, action: TaskAction?, delete: Bool,
         database: DeadlinerDatabase, writes: CoreWriteScope) {
        self.targetId = targetId
        self.title = title
        self.isHabit = isHabit
        self.action = action
        self.delete = delete
        session = writes.activeTimer?.session_uid
        task = isHabit ? nil : database.tasks.find(uid: targetId)
        habit = isHabit ? database.habits.find(uid: targetId) : nil
        records = isHabit && delete ? database.habits.records(habitUid: targetId) : []
        focusIDs = delete ? Self.history(database, id: targetId, isHabit: isHabit) : []
    }

    /// The bridge checks the session again inside Core. Also recheck the user's original selection
    /// so confirmation cannot authorize ending a replacement timer or removing newly edited data.
    @MainActor
    func isCurrent(database: DeadlinerDatabase, writes: CoreWriteScope, runningID: String?) -> Bool {
        guard let session, session == runningID else { return false }
        return writes.perform {
            guard let active = writes.activeTimer, active.session_uid == session,
                  (isHabit ? active.habit_uid : active.task_uid) == targetId else { return false }
            if delete && focusIDs != Self.history(database, id: targetId, isHabit: isHabit) { return false }
            if isHabit {
                return habit != nil && habit == database.habits.find(uid: targetId) &&
                    (!delete || records == database.habits.records(habitUid: targetId))
            }
            return task != nil && task == database.tasks.find(uid: targetId)
        }
    }

    static func history(_ database: DeadlinerDatabase, id: String, isHabit: Bool) -> Set<String> {
        Set(database.focusSessions.list().compactMap { session in
            guard !session.isDeleted else { return nil }
            if let target = session.target {
                return (target.kind.name == "HABIT") == isHabit && target.uid == id ? session.uid : nil
            }
            return !isHabit && session.taskUid == id ? session.uid : nil
        })
    }
}

/// 任务的写入命令。所有规则都由 Core 决定：
/// 状态转换走 `TaskRepository.applyAction`（内部是 TaskStateMachine），
/// 保存走 `create` / `update`（子任务随任务一起写入），删除走软删除。
@MainActor
final class TaskCommands {
    private let database: DeadlinerDatabase
    let writes: CoreWriteScope
    private let didChange: () -> Void
    /// 任务正在专注计时时由界面接手（确认后先结束计时再执行）；没有设置时报错。
    var onTimerConflict: ((TimerConflict) -> Void)?
    /// 进行中的任务被勾选完成后调用（完成动画）。取消完成、放弃等不调用。
    var onCompleted: ((String) -> Void)?

    init(database: DeadlinerDatabase, writes: CoreWriteScope = CoreWriteScope(), didChange: @escaping () -> Void) {
        self.database = database
        self.writes = writes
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
        try writes.checked { [self] in try persist(draft) }
    }

    private func persist(_ draft: TaskDraft) throws -> String {
        guard draft.isValid else { throw TaskCommandError.emptyTitle }
        let now = CoreClock.now()
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)

        if let uid = draft.id {
            guard let existing = database.tasks.find(uid: uid), !existing.isDeleted else { throw TaskCommandError.notFound }
            // 三方合并：用户没改的字段沿用数据库里的当前值（可能刚经同步更新），改过的字段用草稿。
            let base = draft.baseline
            func changed<T: Equatable>(_ mine: T, _ original: T?) -> Bool { base == nil || mine != original }
            let newStart = changed(draft.startAt, base?.startAt), newDue = changed(draft.dueAt, base?.dueAt)
            // 按合并后的结果检查：编辑期间另一端可能改了另一个时间，这时编辑器里看到的两个时间并没有颠倒。
            if draft.datesEdited, TaskDraft.isReversed(start: newStart ? draft.startAt : CoreDates.parseLocal(existing.startAt),
                                                       due: newDue ? draft.dueAt : CoreDates.parseLocal(existing.dueAt)) {
                throw draft.hasInvalidDates ? TaskCommandError.dueBeforeStart : .datesChangedElsewhere
            }
            let updated = existing.doCopy(
                uid: existing.uid,
                title: changed(draft.title, base?.title) ? title : existing.title,
                note: changed(draft.note, base?.note) ? draft.note : existing.note,
                startAt: newStart ? CoreClock.local(draft.startAt) : existing.startAt,
                dueAt: newDue ? CoreClock.local(draft.dueAt) : existing.dueAt,
                state: existing.state, completedAt: existing.completedAt,
                categoryUid: changed(draft.categoryId, base?.categoryId) ? draft.categoryId : existing.categoryUid,
                isStarred: changed(draft.isStarred, base?.isStarred) ? draft.isStarred : existing.isStarred,
                calendarEventId: existing.calendarEventId,
                createdAt: existing.createdAt, updatedAt: now, isDeleted: false,
                subtasks: mergedSubtasks(existing: existing.subtasks, draft: draft.subtasks, baseline: base?.subtasks, taskUid: uid, now: now)
            )
            try check(database.tasks.update(task: updated).outcome)
            writes.afterWrite(didChange)
            return uid
        }

        guard !draft.hasInvalidDates else { throw TaskCommandError.dueBeforeStart }
        let uid = PlatformIdentity.shared.doNewId()
        let task = Task_(
            uid: uid, title: title, note: draft.note,
            startAt: CoreClock.local(draft.startAt), dueAt: CoreClock.local(draft.dueAt),
            state: TaskState.active, completedAt: nil, categoryUid: draft.categoryId,
            isStarred: draft.isStarred, calendarEventId: nil, createdAt: now, updatedAt: now, isDeleted: false,
            subtasks: mergedSubtasks(existing: [], draft: draft.subtasks, baseline: nil, taskUid: uid, now: now)
        )
        database.tasks.create(task: task)
        writes.afterWrite(didChange)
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
        if archived > 0 { writes.afterWrite(didChange) }
        return archived
    }

    /// 延期，返回新的截止时间。Core 规定 1～168 小时或 1～7 天。
    /// `shown` 是确认前给用户看过的原截止时间：期间被别处改过就不执行，因为结果会和看到的不同。
    @discardableResult
    func postpone(_ uid: String, amount: Int, inHours: Bool, from shown: Date? = nil) throws -> Date? {
        guard let delay = Self.delay(amount, inHours: inHours) else { throw TaskCommandError.invalidTransition }
        return try writes.checked { [self] in
            if let shown, let task = item(uid) {
                guard task.state == .active else { throw TaskCommandError.invalidTransition }
                guard task.dueAt == shown else { throw TaskCommandError.deadlineChanged }
            }
            let result = database.tasks.postpone(taskUid: uid, delay: delay, occurredAt: CoreClock.now())
            switch result.outcome.name {
            case "APPLIED": writes.afterWrite(didChange)
            case "NOT_FOUND": throw TaskCommandError.notFound
            case "INVALID_DEADLINE": throw TaskCommandError.noDeadline
            default: throw TaskCommandError.invalidTransition
            }
            return CoreDates.parseLocal(result.task?.dueAt)
        }
    }

    /// 预览延期后的截止时间，与 `postpone` 用同一套 Core 计算；没有截止时间或数量超出范围时为 nil。
    static func postponed(_ due: Date?, amount: Int, inHours: Bool) -> Date? {
        guard let delay = delay(amount, inHours: inHours) else { return nil }
        return CoreDates.parseLocal(TaskDeadlineShift.shared.postponed(raw: CoreClock.local(due), delay: delay))
    }

    /// 一次最多能延多少（Core 的上限）。
    static func maximumDelay(inHours: Bool) -> Int {
        Int(TaskDeadlineDelay(amount: 1, unit: inHours ? TaskDeadlineUnit.hours : TaskDeadlineUnit.days).maximum)
    }

    private static func delay(_ amount: Int, inHours: Bool) -> TaskDeadlineDelay? {
        guard let value = Int32(exactly: amount) else { return nil }
        let delay = TaskDeadlineDelay(amount: value, unit: inHours ? TaskDeadlineUnit.hours : TaskDeadlineUnit.days)
        return delay.isValid ? delay : nil
    }

    // MARK: - 逐条修改子任务（任务详情）

    // 每次都取最新的任务，只改这一条再保存，期间在别处改动的内容都保留。

    func addSubtask(_ content: String, to uid: String) throws {
        guard var draft = draft(for: uid) else { throw TaskCommandError.notFound }
        draft.subtasks.append(.init(id: PlatformIdentity.shared.doNewId(), content: content, isCompleted: false))
        try save(draft)
    }

    func updateSubtask(_ id: String, of uid: String, _ change: (inout TaskDraft.Subtask) -> Void) throws {
        guard var draft = draft(for: uid) else { throw TaskCommandError.notFound }
        guard let index = draft.subtasks.firstIndex(where: { $0.id == id }) else { throw TaskCommandError.subtaskNotFound }
        change(&draft.subtasks[index])
        try save(draft)
    }

    func removeSubtask(_ id: String, of uid: String) throws {
        guard var draft = draft(for: uid) else { throw TaskCommandError.notFound }
        draft.subtasks.removeAll { $0.id == id }
        try save(draft)
    }

    func setStarred(_ uid: String, _ starred: Bool) throws {
        guard var draft = draft(for: uid) else { throw TaskCommandError.notFound }
        draft.isStarred = starred
        try save(draft)
    }

    /// 只在主线程读取 Core，压缩和封装在后台执行。复制前核对任务是否在等待时被修改。
    func shareLink(_ uid: String, format: TaskShareLink.Format) async throws -> String {
        try _Concurrency.Task.checkCancellation()
        guard let snapshot = draft(for: uid) else { throw TaskCommandError.notFound }
        let link = try await _Concurrency.Task.detached(priority: .userInitiated) {
            try TaskShareLink.encode(snapshot, format: format)
        }.value
        try _Concurrency.Task.checkCancellation()
        guard let current = draft(for: uid) else { throw TaskCommandError.notFound }
        guard current == snapshot else { throw TaskCommandError.changedDuringShare }
        return link
    }

    /// 归档删除确认可能停留到另一端已经取消归档之后。
    func deleteArchived(_ uid: String) throws {
        try writes.checked { [self] in
            guard let task = database.tasks.find(uid: uid), !task.isDeleted,
                  TaskStateMachine.shared.isVisibleInArchive(state: task.state) else { throw TaskCommandError.invalidTransition }
            try delete(uid)
        }
    }

    func delete(_ uid: String) throws {
        try writes.checked { [self] in
            let outcome = database.tasks.delete(uid: uid, updatedAt: CoreClock.now()).outcome
            if handledTimerConflict(outcome, uid: uid, action: nil, delete: true) { return }
            try check(outcome)
            writes.afterWrite(didChange)
        }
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
        writes.afterWrite(didChange)
        return true
    }

    private func handledTimerConflict(_ outcome: TaskActionOutcome, uid: String, action: TaskAction?, delete: Bool) -> Bool {
        guard outcome.name == "TIMER_REQUIRES_RESOLUTION", let onTimerConflict else { return false }
        let title = database.tasks.find(uid: uid)?.title ?? ""
        onTimerConflict(TimerConflict(targetId: uid, title: title, isHabit: false, action: action, delete: delete,
                                      database: database, writes: writes))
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
    /// - 文字与勾选状态分开合并。没有在本机调整顺序时，沿用远端顺序；
    /// - 别处删掉、而用户没改过的，保持删除。
    /// 新任务的顺序以草稿为准，sortOrder 依次编号。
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
        let current = existing.sorted { $0.sortOrder < $1.sortOrder }
        var items = draft
        if let baseline, baseline.map(\.id) == draft.map(\.id) {
            // 远端在编辑器打开后可能既改顺序又插入子任务，按数据库中的位置保留这两类变化。
            let mine = Dictionary(draft.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            items = current.compactMap { old in
                if let edited = mine[old.uid] { return edited }
                guard !old.isDeleted else { return nil }
                return .init(id: old.uid, content: old.content, isCompleted: old.isCompleted)
            }
            items += draft.filter { byId[$0.id] == nil }
        }
        var seen = Set<String>()
        for item in items where seen.insert(item.id).inserted {
            let content = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { continue }
            let old = byId[item.id]
            let initial = original?[item.id]
            if let initial, item == initial, old == nil || old?.isDeleted == true { continue }
            let useCurrentText = initial?.content == item.content && old?.isDeleted == false
            let useCurrentCheck = initial?.isCompleted == item.isCompleted && old?.isDeleted == false
            append(item.id, content: useCurrentText ? (old?.content ?? content) : content,
                   isCompleted: useCurrentCheck ? (old?.isCompleted ?? item.isCompleted) : item.isCompleted,
                   createdAt: old?.createdAt ?? now, old: old)
        }
        let kept = Set(result.map(\.uid))
        for old in current where !old.isDeleted && !kept.contains(old.uid) {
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
