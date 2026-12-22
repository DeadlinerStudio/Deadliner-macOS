import Foundation
import Shared

/// 编辑器里的习惯草稿。新建时 `id` 为 nil。
struct HabitDraft: Equatable, Codable {
    enum ScheduleKind: String, CaseIterable, Codable { case weeklyDays = "WEEKLY_DAYS", once = "ONCE", algorithm = "ALGORITHM" }
    enum GoalWindow: String, CaseIterable, Codable { case scheduledDay = "SCHEDULED_DAY", week = "WEEK", month = "MONTH", lifetime = "LIFETIME" }
    enum TrackingMode: String, Codable { case checkOff = "CHECK_OFF", quantity = "QUANTITY" }

    var id: String?
    var name = ""
    var note = ""
    var colorHex: String?
    var iconKey: String?
    var categoryId: String?
    var scheduleKind: ScheduleKind = .weeklyDays
    /// 周一为第 0 位（与 Core `HabitWeekdays` 一致）。
    var weekdaysMask = 0b111_1111
    var startOn = Calendar.current.startOfDay(for: Date())
    var endOn: Date?
    var goalWindow: GoalWindow = .scheduledDay
    var targetCount = 1
    var trackingMode: TrackingMode = .checkOff
    var unit = ""
    var defaultIncrement = 1
    var reminderEnabled = false
    var reminderTime = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()

    /// 打开编辑器时的值。只保留一层，避免长期持有 Core 的对象。
    final class Baseline: Equatable, Codable {
        let value: HabitDraft
        init(_ value: HabitDraft) { self.value = value }
        static func == (lhs: Baseline, rhs: Baseline) -> Bool { lhs.value == rhs.value }
    }
    var baseline: Baseline? = nil

    /// 不满足时返回原因。这些条件与 Core 构造 HabitSchedule / HabitGoal / HabitTracking 时的检查一致——
    /// Core 的检查会直接抛出 Kotlin 异常而导致崩溃，所以必须在交给 Core 之前拦下。
    var validationError: String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(localized: "名称不能为空") }
        if targetCount <= 0 { return String(localized: "目标次数必须大于 0") }
        if defaultIncrement <= 0 { return String(localized: "每次记录的数量必须大于 0") }
        if Int32(exactly: targetCount) == nil || Int32(exactly: defaultIncrement) == nil { return String(localized: "打卡数量无效") }
        if scheduleKind == .weeklyDays && !(1...0b111_1111).contains(weekdaysMask) { return String(localized: "请至少选择一天") }
        if let endOn, Calendar.current.startOfDay(for: endOn) < Calendar.current.startOfDay(for: startOn) { return String(localized: "结束日期不能早于开始日期") }
        return nil
    }
}

/// 习惯的写入命令：保存走 `HabitRepository.create` / `update`（与 Core HabitEditorViewModel.save 相同），
/// 归档 / 恢复走 `applyStatusAction`，删除走软删除。
@MainActor
final class HabitCommands {
    private let database: DeadlinerDatabase
    let writes: CoreWriteScope
    private let didChange: () -> Void
    /// 新建了一个今天不用打卡的习惯（它不会出现在今天的列表里，由界面告诉用户去哪找）。
    var onCreatedNotDueToday: ((HabitItem) -> Void)?

    init(database: DeadlinerDatabase, writes: CoreWriteScope = CoreWriteScope(), didChange: @escaping () -> Void) {
        self.database = database
        self.writes = writes
        self.didChange = didChange
    }

    /// 一个习惯今天的状态，由 Core 按当前数据计算。
    private func status(_ habit: Habit_) -> HabitItem? {
        HabitProjection.make(habits: [habit], records: database.habits.records(habitUid: habit.uid), today: HabitDates.string(Date())).today.first
    }

    func draft(for uid: String) -> HabitDraft? {
        guard let habit = database.habits.find(uid: uid), !habit.isDeleted else { return nil }
        var draft = HabitDraft()
        draft.id = habit.uid
        draft.name = habit.name
        draft.note = habit.description_ ?? ""
        draft.colorHex = habit.color.map { HabitItem.hex(fromArgb: $0.intValue) }
        draft.iconKey = habit.iconKey
        draft.categoryId = habit.categoryUid
        draft.scheduleKind = HabitDraft.ScheduleKind(rawValue: habit.schedule.kind.name) ?? .weeklyDays
        draft.weekdaysMask = habit.schedule.weekdaysMask?.intValue ?? 0b111_1111
        draft.startOn = HabitDates.date(habit.schedule.startOn) ?? draft.startOn
        draft.endOn = habit.schedule.endOn.flatMap(HabitDates.date)
        draft.goalWindow = HabitDraft.GoalWindow(rawValue: habit.goal.window.name) ?? .scheduledDay
        draft.targetCount = Int(habit.goal.targetCount)
        draft.trackingMode = habit.tracking.mode.name == "QUANTITY" ? .quantity : .checkOff
        draft.unit = habit.tracking.unit ?? ""
        draft.defaultIncrement = Int(habit.tracking.defaultIncrement)
        if let reminder = habit.reminder {
            draft.reminderEnabled = reminder.isEnabled
            draft.reminderTime = Self.time(from: reminder.localTime) ?? draft.reminderTime
        }
        draft.baseline = .init(draft)
        return draft
    }

    @discardableResult
    func save(_ draft: HabitDraft) throws -> String {
        try writes.checked { [self] in try persist(draft) }
    }

    private func persist(_ draft: HabitDraft) throws -> String {
        if let message = draft.validationError { throw HabitCommandError.invalid(message) }
        let now = CoreClock.now()
        let existing = draft.id.flatMap { database.habits.find(uid: $0) }
        if draft.id != nil && (existing == nil || existing?.isDeleted == true) { throw HabitCommandError.notFound }

        let original = draft.baseline?.value
        func unchanged<Value: Equatable>(_ key: KeyPath<HabitDraft, Value>) -> Bool {
            original.map { $0[keyPath: key] == draft[keyPath: key] } ?? false
        }
        // 日期、目标和计量方式各自成组，不能把来自两个版本的半套设置拼在一起。
        let useSchedule = unchanged(\.scheduleKind) && unchanged(\.startOn) && unchanged(\.endOn) && unchanged(\.weekdaysMask)
        let useGoal = unchanged(\.goalWindow) && unchanged(\.targetCount)
        let useTracking = unchanged(\.trackingMode) && unchanged(\.unit) && unchanged(\.defaultIncrement)
        let useReminder = unchanged(\.reminderEnabled) && unchanged(\.reminderTime)
        let schedule = (useSchedule ? existing?.schedule : nil) ?? HabitSchedule(
            kind: HabitScheduleKind.entries.first { $0.name == draft.scheduleKind.rawValue }!,
            startOn: HabitDates.string(draft.startOn),
            endOn: draft.endOn.map(HabitDates.string),
            weekdaysMask: draft.scheduleKind == .weeklyDays ? KotlinInt(int: Int32(draft.weekdaysMask)) : nil,
            algorithmKey: draft.scheduleKind == .algorithm ? HabitAlgorithms.shared.EBBINGHAUS_CLASSIC_V1 : nil
        )
        let goal = (useGoal ? existing?.goal : nil) ?? HabitGoal(
            window: HabitGoalWindow.entries.first { $0.name == draft.goalWindow.rawValue }!, targetCount: Int32(draft.targetCount))
        let unit = draft.unit.trimmingCharacters(in: .whitespacesAndNewlines)
        let tracking = (useTracking ? existing?.tracking : nil) ?? HabitTracking(
            mode: draft.trackingMode == .quantity ? HabitTrackingMode.quantity : HabitTrackingMode.checkOff,
            unit: draft.trackingMode == .quantity && !unit.isEmpty ? unit : nil,
            defaultIncrement: Int32(draft.trackingMode == .quantity ? draft.defaultIncrement : 1)
        )
        let reminder = useReminder ? existing?.reminder :
            (draft.reminderEnabled ? HabitReminder(localTime: Self.localTime(draft.reminderTime), isEnabled: true) : nil)
        let note = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)

        let habit = Habit_(
            uid: existing?.uid ?? PlatformIdentity.shared.doNewId(),
            name: unchanged(\.name) ? (existing?.name ?? draft.name) : draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
            description: unchanged(\.note) ? existing?.description_ : (note.isEmpty ? nil : note),
            color: unchanged(\.colorHex) ? existing?.color : draft.colorHex.flatMap(Self.argb).map { KotlinInt(int: $0) },
            iconKey: unchanged(\.iconKey) ? existing?.iconKey : draft.iconKey,
            categoryUid: unchanged(\.categoryId) ? existing?.categoryUid : draft.categoryId,
            schedule: schedule, goal: goal, tracking: tracking,
            status: existing?.status ?? HabitStatus.active,
            sortOrder: existing?.sortOrder ?? 0,
            reminder: reminder,
            createdAt: existing?.createdAt ?? now, updatedAt: now, isDeleted: false
        )
        if existing == nil {
            database.habits.create(habit: habit)
        } else {
            database.habits.update(habit: habit)
        }
        changed()
        if existing == nil, let onCreatedNotDueToday, let item = status(habit), !item.isDue {
            writes.afterWrite { onCreatedNotDueToday(item) }
        }
        return habit.uid
    }

    // MARK: - 打卡

    /// 对某一天执行 Core 的主操作（勾选或累加；完成后再执行会清除这一周期的记录）。
    /// 「全部习惯」和搜索结果使用：它们显示的是今天，与习惯页正在看哪一天无关。
    func applyPrimaryAction(_ uid: String, on date: String = HabitDates.string(Date())) throws {
        try writes.checked { [self] in
            guard existing(uid) != nil else { throw HabitCommandError.notFound }
            if try applied(database.habits.applyPrimaryRecordAction(habitUid: uid, occurredOn: date, occurredAt: CoreClock.now()).outcome.name) { changed() }
        }
    }

    /// 只往前记、不会清零：给那一天记一次，数量由 Core 的主操作决定，与习惯页点一次相同。
    /// 已经完成或那天已经勾选过的不动，返回 false；不能打卡时抛出原因。批量打卡和提醒上的「打卡」使用。
    @discardableResult
    func checkIn(_ uid: String, on day: String) throws -> Bool {
        try writes.checked { [self] in
            guard let habit = existing(uid), let date = HabitProjection.localDate(day),
                  let today = HabitProjection.localDate(HabitDates.string(Date())) else { throw HabitCommandError.notFound }
            let records = database.habits.records(habitUid: uid)
            let progress = HabitProgressEngine.shared.progress(habit: habit, records: records, on: date)
            if progress.isComplete { return false }
            let decision = HabitRecordCommandPolicy.shared.evaluate(
                habit: habit, records: records, command: HabitRecordCommandApplyPrimary(habitUid: uid, occurredOn: day), today: today)
            guard try applied(decision.outcome.name), let target = decision.targetCountForDay?.int32Value else { return false }
            let current = records.filter { $0.occurredOn == day && !$0.isDeleted && $0.status == .completed }.reduce(0) { $0 + $1.count }
            var amount = target - current
            // 每天多次的勾选习惯已有部分次数时，主操作是清零；这里改为补齐。
            if amount <= 0, habit.goal.window == .scheduledDay { amount = progress.targetCount - progress.completedCount }
            guard amount > 0, try applied(database.habits.addRecordAmount(habitUid: uid, occurredOn: day, amount: amount,
                                                                          occurredAt: CoreClock.now()).outcome.name) else { return false }
            changed()
            return true
        }
    }

    private func existing(_ uid: String) -> Habit_? {
        database.habits.find(uid: uid).flatMap { $0.isDeleted ? nil : $0 }
    }

    /// 打卡命令的结果：写入了返回 true，没有变化返回 false，其余抛出原因。
    private func applied(_ outcome: String) throws -> Bool {
        switch outcome {
        case "APPLIED": return true
        case "NO_OP": return false
        case "NOT_FOUND": throw HabitCommandError.notFound
        case "INACTIVE": throw HabitCommandError.invalid(String(localized: "习惯已归档，恢复后才能打卡"))
        case "NOT_DUE": throw HabitCommandError.invalid(String(localized: "这一天不用打卡"))
        case "FUTURE_DATE": throw HabitCommandError.invalid(String(localized: "还没到这一天，不能打卡"))
        default: throw HabitCommandError.invalid(String(localized: "这一天不能打卡"))
        }
    }

    // MARK: - 批量

    enum BatchAction: Equatable { case checkIn(date: String), archive, delete }

    struct BatchResult: Equatable {
        var done = 0
        /// 打卡时跳过的：之前已经打过卡。
        var skipped = 0
        var failures: [String] = []
    }

    /// 逐个执行，失败的记下原因并继续；全部写完才刷新一次界面。
    /// 正在专注计时的习惯放在最后，由界面确认是否先结束计时，不算进结果。
    func batch(_ action: BatchAction, _ habits: [HabitItem]) -> BatchResult {
        var result = BatchResult()
        holdsChanges = true
        var timing: [HabitItem] = []
        for habit in habits {
            do {
                switch action {
                case .checkIn(let date):
                    if try checkIn(habit.id, on: date) { result.done += 1 } else { result.skipped += 1 }
                case .archive, .delete:
                    if isTimed(habit.id) { timing.append(habit); continue }
                    if action == .archive { try archive(habit.id) } else { delete(habit.id) }
                    result.done += 1
                }
            } catch {
                result.failures.append(String(localized: "「\(habit.name)」：\(error.localizedDescription)"))
            }
        }
        holdsChanges = false
        if hasHeldChanges { hasHeldChanges = false; didChange() }
        for habit in timing { _ = handledTimerConflict(habit.id, delete: action == .delete) }
        return result
    }

    private var holdsChanges = false
    private var hasHeldChanges = false

    private func changed() {
        writes.afterWrite { [self] in
            if holdsChanges { hasHeldChanges = true } else { didChange() }
        }
    }

    /// 正在专注计时的习惯不能直接归档或删除（Core 会抛出异常），先交给界面确认结束计时。
    var isTiming: (String) -> Bool = { _ in false }
    var onTimerConflict: ((TimerConflict) -> Void)?

    func archive(_ uid: String) throws {
        try writes.checked { [self] in
            guard existing(uid) != nil else { throw HabitCommandError.notFound }
            if handledTimerConflict(uid, delete: false) { return }
            let outcome = database.habits.applyStatusAction(uid: uid, action: HabitStatusAction.archive, occurredAt: CoreClock.now()).outcome
            guard ["APPLIED", "NO_OP"].contains(outcome.name) else { throw HabitCommandError.notFound }
            changed()
        }
    }

    func delete(_ uid: String) {
        writes.perform { [self] in
            if handledTimerConflict(uid, delete: true) { return }
            database.habits.delete(uid: uid, updatedAt: CoreClock.now())
            changed()
        }
    }

    private func isTimed(_ uid: String) -> Bool { writes.activeTimer?.habit_uid == uid || isTiming(uid) }

    private func handledTimerConflict(_ uid: String, delete: Bool) -> Bool {
        guard isTimed(uid) else { return false }
        let title = draft(for: uid)?.name ?? ""
        onTimerConflict?(TimerConflict(targetId: uid, title: title, isHabit: true, action: nil, delete: delete,
                                       database: database, writes: writes))
        return true
    }

    // MARK: - Conversions

    /// `#RRGGBB` → 不透明的 ARGB 整数（Core 中习惯颜色的存储方式）。
    static func argb(_ hex: String) -> Int32? {
        let trimmed = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard trimmed.count == 6, let rgb = UInt32(trimmed, radix: 16) else { return nil }
        return Int32(bitPattern: 0xFF00_0000 | rgb)
    }

    /// 提醒时间 `HH:mm`（与 Core 的提醒时间格式一致）。
    static func localTime(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    static func time(from localTime: String) -> Date? {
        let parts = localTime.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        return Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: Date())
    }
}

enum HabitCommandError: LocalizedError, Equatable {
    case invalid(String)
    case notFound

    var errorDescription: String? {
        switch self {
        case .invalid(let message): message
        case .notFound: String(localized: "习惯不存在，可能已在其他设备上删除")
        }
    }
}
