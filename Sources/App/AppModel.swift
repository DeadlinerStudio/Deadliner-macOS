import AppKit
import Foundation
import Observation
import Shared

/// 应用级状态：Core 容器、各页面的订阅层与写入命令、当前页面。
/// 任何写入完成后调用 `refreshAll()`，让所有页面重新读取 Core。
@MainActor
@Observable
final class AppModel {
    enum Page: String, CaseIterable, Identifiable {
        case today, tasks, habits, capture, overview, focus, archive, settings, search
        var id: String { rawValue }

        var title: String {
            switch self {
            case .today: String(localized: "今天")
            case .tasks: String(localized: "任务")
            case .habits: String(localized: "习惯")
            case .capture: String(localized: "灵感")
            case .overview: String(localized: "概览")
            case .focus: String(localized: "专注")
            case .archive: String(localized: "归档")
            case .settings: String(localized: "设置")
            case .search: String(localized: "搜索")
            }
        }

        var systemImage: String {
            switch self {
            case .today: "sun.max.fill"
            case .tasks: "checklist"
            case .habits: "leaf"
            case .capture: "lightbulb"
            case .overview: "chart.bar.xaxis"
            case .focus: "timer"
            case .archive: "archivebox"
            case .settings: "gearshape"
            case .search: "magnifyingglass"
            }
        }
    }

    /// 打开应用时先看「今天」。
    var page: Page = .today {
        didSet { if page != oldValue { refreshIfStale(page == .search ? .archive : page) } }
    }
    /// 主窗口上是否开着弹窗（由 AppDelegate 提供）。
    @ObservationIgnored var hasOpenSheet: () -> Bool = { false }
    /// 计时冲突的确认框在主窗口里；从菜单栏面板或提醒引出冲突时，先把主窗口带到前面。
    @ObservationIgnored var showTimerConflict: () -> Void = {}
    /// 写入后没有立即刷新、切换过去时再读取的页面（见 `refreshAll`）。
    @ObservationIgnored private var stalePages: Set<Page> = []
    /// 每次 +1 时，当前页面的搜索框获得焦点（⌘F）。
    var searchFocusRequest = 0
    let search = SearchStore()
    /// 刚新建、今天不用打卡的习惯：提示用户它在「全部习惯」里。几秒后消失。
    var createdHabit: HabitItem?

    @ObservationIgnored let container: MacCoreContainer
    @ObservationIgnored private(set) var taskList: TaskListStore!
    @ObservationIgnored private(set) var habitList: HabitListStore!
    @ObservationIgnored private(set) var archive: ArchiveStore!
    @ObservationIgnored private(set) var focus: FocusStore!
    @ObservationIgnored private(set) var focusTimer: FocusTimerStore!
    /// 任务 / 习惯正在专注计时、又要改变状态时，等待用户确认。
    var timerConflict: TimerConflict?
    /// 每次加 1 播放一次完成动画。
    var celebration = 0
    /// 刚完成的任务，可以撤销（与安卓的「撤销完成」相同）。几秒后消失。
    var undoCompletion: UndoCompletion?
    /// 打开或在剪贴板中识别到的分享链接，等待用户确认导入。
    var pendingShare: PendingShare?
    @ObservationIgnored private var pasteboardChangeCount = NSPasteboard.general.changeCount
    @ObservationIgnored private var shareDecodeGeneration = 0
    @ObservationIgnored private var shareDecode: _Concurrency.Task<Void, Never>?
    private enum Lifecycle { case created, running, stopped }
    @ObservationIgnored private var lifecycle = Lifecycle.created
    var isRunning: Bool { lifecycle == .running }
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private(set) var overview: OverviewStore!
    @ObservationIgnored private(set) var capture: CaptureStore!
    @ObservationIgnored private(set) var profile: ProfileStore!
    @ObservationIgnored private(set) var sync: SyncController!
    /// 系统通知（由 AppDelegate 在启动完成后创建）。
    @ObservationIgnored var notifications: NotificationController?
    @ObservationIgnored private(set) var taskCommands: TaskCommands!
    @ObservationIgnored private(set) var categoryCommands: CategoryCommands!
    @ObservationIgnored private(set) var habitCommands: HabitCommands!
    @ObservationIgnored private(set) var lifi: LifiAssistantStore!
    /// 显示快速添加。
    var showingQuickAdd = false
    /// 「文件 → 新建分类…」打开的新建分类窗口。
    var showingNewCategory = false

    init(container: MacCoreContainer) {
        self.container = container
        OverviewStorage.migrate()
        let database = container.database
        taskList = TaskListStore(database: database)
        habitList = HabitListStore(database: database) { [unowned self] in refreshAll(except: .habits) }
        archive = ArchiveStore(database: database, writes: container.writes) { [unowned self] in refreshAll() }
        focus = FocusStore(database: database) { [unowned self] in refreshAll(except: .focus) }
        overview = OverviewStore(database: database)
        capture = CaptureStore(database: database, writes: container.writes)
        profile = ProfileStore(database: database)
        sync = SyncController(database: database, prepareForSync: container.prepareForSync) { [unowned self] in refreshAll() }
        taskCommands = TaskCommands(database: database, writes: container.writes) { [unowned self] in refreshAll() }
        categoryCommands = CategoryCommands(database: database) { [unowned self] in refreshAll() }
        habitCommands = HabitCommands(database: database, writes: container.writes) { [unowned self] in refreshAll() }
        let alarm: FocusAlarmPort = AppDelegate.isRunningTests ? FocusAlarmPortCompanion.shared.NONE : FocusAlarmScheduler()
        focusTimer = FocusTimerStore(database: database, alarm: alarm) { [unowned self] in refreshAll() }
        let ask: (TimerConflict) -> Void = { [unowned self] in
            timerConflict = $0
            showTimerConflict()
        }
        taskCommands.onTimerConflict = ask
        habitCommands.onTimerConflict = ask
        habitCommands.onCreatedNotDueToday = { [unowned self] in announce($0) }
        habitCommands.isTiming = { [unowned self] in focusTimer.isTiming(habit: $0) }
        lifi = LifiAssistantStore(database: database, taskCommands: taskCommands, habitCommands: habitCommands) { [unowned self] in refreshAll() }
        taskCommands.onCompleted = { [unowned self] id in
            celebration += 1
            registerCompletion(id)
        }
    }

    // MARK: - 撤销完成

    struct UndoCompletion: Equatable {
        let token = UUID()
        var ids: [String]
        var title: String
        let startedAt: Date
    }

    static let undoSeconds: TimeInterval = 5

    /// 一次批量完成（1 秒内连续完成）合并成一条提示。
    func registerCompletion(_ id: String, now: Date = Date()) {
        let title = container.database.tasks.find(uid: id)?.title ?? ""
        if var current = undoCompletion, now.timeIntervalSince(current.startedAt) < 1 {
            current.ids.append(id)
            current.title = String(localized: "\(current.ids.count) 个任务")
            undoCompletion = current
            return
        }
        let next = UndoCompletion(ids: [id], title: "「\(title)」", startedAt: now)
        undoCompletion = next
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.undoSeconds) { [weak self] in
            if self?.undoCompletion?.token == next.token { self?.undoCompletion = nil }
        }
    }

    /// 撤销：把刚完成的任务改回进行中（Core 的 MARK_COMPLETE 在两者之间切换）。已经被改成其他状态的跳过。
    func undoLastCompletion() {
        guard let undo = undoCompletion else { return }
        undoCompletion = nil
        for id in undo.ids where container.database.tasks.find(uid: id)?.state == TaskState.completed {
            try? taskCommands.toggleComplete(id)
        }
    }

    // MARK: - 搜索与新建的习惯

    /// 从菜单、快捷键、菜单栏或别的窗口切换页面。主窗口上开着弹窗时不切换并返回 false：
    /// 切换会直接关掉弹窗，没保存的内容就丢了。
    @discardableResult
    func go(to target: Page) -> Bool {
        guard !hasOpenSheet() else { return false }
        page = target
        return true
    }

    /// ⇧⌘F：从任何页面打开搜索并聚焦输入框。
    func openSearch() {
        if go(to: .search) { searchFocusRequest += 1 }
    }

    /// 新习惯今天不用打卡时不会出现在今天的列表里。正在看「全部习惯」时直接滚动过去，否则给出提示。
    private func announce(_ habit: HabitItem) {
        if page == .habits, habitList.scope == .all, !habitList.filtered([habit]).isEmpty {
            habitList.reveal = habit.id
            return
        }
        createdHabit = habit
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            if self?.createdHabit?.id == habit.id { self?.createdHabit = nil }
        }
    }

    func showCreatedHabit() {
        guard let habit = createdHabit else { return }
        createdHabit = nil
        habitList.show(habit)
        page = .habits
    }

    // MARK: - 分享链接

    struct PendingShare: Identifiable {
        let id = UUID()
        let result: Result<TaskDraft, TaskShareLink.LinkError>
    }

    /// 解析分享链接，交给界面确认（成功时显示任务名，失败时显示原因）。
    /// 解析分享链接。密钥计算较慢（约 0.1 秒），在后台线程进行，结果回到主线程后弹出确认。
    func receiveShareLink(_ text: String) {
        guard lifecycle != .stopped else { return }
        cancelShareDecode()
        let generation = shareDecodeGeneration
        shareDecode = _Concurrency.Task.detached(priority: .userInitiated) { [weak self] in
            guard !_Concurrency.Task.isCancelled else { return }
            let result: Result<TaskDraft, TaskShareLink.LinkError>
            do { result = .success(try TaskShareLink.decode(text)) }
            catch { result = .failure(error as? TaskShareLink.LinkError ?? .corrupted) }
            guard !_Concurrency.Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.shareDecodeGeneration == generation else { return }
                self.shareDecode = nil
                self.pendingShare = PendingShare(result: result)
            }
        }
    }

    private func cancelShareDecode() {
        shareDecodeGeneration &+= 1
        shareDecode?.cancel()
        shareDecode = nil
    }

    /// 菜单「从剪贴板导入分享链接」：用户主动粘贴。
    func importShareLinkFromPasteboard() {
        guard lifecycle != .stopped else { return }
        pasteboardChangeCount = NSPasteboard.general.changeCount
        if let link = TaskShareLink.fromPasteboard() {
            receiveShareLink(link)
        } else {
            cancelShareDecode()
            pendingShare = PendingShare(result: .failure(.notALink))
        }
    }

    /// 应用激活时：开启了自动识别、且剪贴板内容变了，才读取剪贴板（与安卓相同）。
    /// macOS 15.4 起先用不读取内容的模式检测，只有剪贴板里是网址时才读取（系统可能询问是否允许）。
    func checkPasteboardForShareLink() {
        let pasteboard = NSPasteboard.general
        guard lifecycle != .stopped, shareDecode == nil,
              UserDefaults.standard.bool(forKey: ShareLinkSettings.detectClipboardKey),
              pasteboard.changeCount != pasteboardChangeCount, pendingShare == nil else { return }
        pasteboardChangeCount = pasteboard.changeCount
        let expectedChange = pasteboardChangeCount
        let generation = shareDecodeGeneration
        let read = { [weak self] in
            guard let self, generation == self.shareDecodeGeneration, self.pendingShare == nil,
                  expectedChange == pasteboard.changeCount,
                  UserDefaults.standard.bool(forKey: ShareLinkSettings.detectClipboardKey),
                  let link = TaskShareLink.fromPasteboard(pasteboard), link != TaskShareLink.lastCopied else { return }
            receiveShareLink(link)
        }
        if #available(macOS 15.4, *) {
            // 系统剪贴板对象可以在任意线程使用。
            nonisolated(unsafe) let board = pasteboard
            _Concurrency.Task {
                let key: PartialKeyPath<NSPasteboard.DetectedValues> = \.probableWebURL
                guard let found = try? await board.detectedPatterns(for: [key]), found.contains(key) else { return }
                read()
            }
        } else {
            read()
        }
    }

    /// 确认导入：在任务页打开编辑器（新任务，保存后才写入）。
    func acceptShare(_ draft: TaskDraft) {
        guard lifecycle != .stopped else { return }
        cancelShareDecode()
        pendingShare = nil
        page = .tasks
        taskList.editor = .init(draft: draft)
    }

    /// 确认冲突：先结束并保存这次专注，再执行原来的操作（Core 在同一事务中完成）。
    func resolveTimerConflict(_ conflict: TimerConflict, completion: @escaping (String?) -> Void) {
        guard lifecycle != .stopped,
              conflict.isCurrent(database: container.database, writes: container.writes, runningID: focusTimer.running?.sessionId) else {
            completion(String(localized: "计时或相关内容已变更，请检查后重新操作。"))
            return
        }
        if conflict.isHabit {
            focusTimer.resolveHabitChange(conflict.targetId, delete: conflict.delete, completion: completion)
        } else {
            focusTimer.resolveTaskChange(conflict.targetId, action: conflict.action, delete: conflict.delete, completion: completion)
        }
    }

    func start() {
        guard lifecycle != .stopped else { return }
        guard lifecycle == .created else { refreshAll(); return }
        lifecycle = .running
        lifi.applyPendingProviderChange()
        // 午夜跨天时（应用一直开着）让习惯页跟到新的一天。
        observers.append(NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.lifecycle == .running else { return }
                self.habitList.rollOverIfNeeded()
                self.habitList.refresh()
                self.focus.refresh()
                self.runAutoArchive()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.lifecycle == .running else { return }
                self.refreshAll()
                self.notifications?.refresh(force: true)
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AutoArchive.settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.runAutoArchive() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: LifiSettings.configurationChanged,
                                                                  object: UserDefaults.standard, queue: .main) { [weak self] note in
            let providerSaved = note.userInfo?["providerSaved"] as? Bool ?? true
            MainActor.assumeIsolated {
                guard let self, self.lifecycle == .running else { return }
                if providerSaved && !self.lifi.applyPendingProviderChange() { self.lifi.close() }
                MonthlyInsightStore.shared.invalidatePending()
            }
        })
        runAutoArchive()
        taskList.start()
        habitList.start()
        archive.refresh()
        focus.refresh()
        focusTimer.start()
        sync.start()
    }

    /// 自动归档：启动、跨天、回到前台和设置变化时检查一次（关闭时不处理）。
    func runAutoArchive(now: Date = Date()) {
        guard lifecycle != .stopped else { return }
        let setting = AutoArchive.settings()
        guard setting.enabled else { return }
        taskCommands.archiveExpired(days: setting.days, now: now)
    }

    /// 任何写入（包括同步合并）之后调用。任务、习惯由 Core 在后台读取；
    /// 归档页要在主线程读整张表，只在正在显示时刷新，否则标记过期，切换过去时再读。
    /// 专注这里只更新汇总；全部记录由正在显示它的界面在后台重新读取（见 `FocusStore.version`）。
    func refreshAll(except skipped: Page? = nil) {
        guard lifecycle != .stopped else { return }
        habitList.rollOverIfNeeded()
        if skipped != .tasks { taskList.refresh() }
        if skipped != .habits { habitList.refresh() }
        // 任务页搜索时会显示「归档中还有 N 个匹配的任务」，搜索页会列出归档的内容，也需要最新的归档。
        if page == .archive || page == .search || (page == .tasks && !taskList.searchText.isEmpty) { archive.refresh() } else { stalePages.insert(.archive) }
        if skipped != .focus { focus.refresh() }
        capture.refresh()
        profile.refresh()
        if page == .overview { overview.refresh() }
        focusTimer.refreshPending()
        notifications?.scheduleDailySummary()
    }

    /// 菜单栏与面板的汇总。习惯取今天的状态（习惯页正在看其他日期时，只统计今天的完成度）。
    func menuBarSummary(now: Date) -> MenuBarSummary {
        let today = HabitDates.string(now)
        let todayHabits = habitList.selectedDate == today ? habitList.dailyHabits + habitList.periodGoals : []
        return MenuBarSummary.make(
            tasks: taskList.tasks,
            habits: todayHabits,
            today: habitList.week.first { $0.date == today },
            focusTodaySeconds: focus.today.totalSeconds,
            focusDays: focus.recentDays,
            now: now,
            focusWeekSeconds: focus.thisWeek.totalSeconds
        )
    }

    /// 打开菜单栏面板前：让习惯回到今天，刷新专注统计。
    /// 页面在过期列表中时重新读取（切换页面、任务页开始搜索时调用）。
    func refreshIfStale(_ target: Page) {
        guard lifecycle != .stopped, stalePages.remove(target) != nil else { return }
        switch target {
        case .archive: archive.refresh()
        default: break
        }
    }

    func prepareMenuBarPanel() {
        guard lifecycle != .stopped else { return }
        let today = HabitDates.string(Date())
        if habitList.selectedDate != today { habitList.select(date: today) }
        focus.refresh()
    }

    /// 新建任务：在「今天」页时就地打开编辑器，其他页面先切到任务页。
    /// 已经开着弹窗时不打开，否则会换掉正在编辑的内容。
    func newTask() {
        if go(to: page == .today ? .today : .tasks) { taskList.editor = .init(draft: TaskDraft()) }
    }

    /// 快速添加和新建分类：与 `newTask()` 相同，已经开着弹窗时不打开。
    func openQuickAdd() { if !hasOpenSheet() { showingQuickAdd = true } }
    func openNewCategory() { if !hasOpenSheet() { showingNewCategory = true } }

    func stop() {
        guard lifecycle != .stopped else { return }
        lifecycle = .stopped
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        cancelShareDecode()
        pendingShare = nil
        undoCompletion = nil
        notifications?.stop()
        lifi.close()
        sync.stop()
        taskList.stop()
        habitList.stop()
        overview.stop()
        focus.stop()
        focusTimer.stop()
        container.close()
    }
}
