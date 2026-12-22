import SwiftUI
import UserNotifications

@main
struct DeadlinerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        // 登录时自动打开的应用没有主窗口，所以打开窗口的入口在这里提供，不等主窗口出现。
        let _ = appDelegate.openWindow = openWindow
        WindowGroup("Deadliner", id: "main") {
            RootView(appDelegate: appDelegate)
                .deadlinerTheme()
                .frame(minWidth: 820, minHeight: 520)
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建任务") {
                    appDelegate.showMainWindow()
                    appDelegate.model?.newTask()
                }
                .keyboardShortcut("n", modifiers: [.command])
                Button("快速添加") {
                    appDelegate.showMainWindow()
                    appDelegate.model?.openQuickAdd()
                }
                .keyboardShortcut("n", modifiers: [.command, .option])
                Button("记灵感…") { appDelegate.showQuickCapture() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                Button("新建分类…") {
                    appDelegate.showMainWindow()
                    appDelegate.model?.openNewCategory()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Lifi AI") { appDelegate.showLifi() }
                    .keyboardShortcut("l", modifiers: [.command])
            }
            CommandGroup(after: .textEditing) {
                Button("搜索") { appDelegate.model?.searchFocusRequest += 1 }
                    .keyboardShortcut("f", modifiers: [.command])
            }
            CommandGroup(after: .pasteboard) {
                Button("从剪贴板导入分享链接") {
                    appDelegate.showMainWindow()
                    appDelegate.model?.importShareLinkFromPasteboard()
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
            }
            CommandMenu("前往") {
                Button("CLI 任务（只读）") { openWindow(id: "cli-tasks") }
                Divider()
                Button("搜索全部内容") {
                    appDelegate.showMainWindow()
                    appDelegate.model?.openSearch()
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                ForEach(Array(AppModel.Page.allCases.filter { $0 != .search }.enumerated()), id: \.element) { index, page in
                    Button(page.title) {
                        appDelegate.showMainWindow()
                        appDelegate.model?.go(to: page)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command])
                }
            }
            CommandGroup(after: .toolbar) {
                Button("立即同步") {
                    appDelegate.model?.refreshAll()
                    appDelegate.model?.sync.syncNow()
                }
                .keyboardShortcut("r", modifiers: [.command])
            }
        }

        Window("CLI 任务（只读）", id: "cli-tasks") { CLITaskWindow() }
            .defaultSize(width: 620, height: 440)

        // 专注计时窗：可以置顶，关闭窗口不会结束计时。
        Window("专注", id: FocusTimerWindow.id) {
            if let model = appDelegate.model {
                FocusTimerWindowView(timer: model.focusTimer, store: model.focus)
                    .modifier(AppearancePreferences())
                    .deadlinerTheme()
            }
        }
        .windowResizability(.contentSize)
        .defaultPosition(.topTrailing)

        // Lifi AI 对话窗口。
        Window("Lifi AI", id: LifiWindow.id) {
            if let model = appDelegate.model {
                LifiAssistantView(store: model.lifi, openSettings: {
                    SettingsCategory.requestOpen(.lifi)
                    appDelegate.showMainWindow()
                    model.go(to: .settings)
                })
                .modifier(AppearancePreferences())
                .deadlinerTheme()
            }
        }
        .defaultSize(width: 480, height: 640)

        // 每日概览弹窗（设置中开启）。
        Window("今日概览", id: DailyBriefSettings.windowId) {
            if let model = appDelegate.model {
                DailyBriefView(model: model)
                    .modifier(AppearancePreferences())
                    .deadlinerTheme()
            }
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        // ⌘, 打开的系统设置窗口（与侧栏中的「设置」页内容相同）。
        Settings {
            if let model = appDelegate.model {
                SettingsView(sync: model.sync, backup: LocalBackup(database: model.container.database), notifications: model.notifications, onBackupImported: { model.refreshAll() }, lifiDatabase: model.container.database)
                    .modifier(AppearancePreferences())
                    .deadlinerTheme()
                    .frame(width: 800, height: 620)
            }
        }
    }
}

/// 持有应用模型，保证数据库在整个应用生命周期内只创建一次，退出时关闭。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 当前应用的委托（快捷指令在应用进程内执行时用来取得数据）。
    private(set) static weak var current: AppDelegate?
    private(set) var model: AppModel?
    private(set) var startupError: String?
    private var menuBar: MenuBarController?
    /// 打开各个窗口，由 `DeadlinerApp` 在启动时提供。
    var openWindow: OpenWindowAction?
    private var dailyBrief: DailyBriefController?
    private let quickCapture = QuickCapturePanel()
    private var notificationRouter: NotificationRouter?

    /// 作为单元测试的宿主运行时为 true。此时不打开正式数据库、不启动同步，
    /// 避免测试读到用户的同步设置而连接真实的 WebDAV。
    static var isRunningTests: Bool {
        Bundle.main.bundleIdentifier == "com.deadliner.macos.testhost" ||
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    override init() {
        super.init()
        Self.current = self
        guard !Self.isRunningTests else {
            startupError = String(localized: "测试运行中")
            return
        }
        if let root = try? AppPaths.applicationSupportDirectory() { Diagnostics.configureCoreLog(root: root) }
        do {
            let model = AppModel(container: try MacCoreContainer.makeDefault())
            // 已经设置过同步的用户（更新前就在使用）不再显示新手引导。
            if model.sync.settings.enabled, UserDefaults.standard.object(forKey: Onboarding.doneKey) == nil {
                UserDefaults.standard.set(true, forKey: Onboarding.doneKey)
            }
            self.model = model
        } catch {
            startupError = error.localizedDescription
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let model else { return }
        AppearancePreferences.apply(UserDefaults.standard.string(forKey: "appearance") ?? AppearanceMode.system.rawValue)
        model.hasOpenSheet = { [weak self] in self?.mainWindow?.attachedSheet != nil }
        // 从菜单栏面板或提醒完成正在计时的任务时，主窗口可能没有打开，或者被别的窗口挡住。
        model.showTimerConflict = { [weak self] in
            guard let self, !self.isMainWindowKey else { return }
            self.showMainWindow()
        }
        menuBar = MenuBarController(model: model) { [weak self] in self?.showMainWindow() }
        let router = NotificationRouter(model: model, mainWindow: { [weak self] in self?.mainWindow }) { [weak self] in self?.showMainWindow() }
        notificationRouter = router
        let notifications = NotificationController(database: model.container.database) { [weak self] reminder in
            if reminder.kind == "FOCUS_TIMER" {
                self?.showFocusTimer()
                return
            }
            router.open(reminder)
        }
        notifications.perform = { [weak model] action, reminder in
            guard let model else { return }
            let uid = reminder.ownerUid
            switch action {
            case .complete:
                if model.taskCommands.item(uid)?.state == .active { try? model.taskCommands.toggleComplete(uid) }
            case .delete:
                try? model.taskCommands.delete(uid)
            case .checkIn:
                if let day = reminder.day { _ = try? model.habitCommands.checkIn(uid, on: day) }
            case .later, .ignore:
                break
            }
        }
        notifications.start()
        model.notifications = notifications
        // 不等主窗口出现：登录时自动打开时没有主窗口，同步、提醒和菜单栏也要照常工作。
        model.start()
        // 登录时自动打开，或系统为了执行提醒上的按钮而启动应用时，只在后台和菜单栏运行，不弹出主窗口。
        // 登录时 SwiftUI 本来就不创建主窗口，这里关掉系统恢复的，或因提醒启动时创建的。
        let clicked = notification.userInfo?[NSApplication.launchUserNotificationUserInfoKey] as? UNNotificationResponse
        if SystemLoginItem.isLoginLaunch(NSAppleEventManager.shared().currentAppleEvent)
            || clicked.flatMap({ TaskNotificationActions.action(for: $0.actionIdentifier) }) != nil {
            mainWindow?.close()
        }
        // 等启动完成再开始判断。
        DispatchQueue.main.async { [weak self] in
            let brief = DailyBriefController { [weak self] in
                guard let open = self?.openWindow else { return false }
                NSApp.activate(ignoringOtherApps: true)
                open(id: DailyBriefSettings.windowId)
                return true
            }
            brief.start()
            self?.dailyBrief = brief
        }
    }

    /// 主窗口内容出现。
    func mainWindowAppeared() {
        // 这时窗口还没有完全显示，下一轮再处理。
        DispatchQueue.main.async { [self] in
            // 主窗口平时每次启动都会打开，不用系统恢复。恢复的窗口关掉后仍留在窗口列表里，会被当成现在的主窗口。
            mainWindow?.isRestorable = false
            notificationRouter?.flush()
        }
    }

    private var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }
    }

    /// 用户正在操作主窗口或它的弹窗。
    private var isMainWindowKey: Bool {
        guard let main = mainWindow, main.isVisible else { return false }
        return main.isKeyWindow || main.attachedSheet?.isKeyWindow == true
    }

    /// 激活应用并显示主窗口；主窗口已关闭时重新打开。
    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = mainWindow {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow?(id: "main")
        }
    }

    /// 打开专注计时窗。
    func showFocusTimer() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow?(id: FocusTimerWindow.id)
    }

    /// 打开 Lifi AI 对话窗口。
    func showLifi() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow?(id: LifiWindow.id)
    }

    /// 「记灵感」小窗：不打开主窗口。从菜单栏打开时也不切换到 Deadliner。
    func showQuickCapture() {
        if let model { quickCapture.show(store: model.capture) }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model?.runAutoArchive()
        model?.refreshAll()
        model?.focusTimer.reconcile()
        model?.sync.setForeground(true)
        model?.notifications?.refresh()
        model?.checkPasteboardForShareLink()
    }

    func applicationDidResignActive(_ notification: Notification) {
        model?.sync.setForeground(false)
    }

    func applicationWillTerminate(_ notification: Notification) {
        dailyBrief?.stop()
        notificationRouter?.stop()
        menuBar?.tearDown()
        model?.stop()
    }
}

/// 用户的外观偏好（深浅色、衬线字体），主窗口与设置窗口共用。
struct AppearancePreferences: ViewModifier {
    @AppStorage("appearance") private var appearance = AppearanceMode.system.rawValue
    @AppStorage(FontPreference.serifKey) private var serif = false

    func body(content: Content) -> some View {
        // 外观设在 NSApp 上而不是 preferredColorScheme：后者从深色改回 nil 时，
        // 窗口里已经渲染的部分不会恢复跟随系统（表单仍是深色、侧栏变浅色）。
        content
            .fontDesign(serif ? .serif : .default)
            .onAppear { Self.apply(appearance) }
            .onChange(of: appearance) { Self.apply(appearance) }
    }

    static func apply(_ raw: String) {
        NSApp.appearance = switch AppearanceMode(rawValue: raw) ?? .system {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

struct RootView: View {
    let appDelegate: AppDelegate
    @Environment(\.palette) private var t

    var body: some View {
        content.modifier(AppearancePreferences())
    }

    @ViewBuilder
    private var content: some View {
        if let model = appDelegate.model {
            MainView(model: model)
                .onAppear { appDelegate.mainWindowAppeared() }
        } else {
            Text("数据库打开失败：\(appDelegate.startupError ?? String(localized: "未知错误"))")
                .foregroundStyle(t.error)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(t.pageBg)
        }
    }
}

struct MainView: View {
    @Bindable var model: AppModel
    @State private var editingProfile = false
    @AppStorage(Onboarding.doneKey) private var onboardingDone = false
    @Environment(\.palette) private var t

    var body: some View {
        NavigationSplitView {
            Sidebar(page: $model.page, syncStatus: model.sync.status, syncNow: { model.sync.syncNow() },
                    profile: model.profile, editProfile: { editingProfile = true },
                    taskList: model.taskList, habitList: model.habitList)
                .displayScaled()
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
        } detail: {
            Group {
                switch model.page {
                case .today:
                    TodayView(tasks: model.taskList, habits: model.habitList, taskCommands: model.taskCommands,
                              categoryCommands: model.categoryCommands, habitCommands: model.habitCommands,
                              focus: model.focus, capture: model.capture,
                              onQuickAdd: { model.showingQuickAdd = true },
                              onLifi: LifiSettings.isAvailable ? { AppDelegate.current?.showLifi() } : nil,
                              onOpenIdeas: { model.page = .capture },
                              lifi: LifiSettings.isAvailable ? model.lifi : nil)
                case .tasks:
                    TaskListView(store: model.taskList, commands: model.taskCommands, categoryCommands: model.categoryCommands,
                                 onQuickAdd: { model.showingQuickAdd = true },
                                 onLifi: LifiSettings.isAvailable ? { AppDelegate.current?.showLifi() } : nil,
                                 onSetupSync: model.sync.status == .disabled ? {
                                     SettingsCategory.requestOpen(.sync)
                                     model.page = .settings
                                 } : nil,
                                 archiveMatches: { model.archive.taskMatchCount($0) },
                                 onShowArchive: { query in
                                     model.archive.showMatches(query)
                                     model.page = .archive
                                 })
                case .habits:
                    HabitsView(store: model.habitList, commands: model.habitCommands, categories: model.taskList.categories)
                case .capture:
                    CaptureView(store: model.capture, taskCommands: model.taskCommands, categoryCommands: model.categoryCommands,
                                habitCommands: model.habitCommands, categories: model.taskList.categories,
                                lifi: LifiSettings.isAvailable ? model.lifi : nil,
                                openAISettings: openAISettings)
                case .overview:
                    OverviewView(store: model.overview)
                case .focus:
                    FocusView(store: model.focus)
                case .archive:
                    ArchiveView(store: model.archive, commands: model.taskCommands)
                case .settings:
                    SettingsView(sync: model.sync, backup: LocalBackup(database: model.container.database), notifications: model.notifications, onBackupImported: { model.refreshAll() }, lifiDatabase: model.container.database, layout: .page)
                case .search:
                    SearchView(store: model.search, tasks: model.taskList, habits: model.habitList, capture: model.capture, archive: model.archive,
                               taskCommands: model.taskCommands, categoryCommands: model.categoryCommands, habitCommands: model.habitCommands,
                               lifi: LifiSettings.isAvailable ? model.lifi : nil, openAISettings: openAISettings)
                }
            }
            .displayScaled()
            // 任务页开始搜索时，归档如果过期先读一次（搜索提示「归档中还有 N 个匹配的任务」要用）。
            .onChange(of: model.taskList.searchText) { if !model.taskList.searchText.isEmpty { model.refreshIfStale(.archive) } }
            .environment(\.searchFocusRequest, model.searchFocusRequest)
            .environment(\.focusTimer, model.focusTimer)
            .environment(\.focusStore, model.focus)
        }
        .sheet(isPresented: $model.showingNewCategory) {
            NewCategorySheet(commands: model.categoryCommands,
                             onCreated: { _ in model.showingNewCategory = false },
                             onCancel: { model.showingNewCategory = false })
                .deadlinerTheme()
        }
        .sheet(isPresented: $model.showingQuickAdd) {
            QuickAddSheet(lifi: model.lifi, taskCommands: model.taskCommands, habitCommands: model.habitCommands,
                          categoryCommands: model.categoryCommands,
                          openTaskEditor: { draft in
                              model.showingQuickAdd = false
                              DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                  if model.page != .today { model.page = .tasks }
                                  model.taskList.editor = .init(draft: draft)
                              }
                          },
                          openHabitEditor: { draft in
                              model.showingQuickAdd = false
                              DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                  if model.page != .today { model.page = .habits }
                                  model.habitList.editor = .init(draft: draft)
                              }
                          },
                          onAdded: { _ in model.showingQuickAdd = false },
                          onClose: { model.showingQuickAdd = false })
            .deadlinerTheme()
        }
        .sheet(isPresented: $editingProfile) {
            ProfileSheet(store: model.profile) { editingProfile = false }.deadlinerTheme()
        }
        .sheet(isPresented: Binding(get: { !onboardingDone }, set: { if !$0 { onboardingDone = true } })) {
            OnboardingView(openSyncSettings: {
                SettingsCategory.requestOpen(.sync)
                model.page = .settings
            },
                           notificationsChanged: { model.notifications?.refresh(force: true) },
                           finish: { onboardingDone = true })
                .deadlinerTheme()
                .interactiveDismissDisabled()
        }
        .modifier(TimerConflictDialog(active: !sheetAsksTimerConflict))
        .overlay { CelebrationOverlay(trigger: model.celebration) }
        .overlay(alignment: .bottom) { CreatedHabitHint(model: model) }
        .overlay(alignment: .bottom) {
            if let undo = model.undoCompletion {
                HStack(spacing: 12) {
                    Label("已完成\(undo.title)", systemImage: "checkmark.circle.fill")
                        .lineLimit(1)
                    Button("撤销") { model.undoLastCompletion() }
                        .buttonStyle(.borderless)
                        .keyboardShortcut("z", modifiers: [.command])
                }
                .font(.callout)
                .padding(.horizontal, 16)
                .frame(height: 38)
                .deadlinerGlass(in: Capsule())
                .padding(.bottom, 76)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.undoCompletion)
        .alert(shareAlertTitle, isPresented: Binding(get: { model.pendingShare != nil }, set: { if !$0 { model.pendingShare = nil } }),
               presenting: model.pendingShare) { share in
            switch share.result {
            case .success(let draft):
                Button("添加") { model.acceptShare(draft) }
                Button("取消", role: .cancel) {}
            case .failure:
                Button("好", role: .cancel) {}
            }
        } message: { share in
            switch share.result {
            case .success(let draft): Text(Self.shareSummary(draft))
            case .failure(let error): Text(error.localizedDescription)
            }
        }
        .environment(\.appModel, model)
    }

    /// 任务详情（用 `taskSheets` 的页面）或分类详情开着时，由弹窗里的那一份询问。
    private var sheetAsksTimerConflict: Bool {
        model.taskList.browsingCategories || model.taskList.detail != nil && [.tasks, .today, .search].contains(model.page)
    }

    private func openAISettings() {
        SettingsCategory.requestOpen(.lifi)
        model.page = .settings
    }

    private var shareAlertTitle: String {
        if case .failure = model.pendingShare?.result { return String(localized: "无法导入分享链接") }
        return String(localized: "检测到分享链接")
    }

    /// 导入前的确认文字：任务名、截止时间和子任务数。
    static func shareSummary(_ draft: TaskDraft) -> String {
        var lines = ["「\(draft.title)」"]
        if let due = draft.dueAt { lines.append(String(localized: "截止：\(due.formatted(.dateTime.year().month().day().hour().minute()))")) }
        if !draft.subtasks.isEmpty { lines.append(String(localized: "\(draft.subtasks.count) 个子任务")) }
        lines.append(String(localized: "添加后会打开编辑窗口，保存后才会写入。"))
        return lines.joined(separator: "\n")
    }
}

enum LifiWindow {
    static let id = "lifi"
}
