import Foundation
import Observation
import Shared
import SwiftUI
import UserNotifications

/// 专注计时。开始、暂停、结束、结束并完成任务、习惯计时与打卡等规则都在 Core
/// （`IosFocusTimerStateBridge` / FocusTimerViewModel），与 iOS、Android 相同。
/// 正在进行的计时只保存在这台 Mac 上；结束后的专注记录随同步到其他设备。
@MainActor
@Observable
final class FocusTimerStore {
    /// 正在进行的计时。
    struct Running: Equatable {
        let sessionId: String
        let targetId: String
        let isHabit: Bool
        let title: String
        let isCountdown: Bool
        let isRunning: Bool
        let elapsedSeconds: Int
        let remainingSeconds: Int?
        let plannedSeconds: Int?
        let canPause: Bool
        let canResume: Bool
        let canFinish: Bool
        let canFinishAndComplete: Bool
        let canFinishAndRecord: Bool
        let habit: HabitContext?

        /// 倒计时显示剩余时间，正计时显示已用时间。
        var displaySeconds: Int { remainingSeconds ?? elapsedSeconds }

        /// 倒计时已过去的比例；正计时为 nil。
        var progress: Double? {
            guard let plannedSeconds, plannedSeconds > 0 else { return nil }
            return min(1, Double(elapsedSeconds) / Double(plannedSeconds))
        }
    }

    /// 习惯计时结束时打卡用的信息。
    struct HabitContext: Equatable {
        let name: String
        let isQuantity: Bool
        let unit: String?
        let completed: Int
        let target: Int
        let canRecord: Bool
        let updatedAt: String
        /// 打卡归属的日期（`yyyy-MM-dd`）：开始专注的那天，跨零点也不变。
        let occurredOn: String
    }

    /// 结果页能不能为这次专注打卡。
    enum HabitRecord: Equatable {
        case available(HabitContext)
        case recorded(amount: Int, unit: String?)
        case unavailable(String)
    }

    /// 刚结束的一次专注（计时窗显示结果，直到关闭或开始下一次）。
    struct Result: Equatable {
        let sessionId: String
        let title: String
        let seconds: Int
        /// 习惯专注的打卡情况；任务为 nil。
        let habitRecord: HabitRecord?
        /// 习惯专注归属的日期（`yyyy-MM-dd`）。
        let habitDay: String?
        let canCompleteTask: Bool
        let taskCompleted: Bool

        var isHabit: Bool { habitRecord != nil }
        var recordedHabit: Bool { if case .recorded = habitRecord { true } else { false } }
    }

    /// 计时窗正在选择目标；`target` 是从卡片打开时已经选好的那个。
    struct StartChoice: Equatable {
        let token = UUID()
        let target: FocusStore.Target?
    }

    private(set) var running: Running?
    /// 有没有计时在进行。只在变化时更新，卡片菜单和按钮用它，不会跟着计时每秒重画。
    private(set) var hasRunning = false
    private(set) var result: Result?
    /// 不为 nil 时计时窗显示目标选择。
    private(set) var choice: StartChoice?
    /// 正在填写的打卡数量。计时中和结果页共用，倒计时结束时已经输入的内容不会丢。
    var amountText = ""
    /// 打卡数量每次加减多少（习惯的默认增量）。
    private(set) var amountStep = 1
    private(set) var warning: String?
    private(set) var errorMessage: String?
    /// `errorMessage` 是为哪个任务或习惯开始专注时的失败；其他操作的失败为 nil。
    private(set) var errorTarget: FocusStore.Target?
    private(set) var isBusy = false
    /// Core 已经读完初始状态（之前的计时已核对）。
    private(set) var isLoaded = false

    @ObservationIgnored private let database: DeadlinerDatabase
    @ObservationIgnored private let alarm: FocusAlarmPort
    @ObservationIgnored private let didRecord: () -> Void
    @ObservationIgnored private var bridge: IosFocusTimerStateBridge?
    @ObservationIgnored private var ticker: Timer?
    /// 正在进行的重新读取有几次，以及读完再执行的命令（见 `command`）。
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var waiting: (() -> Void)?

    private struct Completed: Equatable {
        var session: String?
        var taskState: String?
        var recorded: Bool
    }
    /// 上一次看到的「刚结束的专注」，用来判断有没有变化；启动时已有的那条不算。
    @ObservationIgnored private var seenCompleted: Completed?
    /// 这里最近一次计时；只有它结束后才显示结果，关掉结果后为 nil。
    @ObservationIgnored private var timedSession: String?
    /// 打卡数量属于哪一次专注；换了一次才重新填入默认值。
    @ObservationIgnored private var amountSession: String?
    /// 发出命令后，下一次不忙的状态里的 outcome 才是这次命令的结果。
    @ObservationIgnored private var awaitingOutcome = false
    /// 这次命令是打卡：失败原因的说法与开始专注不同。
    @ObservationIgnored private var recordingHabit = false

    init(database: DeadlinerDatabase, alarm: FocusAlarmPort, didRecord: @escaping () -> Void) {
        self.database = database
        self.alarm = alarm
        self.didRecord = didRecord
    }

    func start() {
        guard bridge == nil else { return }
        let bridge = IosFocusTimerStateBridge(database: database, alarmPort: alarm)
        self.bridge = bridge
        bridge.start { [weak self, weak bridge] state in
            MainActor.assumeIsolated {
                guard let self, let bridge, self.bridge === bridge else { return }
                self.apply(state)
            }
        }
    }

    /// 应用回到前台或数据同步后：重新核对计时（倒计时可能已经结束）；没有计时时重新读取就够了。
    func reconcile() {
        if running != nil { bridge?.reconcile() } else { refresh() }
    }

    /// 退出前调用。Core 在后台线程读写数据库：最多等半秒让正在执行的命令和读取完成，再关闭桥接（之后数据库才关闭）。
    func stop() {
        let deadline = Date().addingTimeInterval(0.5)
        while isBusy || reads > 0, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        ticker?.invalidate()
        ticker = nil
        let old = bridge
        bridge = nil
        old?.close()
    }

    // MARK: - 选择目标

    /// 在计时窗里选择要专注的任务或习惯。已有计时在进行时不打开（计时窗显示那次计时）。
    func chooseStart(_ target: FocusStore.Target? = nil) {
        guard !hasRunning else { return }
        errorMessage = nil
        choice = StartChoice(target: target)
    }

    /// 取消选择；关闭计时窗时也调用，没有处理的失败原因不留到下次。
    func cancelChoice() {
        choice = nil
        errorMessage = nil
    }

    /// 任务、习惯或专注记录有变动后调用：习惯计时的打卡进度和正在显示的结果（能不能打卡、完成任务）重新核对。
    func refreshPending() {
        if result != nil || running?.isHabit == true { refresh() }
    }

    /// 重新读取。执行命令时不用读，命令完成后的状态就是最新的。
    private func refresh() {
        guard let bridge, !isBusy else { return }
        reads += 1
        // 空操作只重新读取，并在读完后回调；Core 的 refresh() 不告诉什么时候读完。
        bridge.executeLiveActivityAction(action: "", sessionUid: "", version: "") { [weak self, weak bridge] state in
            MainActor.assumeIsolated {
                guard let self, let bridge, self.bridge === bridge else { return }
                // 状态和上次一样时 Core 不会通知，但结果页还要按数据库重新核对。
                self.applyCompleted(state)
                self.reads -= 1
                guard self.reads == 0, let next = self.waiting else { return }
                self.waiting = nil
                self.isBusy = false
                next()
            }
        }
    }

    // MARK: - 命令

    /// 开始专注；`minutes` 为 nil 时正计时。
    func start(_ target: FocusStore.Target, minutes: Int?) {
        guard minutes.map({ (1...180).contains($0) }) ?? true else {
            errorMessage = Self.message(for: "INVALID_DURATION")
            errorTarget = target
            return
        }
        command(starting: target) {
            switch (target.isHabit, minutes.map { Int64($0 * 60) }) {
            case (false, let seconds?): $0.startCountdown(taskUid: target.id, plannedDurationSeconds: seconds)
            case (false, nil): $0.startStopwatch(taskUid: target.id)
            case (true, let seconds?): $0.startHabitCountdown(habitUid: target.id, plannedDurationSeconds: seconds)
            case (true, nil): $0.startHabitStopwatch(habitUid: target.id)
            }
        }
    }

    func startTask(_ taskId: String, minutes: Int?) { start(.init(id: taskId, isHabit: false), minutes: minutes) }
    func startHabit(_ habitId: String, minutes: Int?) { start(.init(id: habitId, isHabit: true), minutes: minutes) }

    func pause() { command { $0.pause() } }
    func resume() { command { $0.resume() } }
    func finish() { command { $0.finish() } }
    func finishAndCompleteTask() { command { $0.finishAndCompleteTask() } }
    func discard() { command { $0.discard() } }

    /// 结束习惯计时并打卡；计量习惯传入数量。
    func finishAndRecordHabit(amount: Int?) {
        guard let running, let habit = running.habit else { return }
        recordHabit(running.sessionId, habit: habit, amount: amount)
    }

    /// 结果页的「为本轮打卡」：给已经保存的这次专注补打卡。
    func recordSavedHabit(amount: Int?) {
        guard let result, case .available(let habit) = result.habitRecord else { return }
        recordHabit(result.sessionId, habit: habit, amount: amount)
    }

    /// `habit` 是用户确认时看到的内容；之后习惯又被改过时 Core 会拒绝，需要重新确认。
    private func recordHabit(_ sessionId: String, habit: HabitContext, amount: Int?) {
        guard amount.map({ $0 > 0 && Int32(exactly: $0) != nil }) ?? !habit.isQuantity else {
            errorMessage = Self.message(for: "HABIT_INVALID_AMOUNT")
            errorTarget = nil
            return
        }
        command(recording: true) {
            $0.finishAndRecordHabit(sessionUid: sessionId, amount: amount.map { KotlinInt(int: Int32($0)) },
                                    expectedHabitUpdatedAt: habit.updatedAt)
        }
    }

    /// 结果页的「完成任务」：把刚保存的专注对应的任务标记为完成。
    func completeSavedTask() {
        guard let result else { return }
        command { $0.completeSavedTask(sessionUid: result.sessionId) }
    }

    func dismissResult() {
        result = nil
        timedSession = nil
        errorMessage = nil
    }

    /// 任务正在计时、又要完成 / 放弃 / 归档 / 删除时：先结束并保存这次专注，再执行操作（Core 在同一事务里完成）。
    func resolveTaskChange(_ taskId: String, action: TaskAction?, delete: Bool, completion: @escaping (String?) -> Void) {
        guard let bridge, let running, running.targetId == taskId, !running.isHabit else { return completion(nil) }
        bridge.resolveConfirmedChange(targetUid: taskId, habit: false, delete: delete, taskAction: action,
                                      sessionUid: running.sessionId) { [weak self, weak bridge] outcome in
            MainActor.assumeIsolated {
                guard let self, let bridge, self.bridge === bridge else { return }
                self.didRecord()
                completion(Self.message(for: outcome.name))
            }
        }
    }

    /// 习惯正在计时、又要归档或删除时：先结束这次专注，再执行操作。
    func resolveHabitChange(_ habitId: String, delete: Bool, completion: @escaping (String?) -> Void) {
        guard let bridge, let running, running.targetId == habitId, running.isHabit else { return completion(nil) }
        bridge.resolveConfirmedChange(targetUid: habitId, habit: true, delete: delete, taskAction: nil,
                                      sessionUid: running.sessionId) { [weak self, weak bridge] outcome in
            MainActor.assumeIsolated {
                guard let self, let bridge, self.bridge === bridge else { return }
                self.didRecord()
                completion(Self.message(for: outcome.name))
            }
        }
    }

    /// 这个习惯是否正在计时（Core 不允许直接归档或删除正在计时的习惯）。
    func isTiming(habit habitId: String) -> Bool { running.map { $0.isHabit && $0.targetId == habitId } ?? false }

    /// 忙碌时的重复命令由 Core 忽略（FocusTimerViewModel 自己判断），这里不拦截。
    /// 正在重新读取时等读完再执行：Core 的状态不区分两者，读取的结果会被当成这次命令的结果。
    private func command(starting target: FocusStore.Target? = nil, recording: Bool = false,
                         _ body: @escaping (IosFocusTimerStateBridge) -> Void) {
        guard let bridge else { return }
        guard reads == 0 else {
            if waiting == nil { waiting = { [weak self] in self?.command(starting: target, recording: recording, body) } }
            isBusy = true
            return
        }
        errorMessage = nil
        errorTarget = target
        awaitingOutcome = true
        recordingHabit = recording
        body(bridge)
    }

    // MARK: - 状态

    private func apply(_ state: FocusTimerUiState) {
        isBusy = state.isBusy || waiting != nil
        if !state.isLoading { isLoaded = true }
        running = state.timer.map(Self.running)
        if hasRunning != (running != nil) { hasRunning = running != nil }
        if let running {
            timedSession = running.sessionId
            // 新的计时开始后，上一次的结果和目标选择才让位；没有开始成功时它们还在。
            if result != nil { result = nil }
            if choice != nil { choice = nil }
            if running.isHabit { prepareAmount(session: running.sessionId, habitId: running.targetId) }
        }
        warning = (state.timer?.warning ?? state.warning).map { Self.warningText($0.name) }
        if let error = state.error, !error.isEmpty { errorMessage = error }
        if awaitingOutcome, !state.isBusy, !state.isLoading {
            awaitingOutcome = false
            if let outcome = state.lastOutcome,
               let message = recordingHabit ? Self.recordMessage(for: outcome.name) : Self.message(for: outcome.name) {
                errorMessage = message
                // 选好的目标可能刚被完成或删除，列表跟着更新。
                if choice != nil { didRecord() }
            }
        }
        applyCompleted(state)
        updateTicker()
    }

    /// 新结束的专注：显示结果，并让列表、专注记录和统计刷新。正在显示的结果随习惯、任务的变化更新。
    private func applyCompleted(_ state: FocusTimerUiState) {
        let session = state.lastCompletedSession
        let now = Completed(session: session?.uid, taskState: state.lastCompletedTaskState?.name, recorded: session?.habitRecordedAmount != nil)
        guard let seen = seenCompleted else {
            // 第一次收到状态：记下已有的，不当作新结果。
            if !state.isLoading { seenCompleted = now }
            return
        }
        if now != seen {
            seenCompleted = now
            didRecord()
        }
        // Core 没有「刚结束的专注」时会补上库里最近的一条，可能是更早的，也可能是刚从手机同步来的，都不显示。
        guard let session, session.uid == timedSession else { return }
        let next = makeResult(session, state)
        if next != result { result = next }
    }

    private func makeResult(_ session: FocusSession, _ state: FocusTimerUiState) -> Result {
        let isHabit = session.boundTarget.kind.name == "HABIT"
        if isHabit { prepareAmount(session: session.uid, habitId: session.boundTarget.uid) }
        // Core 状态里的专注是结束时的那份，之后可能已在别处改短、删除或打过卡，所以重新读一次。
        let saved = database.focusSessions.find(uid: session.uid)
        return Result(
            sessionId: session.uid,
            title: session.targetTitleSnapshot,
            seconds: Int((saved ?? session).durationSeconds),
            habitRecord: isHabit ? habitRecord(saved, context: state.habitRecordContext.map(Self.habit)) : nil,
            habitDay: session.habitOccurredOn,
            canCompleteTask: state.canCompleteLastTask,
            taskCompleted: state.lastCompletedTaskState?.name == "COMPLETED"
        )
    }

    /// 能不能为这次专注打卡，不能时说明原因。判断用 Core 的规则；这里只把结果换成文字。
    private func habitRecord(_ saved: FocusSession?, context: HabitContext?) -> HabitRecord {
        guard let saved, !saved.isDeleted else {
            return .unavailable(String(localized: "这次专注记录已经删除，不能再打卡"))
        }
        let habit = database.habits.find(uid: saved.boundTarget.uid)
        // habitOccurredOn 是这次专注归属的日期，每个习惯专注都有；只有打过卡才有数量。
        if let amount = saved.habitRecordedAmount {
            return .recorded(amount: amount.intValue, unit: habit?.tracking.mode.name == "QUANTITY" ? habit?.tracking.unit ?? "" : nil)
        }
        guard let habit, !habit.isDeleted, let context else { return .unavailable(String(localized: "习惯已删除，不能打卡")) }
        let today = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date())
        let decision = HabitFocusPolicy.shared.recordDecision(
            habit: habit, records: database.habits.records(habitUid: habit.uid), occurredOn: context.occurredOn,
            today: Kotlinx_datetimeLocalDate(year: Int32(today.year!), month: Int32(today.month!), day: Int32(today.day!)),
            amount: context.isQuantity ? KotlinInt(int: 1) : nil
        )
        let day = HabitDates.monthDay(context.occurredOn)
        switch decision.outcome.name {
        case "APPLIED": return .available(context)
        case "NO_OP" where (decision.targetCountForDay?.intValue ?? 0) > 0: return .unavailable(String(localized: "\(day)已经打过卡，不用再打"))
        case "NO_OP": return .unavailable(String(localized: "这个周期的目标已经达成，不用再打卡"))
        case "INACTIVE": return .unavailable(String(localized: "习惯已归档，不能打卡"))
        case "NOT_DUE": return .unavailable(String(localized: "\(day)不需要为这个习惯打卡"))
        case "FUTURE_DATE": return .unavailable(String(localized: "\(day)还没有到，请检查系统时间"))
        // 当天的数量已到上限。
        default: return .unavailable(Self.message(for: "HABIT_INVALID_AMOUNT") ?? "")
        }
    }

    /// 新的一次习惯专注：打卡数量先填习惯的默认增量，之后保留用户改过的内容。
    private func prepareAmount(session: String, habitId: String) {
        guard amountSession != session else { return }
        amountSession = session
        amountStep = max(1, Int(database.habits.find(uid: habitId)?.tracking.defaultIncrement ?? 1))
        amountText = String(amountStep)
    }

    /// 计时进行中每秒让 Core 重新计算显示时间（不写数据库）；倒计时到点由 Core 自动结束。
    private func updateTicker() {
        if running?.isRunning == true {
            guard ticker == nil else { return }
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.bridge?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            ticker = timer
        } else {
            ticker?.invalidate()
            ticker = nil
        }
    }

    private static func running(_ s: FocusTimerSnapshot) -> Running {
        let isHabit = s.target?.kind.name == "HABIT"
        return Running(
            sessionId: s.sessionUid,
            targetId: s.target?.uid ?? s.taskUid,
            isHabit: isHabit,
            title: s.taskTitle,
            isCountdown: s.mode.name == "COUNTDOWN",
            isRunning: s.state.name == "RUNNING",
            elapsedSeconds: Int(s.elapsedSeconds),
            remainingSeconds: s.remainingSeconds.map { Int(truncating: $0) },
            plannedSeconds: s.plannedDurationSeconds.map { Int(truncating: $0) },
            canPause: s.canPause,
            canResume: s.canResume,
            canFinish: s.canFinish,
            canFinishAndComplete: s.canFinishAndComplete,
            canFinishAndRecord: s.canFinishAndRecord,
            habit: s.habitRecordContext.map(habit)
        )
    }

    private static func habit(_ context: FocusHabitRecordContext) -> HabitContext {
        HabitContext(name: context.name, isQuantity: context.trackingMode.name == "QUANTITY", unit: context.unit,
                     completed: Int(context.completedCount), target: Int(context.targetCount), canRecord: context.canRecord,
                     updatedAt: context.habitUpdatedAt, occurredOn: context.occurredOn)
    }

    // MARK: - 打卡数量

    /// 输入框里的数量；空、0、小数、负数和过大的数为 nil，不能提交。
    var amount: Int? { Self.parseAmount(amountText) }

    /// 数量不能提交时的说明。
    var amountHint: String? {
        guard amount == nil else { return nil }
        let digits = Self.amountDigits(amountText)
        let tooLarge = !digits.isEmpty && digits.allSatisfy { ("0"..."9").contains($0) } && digits.contains { $0 != "0" }
        return tooLarge ? String(localized: "数量太大了") : String(localized: "请输入大于 0 的整数")
    }

    /// 大于 0 的整数，上限与 Core 相同（Int32）。中文输入法的全角数字也可以。
    static func parseAmount(_ text: String) -> Int? {
        let digits = amountDigits(text)
        // Int() 还接受「+5」，这里只要数字。
        guard digits.allSatisfy({ ("0"..."9").contains($0) }), let value = Int32(digits), value > 0 else { return nil }
        return Int(value)
    }

    private static func amountDigits(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? trimmed
    }

    /// 加减按钮：每次改变一个默认增量，结果始终大于 0。
    func stepAmount(up: Bool) {
        let value = amount ?? 0
        let next = up ? min(Int(Int32.max), value + amountStep) : value - amountStep
        if next > 0 { amountText = String(next) }
    }

    // MARK: - 文案

    static func message(for outcome: String) -> String? {
        switch outcome {
        case "APPLIED", "NO_OP": nil
        case "TASK_REQUIRED": String(localized: "请选择要专注的任务")
        case "TASK_NOT_FOUND": String(localized: "任务不存在，可能已在其他设备上删除")
        case "TASK_NOT_ACTIVE": String(localized: "只有进行中的任务可以开始专注")
        case "TIMER_ALREADY_ACTIVE": String(localized: "已经有一个正在进行的专注，请先结束它")
        case "TIMER_NOT_FOUND": String(localized: "这次专注已经结束")
        case "TIMER_REQUIRES_RESOLUTION": String(localized: "请先结束正在进行的专注")
        case "INVALID_DURATION": String(localized: "专注时长无效")
        case "CLOCK_ANOMALY": String(localized: "系统时间发生了变化，请检查时间设置后重试")
        case "HABIT_NOT_FOUND": String(localized: "习惯不存在，可能已在其他设备上删除")
        case "HABIT_NOT_ACTIVE": String(localized: "只有进行中的习惯可以开始专注")
        case "HABIT_NOT_DUE": String(localized: "这个习惯今天不需要打卡")
        case "HABIT_INVALID_AMOUNT": String(localized: "打卡数量无效")
        default: String(localized: "当前状态下不能执行这个操作")
        }
    }

    /// 打卡失败的原因；其余与 `message(for:)` 相同。
    static func recordMessage(for outcome: String) -> String? {
        switch outcome {
        case "INVALID_STATE": String(localized: "习惯刚刚有改动，请核对后重新打卡")
        // Core 对已归档和已删除的习惯给出同一个结果。
        case "HABIT_NOT_ACTIVE": String(localized: "习惯已归档或删除，不能打卡")
        case "HABIT_NOT_FOUND": String(localized: "习惯已删除，不能打卡")
        case "HABIT_NOT_DUE": String(localized: "那一天不需要为这个习惯打卡")
        case "TIMER_NOT_FOUND": String(localized: "这次专注记录已经删除，不能再打卡")
        default: message(for: outcome)
        }
    }

    static func warningText(_ warning: String) -> String {
        switch warning {
        case "CLOCK_ANOMALY": String(localized: "系统时间发生了变化，计时可能不准确")
        case "LONG_RUNNING": String(localized: "已经专注很久了，记得结束计时")
        case "EXCESSIVE_DURATION": String(localized: "这次计时过长，是否忘记结束了？")
        case "ALARM_UNAVAILABLE": String(localized: "无法安排倒计时结束提醒，请在设置中开启通知")
        default: String(localized: "计时状态异常")
        }
    }

    /// `1:05:09` / `25:00`。
    static func clock(_ seconds: Int) -> String {
        let s = max(0, seconds)
        let (h, m, sec) = (s / 3600, s % 3600 / 60, s % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }
}

/// 倒计时结束提醒：Core 在开始、暂停、继续、结束时调用（在后台线程）。
/// 使用独立的标识前缀，不会被任务 / 习惯提醒的重新排程清掉。
final class FocusAlarmScheduler: NSObject, FocusAlarmPort, @unchecked Sendable {
    static let prefix = "focus-timer."
    private let center: PendingNotificationCenter
    private let lock = NSLock()
    /// 这次运行期间排过的倒计时和它们的结束时间。
    private var scheduled: [String: Date] = [:]

    init(center: PendingNotificationCenter = SystemNotificationCenter.shared) { self.center = center }

    func scheduleCountdown(sessionUid: String, fireAt: String, taskTitle: String) -> FocusAlarmResult {
        guard UserDefaults.standard.bool(forKey: NotificationSettings.enabledKey) else {
            return FocusAlarmResult(succeeded: false, failureMessage: String(localized: "通知未开启"))
        }
        guard let date = CoreDates.parseInstant(fireAt) else {
            return FocusAlarmResult(succeeded: false, failureMessage: String(localized: "提醒时间无效"))
        }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "专注结束")
        content.body = String(localized: "「\(taskTitle)」的倒计时已经结束")
        content.sound = .default
        content.userInfo = ["ownerUid": sessionUid, "kind": "FOCUS_TIMER"]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
        lock.withLock { scheduled[sessionUid] = date }
        center.add(UNNotificationRequest(identifier: Self.prefix + sessionUid, content: content, trigger: trigger))
        return FocusAlarmResult(succeeded: true, failureMessage: nil)
    }

    func cancelCountdown(sessionUid: String) -> FocusAlarmResult {
        let id = Self.prefix + sessionUid
        center.remove([id])
        // 倒计时正常走完后 Core 也会调用这里，那时弹出的「专注结束」正是要给用户看的，留着；
        // 只有还没到点就取消、暂停或提前结束时，才连已弹出的一起清掉。
        if let end = lock.withLock({ scheduled.removeValue(forKey: sessionUid) }), end > Date() { center.removeDelivered([id]) }
        return FocusAlarmResult(succeeded: true, failureMessage: nil)
    }
}

extension EnvironmentValues {
    /// 专注计时（主窗口、计时窗与菜单栏面板共用）；测试与预览中为 nil。
    @Entry var focusTimer: FocusTimerStore?
}
