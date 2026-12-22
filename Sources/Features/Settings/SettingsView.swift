import SwiftUI
import Shared
import UniformTypeIdentifiers

/// 外观设置（存 UserDefaults）。
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: String(localized: "跟随系统")
        case .light: String(localized: "浅色")
        case .dark: String(localized: "深色")
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// 衬线字体开关（系统的 serif 设计：拉丁文为 New York，中文由系统选择对应的衬线字形）。
enum FontPreference {
    static let serifKey = "font.serif"
}

/// 设置。两种布局：
/// - `.window`（⌘, 打开的设置窗口）：左侧分类列表（彩色图标），右侧是所选分类的分组表单（参照「系统设置」）；
/// - `.page`（主窗口侧栏中的「设置」页）：分类卡片，点进去是同样的分组表单，左上角返回。主窗口只保留一个侧栏。
struct SettingsView: View {
    enum Layout { case window, page }

    let sync: SyncController
    /// 备份导出；为 nil 时不显示「备份」分组（截图测试）。
    var backup: LocalBackup?
    /// 通知设置变化后重新计算提醒；为 nil 时不显示「通知」分组（截图测试）。
    var notifications: NotificationController?
    /// 导入备份后刷新各页面。
    var onBackupImported: (() -> Void)?
    /// Lifi 的记忆管理使用的数据库；为 nil 时不显示记忆管理（截图测试）。
    var lifiDatabase: DeadlinerDatabase?
    /// 登录项；测试中用替身。
    var loginItem: LoginItemService = SystemLoginItem()
    /// 固定显示的分类（截图测试）；为 nil 时使用记住的分类。
    var pinnedCategory: SettingsCategory?
    var layout: Layout = .window
    @AppStorage(SettingsCategory.storageKey) private var categoryRaw = SettingsCategory.sync.rawValue
    /// 卡片布局中打开的分类。
    @State private var path: [SettingsCategory] = []
    @AppStorage(SettingsCategory.openRequestKey) private var openRequestRaw = ""
    @AppStorage("appearance") private var appearance = AppearanceMode.system.rawValue
    @AppStorage(ThemeAccent.storageKey) private var accentRaw = ThemeAccent.classic.rawValue
    @AppStorage(GlowStyle.storageKey) private var glowRaw = GlowStyle.immersive.rawValue
    @AppStorage(FontPreference.serifKey) private var serif = false
    @AppStorage(MenuBarSettings.enabledKey) private var menuBarEnabled = true
    @AppStorage(MenuBarSettings.styleKey) private var statusStyleRaw = StatusItemStyle.iconCount.rawValue
    @AppStorage(MenuBarSettings.fieldsKey) private var fieldsRaw = StatusField.encode(StatusField.defaults)
    @AppStorage(MenuBarSettings.panelStyleKey) private var panelStyleRaw = PanelStyle.list.rawValue
    @AppStorage(MenuBarSettings.focusChartKey) private var focusChartRaw = FocusChartOrientation.vertical.rawValue
    @AppStorage(MenuBarSettings.statsKey) private var statsRaw = PanelStat.encode(PanelStat.defaults)
    @AppStorage(MenuBarSettings.upcomingRangeKey) private var upcomingRaw = UpcomingRange.all.rawValue
    @AppStorage(MenuBarSettings.upcomingCustomRangeKey) private var upcomingCustomRaw = ""
    @State private var editingUpcomingRange = false
    @AppStorage(MenuBarSettings.sectionsKey) private var sectionsRaw = PanelSection.encode(PanelSection.defaults)
    @Environment(\.palette) private var t

    @State private var form = SyncSettings(serverURL: "", username: "", enabled: false)
    @State private var password = ""
    @State private var message: String?
    @State private var checks: [WebDavProbe.Check] = []
    @State private var probing = false
    @State private var probeTask: _Concurrency.Task<Void, Never>?
    @State private var passwordAccount: SyncSettings?
    private var hasStoredPassword: Bool { passwordAccount?.sameAccount(as: form) == true }
    @State private var backupMessage: String?
    @State private var pendingImport: PendingImport?
    @AppStorage(TaskDisplaySettings.forwardProgressKey) private var forwardProgress = false
    @AppStorage(StatusColorSettings.storageKey) private var statusColorsRaw = ""
    @AppStorage(TaskDisplaySettings.detailedRemainingKey) private var detailedRemaining = true
    @AppStorage(TaskDisplaySettings.hideFinishedKey) private var hideFinished = false
    @AppStorage(FocusTimerWindow.closeEditorKey) private var closeEditorOnFocus = false

    private struct PendingImport: Identifiable {
        let id = UUID()
        let fileName: String
        let raw: String
    }
    @State private var notificationsDenied = false
    @AppStorage(NotificationSettings.enabledKey) private var notificationsEnabled = false
    @AppStorage(NotificationSettings.taskNearbyKey) private var notifyTaskNearby = true
    @AppStorage(NotificationSettings.taskDueKey) private var notifyTaskDue = true
    @AppStorage(NotificationSettings.habitsKey) private var notifyHabits = true
    @AppStorage(NotificationSettings.daytimeKey) private var notifyDaytime = true
    @AppStorage(DailyBriefSettings.enabledKey) private var briefEnabled = false
    @AppStorage(DailyBriefSettings.onFirstOpenKey) private var briefOnFirstOpen = true
    @AppStorage(DailyBriefSettings.fixedTimeKey) private var briefFixedTime = false
    @AppStorage(DailyBriefSettings.fixedMinutesKey) private var briefFixedMinutes = 9 * 60
    @AppStorage(NotificationSettings.daytimeMinutesKey) private var notifyDaytimeMinutes = 9 * 60
    @AppStorage(NotificationSettings.nearbyHoursKey) private var notifyNearbyHours = 24
    @AppStorage(DailySummary.enabledKey) private var dailySummaryEnabled = false
    @AppStorage(DailySummary.minutesKey) private var dailySummaryMinutes = 9 * 60
    @AppStorage(CelebrationSettings.enabledKey) private var celebrate = true
    @AppStorage(TaskDisplaySettings.tapOpensDetailKey) private var tapOpensDetail = true
    @AppStorage(MotivationalQuotes.enabledKey) private var showQuotes = true
    @State private var updateState = UpdateState.idle
    @AppStorage(AutoArchive.enabledKey) private var autoArchive = false
    @AppStorage(AutoArchive.daysKey) private var autoArchiveDays = AutoArchive.defaultDays
    @AppStorage(ShareLinkSettings.detectClipboardKey) private var detectShareLinks = false
    @AppStorage(DisplayScale.storageKey) private var displayScaleRaw = DisplayScale.standard.rawValue
    @AppStorage(TodayStyle.storageKey) private var todayStyleRaw = TodayStyle.classic.rawValue

    /// 可用的分类：没有通知控制器或备份时不显示对应分类。
    private var categories: [SettingsCategory] {
        SettingsCategory.allCases.filter {
            switch $0 {
            case .notifications: notifications != nil
            case .backup: backup != nil
            default: true
            }
        }
    }

    private var category: SettingsCategory {
        let chosen = pinnedCategory ?? SettingsCategory(rawValue: categoryRaw) ?? .sync
        return categories.contains(chosen) ? chosen : .sync
    }

    var body: some View {
        Group {
            switch layout {
            case .window: sidebarLayout
            case .page: cardLayout
            }
        }
        .onAppear { form = sync.settings }
        .onChange(of: form) { old, new in
            invalidateProbe()
            if !old.sameAccount(as: new) { password = "" }
        }
        .onChange(of: password) { invalidateProbe() }
        .onDisappear { invalidateProbe() }
        .alert("云端没有找到同步文件", isPresented: Binding(
            get: { sync.pendingCreation != nil }, set: { _ in }
        ), presenting: sync.pendingCreation) { confirmation in
            Button("先检查地址", role: .cancel) {
                guard sync.cancelPendingSync(confirmation) else { return }
                form = sync.settings
                message = String(localized: "同步已关闭，请确认服务器地址与手机一致")
            }
            Button("新建同步文件") { sync.confirmCreatingRemoteFile(confirmation) }
        } message: { confirmation in
            Text(verbatim: String(localized: "在 \(confirmation.remoteFileURL) 没有找到同步文件。\n\n如果手机已经在使用同步，通常是服务器地址不一致（例如少了一层文件夹）。请对照手机「云与同步 → WebDAV」中的地址。\n\n只有这是第一台开始同步的设备时，才选择「新建同步文件」。"))
        }
    }

    // MARK: - Layouts

    private var sidebarLayout: some View {
        HStack(spacing: 0) {
            categoryList
                .frame(width: 190)
            Divider()
            detail(category)
                .id(category)
        }
        .navigationTitle("设置")
    }

    private var cardLayout: some View {
        NavigationStack(path: $path) {
            SettingsCardGrid(categories: categories, status: cardStatus) { path = [$0] }
                .topAtmosphere(t.primary)
                .navigationTitle("设置")
                .navigationDestination(for: SettingsCategory.self) { item in
                    detail(item).navigationTitle(item.title)
                }
        }
        .onAppear {
            if let pinnedCategory { path = [pinnedCategory] }
            openRequested()
        }
        .onChange(of: openRequestRaw) { openRequested() }
    }

    /// 其他地方要求打开某个分类（例如 Lifi 的「打开设置」、任务页的「设置同步」）。
    private func openRequested() {
        guard let item = SettingsCategory(rawValue: openRequestRaw) else { return }
        openRequestRaw = ""
        if categories.contains(item) { path = [item] }
    }

    /// 一个分类的分组表单：顶部大图标、标题与说明，下面是各分组。
    /// 表单铺满宽度（工具栏下的分隔线才不会只画一段），内容用边距限制在 680 以内居中。
    private func detail(_ item: SettingsCategory) -> some View {
        GeometryReader { proxy in
            Form {
                categoryHeader(item)
                content(for: item)
            }
            .formStyle(.grouped)
            .contentMargins(.horizontal, max(0, (proxy.size.width - 680) / 2), for: .scrollContent)
        }
    }

    /// 卡片右上角的当前状态（例如「已开启」「上次同步 14:02」）；没有可说的状态时为 nil。
    private func cardStatus(_ item: SettingsCategory) -> SettingsCardGrid.Status? {
        switch item {
        case .sync:
            switch sync.status {
            case .disabled: return .init(text: String(localized: "未启用"))
            case .idle: return .init(text: String(localized: "等待同步"))
            case .syncing, .backingUp: return .init(text: String(localized: "正在同步…"))
            case .awaitingConfirmation: return .init(text: String(localized: "等待确认"), color: .orange)
            case .succeeded(let date): return .init(text: String(localized: "上次同步 \(date.formatted(date: .omitted, time: .shortened))"))
            case .failed: return .init(text: String(localized: "同步失败"), color: t.error)
            }
        case .notifications: return .init(text: notificationsEnabled ? String(localized: "已开启") : String(localized: "已关闭"))
        case .lifi: return LifiSettings.isAvailable ? .init(text: LifiSettings.isEnabled ? String(localized: "已启用") : String(localized: "未启用")) : nil
        case .today: return .init(text: (TodayStyle(rawValue: todayStyleRaw) ?? .classic).title)
        case .menuBar: return .init(text: menuBarEnabled ? String(localized: "显示") : String(localized: "隐藏"))
        case .appearance: return .init(text: (AppearanceMode(rawValue: appearance) ?? .system).label)
        case .about: return (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).map { .init(text: "v\($0)") }
        case .general, .backup, .taskCard: return nil
        }
    }

    // MARK: - Categories

    private var categoryList: some View {
        List(selection: Binding(get: { category }, set: { if let value = $0 { categoryRaw = value.rawValue } })) {
            ForEach(categories) { item in
                Label {
                    Text(item.title)
                } icon: {
                    IconTile(systemImage: item.systemImage, color: item.tint)
                }
                .badge(item == .sync && syncFailed ? Text("!") : nil)
                .tag(item)
            }
        }
        .listStyle(.sidebar)
    }

    private var syncFailed: Bool {
        if case .failed = sync.status { return true }
        return false
    }

    /// 分类顶部的大图标、标题与说明。
    private func categoryHeader(_ item: SettingsCategory) -> some View {
        Section {
            HStack(spacing: 12) {
                IconTile(systemImage: item.systemImage, color: item.tint, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.title3.weight(.bold))
                    Text(item.subtitle).font(.callout).foregroundStyle(t.onSurfaceVariant)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private func content(for item: SettingsCategory) -> some View {
        switch item {
        case .general: LoginItemSection(store: LoginItemStore(service: loginItem))
        case .sync:
            syncSection
            if !checks.isEmpty { probeSection }
            statusSection
        case .notifications:
            notificationSection
            dailySummarySection
            dailyBriefSection
        case .lifi: LifiSettingsSection(database: lifiDatabase)
        case .backup: backupSection
        case .today: todaySection
        case .menuBar: menuBarSection
        case .taskCard: taskCardSection
        case .appearance: appearanceSection
        case .about: aboutSection
        }
    }

    // MARK: - Sections

    private var syncSection: some View {
        Section {
            TextField("服务器地址", text: $form.serverURL, prompt: Text("https://dav.jianguoyun.com/dav/"))
            TextField("用户名", text: $form.username, prompt: Text("账号邮箱"))
            SecureField("应用密码", text: $password, prompt: Text(hasStoredPassword ? "已保存在钥匙串（留空则不修改）" : "第三方应用密码"))
                .task(id: form) {
                    let account = form
                    passwordAccount = nil
                    guard account.validationError == nil else { return }
                    // 不在 body 里同步读钥匙串。输入尚未完成时也不逐字查询。
                    do { try await _Concurrency.Task.sleep(for: .milliseconds(200)) } catch { return }
                    let exists = await sync.storedPassword(for: account)?.isEmpty == false
                    guard !_Concurrency.Task.isCancelled, account.sameAccount(as: form) else { return }
                    passwordAccount = exists ? account : nil
                }
            Toggle("启用同步", isOn: $form.enabled)
            HStack {
                if let message {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(probing ? "检测中…" : "检测服务器") { probe() }
                    .disabled(probing || form.validationError != nil || (password.isEmpty && !hasStoredPassword))
                Button("保存") { save() }
                    .buttonStyle(.borderedProminent)
            }
        } header: {
            Text("WebDAV 同步")
        } footer: {
            Text(verbatim: String(localized: "坚果云：地址填 https://dav.jianguoyun.com/dav/ 加上与手机相同的文件夹，密码使用「第三方应用管理」中生成的应用密码。同步文件与手机相同：<地址>/Deadliner/kmp-changelog-v1.json。"))
        }
    }

    private var probeSection: some View {
        Section("检测结果") {
            ForEach(checks) { check in
                LabeledContent {
                    Text(check.detail)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                } label: {
                    Label(check.title, systemImage: check.state == .ok ? "checkmark.circle.fill" : check.state == .warning ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(check.state == .ok ? Color.green : check.state == .warning ? Color.orange : Color.red)
                }
            }
        }
    }

    private var statusSection: some View {
        Section("同步状态") {
            Picker("后台同步", selection: Binding(get: { sync.settings.backgroundInterval }, set: { sync.setBackgroundInterval($0) })) {
                ForEach(SyncSettings.intervalOptions, id: \.minutes) { Text($0.title).tag($0.minutes) }
            }
            .help("应用在后台或只开着菜单栏时的同步间隔；在前台时会在修改后和每分钟自动同步")
            HStack {
                Label(statusText, systemImage: statusIcon)
                    .foregroundStyle(statusTint)
                Spacer()
                Button("立即同步") { sync.syncNow() }
                    .disabled(sync.status == .disabled || sync.status == .syncing || sync.status == .backingUp)
            }
            ForEach(sync.log.prefix(8)) { entry in
                LabeledContent(entry.date.formatted(date: .abbreviated, time: .standard)) {
                    Text(entry.succeeded ? (entry.applied > 0 ? String(localized: "成功，合并了 \(entry.applied) 项云端修改") : String(localized: "成功")) : (entry.message ?? String(localized: "失败")))
                        .foregroundStyle(entry.succeeded || entry.message == SyncController.transientMessage ? Color.secondary : Color.red)
                        .lineLimit(2)
                }
                .font(.callout)
            }
            if let backup = sync.lastBackup {
                LabeledContent("启用前的云端备份") {
                    Text(backup.lastPathComponent).textSelection(.enabled).foregroundStyle(.secondary)
                }
                .font(.callout)
            }
            if let directory = Diagnostics.directory() {
                HStack {
                    Text("诊断日志").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("在访达中显示") {
                        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([directory])
                    }
                }
                .help("同步与数据层的运行记录，排查问题时可以发给开发者；不含任务内容和密码")
            }
        }
    }

    private var menuBarSection: some View {
        Section {
            Toggle("在菜单栏显示 Deadliner", isOn: $menuBarEnabled)
            if menuBarEnabled {
                Picker("菜单栏显示", selection: $statusStyleRaw) {
                    ForEach(StatusItemStyle.allCases) { Text($0.title).tag($0.rawValue) }
                }
                if statusStyleRaw == StatusItemStyle.stats.rawValue {
                    ForEach(StatusField.allCases) { field in
                        Toggle(field.title, isOn: Binding(
                            get: { StatusField.decode(fieldsRaw).contains(field) },
                            set: { on in
                                var fields = StatusField.decode(fieldsRaw).filter { $0 != field }
                                if on { fields.append(field) }
                                fields.sort { StatusField.allCases.firstIndex(of: $0)! < StatusField.allCases.firstIndex(of: $1)! }
                                fieldsRaw = StatusField.encode(fields.isEmpty ? [field] : fields)
                            }
                        ))
                        .padding(.leading, 16)
                    }
                }
                Picker("面板风格", selection: $panelStyleRaw) {
                    ForEach(PanelStyle.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                ForEach(PanelSection.allCases) { section in
                    Toggle(section.title, isOn: Binding(
                        get: { PanelSection.decode(sectionsRaw).contains(section) },
                        set: { on in
                            var sections = PanelSection.decode(sectionsRaw).filter { $0 != section }
                            if on { sections.append(section) }
                            sections.sort { PanelSection.allCases.firstIndex(of: $0)! < PanelSection.allCases.firstIndex(of: $1)! }
                            sectionsRaw = PanelSection.encode(sections)
                        }
                    ))
                    .padding(.leading, 16)
                }
                if PanelSection.decode(sectionsRaw).contains(.overview) {
                    DisclosureGroup("概况数据（最多 \(PanelStat.maxCount) 项，已选 \(PanelStat.decode(statsRaw).count)）") {
                        ForEach(PanelStat.allCases) { stat in
                            let selected = PanelStat.decode(statsRaw)
                            Toggle(isOn: Binding(
                                get: { selected.contains(stat) },
                                set: { on in
                                    var stats = selected.filter { $0 != stat }
                                    if on { stats.append(stat) }
                                    stats.sort { PanelStat.allCases.firstIndex(of: $0)! < PanelStat.allCases.firstIndex(of: $1)! }
                                    statsRaw = PanelStat.encode(stats)
                                }
                            )) {
                                Text(stat.title)
                                Text(stat.detail)
                            }
                            .disabled(!selected.contains(stat) && selected.count >= PanelStat.maxCount)
                        }
                    }
                    .padding(.leading, 16)
                }
                if PanelSection.decode(sectionsRaw).contains(.tasks) {
                    Picker("即将到期范围", selection: $upcomingRaw) {
                        ForEach(UpcomingRange.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .help("预设范围总是显示已逾期的任务；自定义范围只显示截止日期在范围内的任务")
                    .onChange(of: upcomingRaw) {
                        if upcomingRaw == UpcomingRange.custom.rawValue && DateRange.decode(upcomingCustomRaw) == nil {
                            editingUpcomingRange = true
                        }
                    }
                    if upcomingRaw == UpcomingRange.custom.rawValue {
                        LabeledContent("自定义范围") {
                            Button((DateRange.decode(upcomingCustomRaw) ?? .fallback).label) { editingUpcomingRange = true }
                        }
                        .sheet(isPresented: $editingUpcomingRange) {
                            DateRangeSheet(initial: DateRange.decode(upcomingCustomRaw) ?? .fallback) { selection in
                                upcomingCustomRaw = selection.encoded
                                editingUpcomingRange = false
                            } onCancel: {
                                editingUpcomingRange = false
                                if DateRange.decode(upcomingCustomRaw) == nil { upcomingRaw = UpcomingRange.all.rawValue }
                            }
                        }
                    }
                }
                if PanelSection.decode(sectionsRaw).contains(.focusChart) {
                    Picker("专注图表", selection: $focusChartRaw) {
                        ForEach(FocusChartOrientation.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .help("「最近 7 天专注」的柱子方向；悬停在某一天上可以看到具体时长")
                }
            }
        } header: {
            Text("菜单栏")
        } footer: {
            Text("面板使用 Liquid Glass（macOS 26 及以上）；更早的系统使用毛玻璃。")
        }
    }

    @ViewBuilder
    private var taskCardSection: some View {
        Section("任务卡片") {
            Toggle("正向进度条", isOn: $forwardProgress)
            Text("开启后进度条随时间增长（已过去的比例），关闭时随时间缩短（剩余的比例）。")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("剩余时间详细显示", isOn: $detailedRemaining)
            Text("开启时显示「2天 3小时」，关闭时只显示「2天」。")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("任务页不显示已完成和已放弃的任务", isOn: $hideFinished)
            Text("只影响这台 Mac 的任务页；按「完成时机」筛选时仍会显示。手机和同步数据不变。")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("点按卡片打开任务详情", isOn: $tapOpensDetail)
            Text("与手机相同：点按卡片先查看详情（时间进度、备注、子任务），在详情中再编辑。关闭后点按卡片直接打开编辑窗口。右键菜单中两者都有。")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("完成时显示动画效果", isOn: $celebrate)
            Text("把进行中的任务标记为完成时，窗口上方会撒出彩带。开启系统的「减少动态效果」时不播放。")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("任务页显示鼓励语句", isOn: $showQuotes)
            Text("在任务页顶部显示一句鼓励的话，每分钟换一句。")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            Toggle("自动归档已完成的任务", isOn: $autoArchive)
            if autoArchive {
                Picker("完成后多久归档", selection: $autoArchiveDays) {
                    ForEach(AutoArchive.dayOptions, id: \.self) { Text("\($0) 天").tag($0) }
                }
            }
        } header: {
            Text("自动归档")
        } footer: {
            Text(autoArchive
                 ? "任务完成 \(autoArchiveDays) 天后自动移入归档（打开应用、回到前台和每天零点时检查）。归档会同步到其他设备，可以在归档页恢复。放弃的任务不会自动归档。"
                 : "开启后，完成超过设定天数的任务会自动移入归档，与手机端相同。")
        }
        .onChange(of: autoArchive) { NotificationCenter.default.post(name: AutoArchive.settingsChanged, object: nil) }
        .onChange(of: autoArchiveDays) { NotificationCenter.default.post(name: AutoArchive.settingsChanged, object: nil) }
        Section("分享链接") {
            Toggle("自动识别剪贴板中的分享链接", isOn: $detectShareLinks)
            Text("与安卓相同：复制了别人分享的任务链接后切回 Deadliner，会询问是否添加。macOS 可能会先询问是否允许 Deadliner 读取剪贴板；只在剪贴板里是网址时才读取。不开启时，可以用菜单「编辑 → 从剪贴板导入分享链接」（⇧⌘V）。在任务的右键菜单中选「复制分享链接」，可以分享给手机或其他人。")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("专注") {
            Toggle("开始专注后关闭编辑窗口", isOn: $closeEditorOnFocus)
            Text("在任务或习惯的编辑窗口中点「开始专注」后自动关闭编辑窗口，只留下计时窗。编辑窗口中未保存的修改不会保存。任务详情在开始专注后总是自动关闭。")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            TaskStatusPreview()
            ForEach(IndicatorStatus.allCases) { status in
                HStack {
                    ColorPicker(status.title, selection: Binding(
                        get: { status.solid(t) },
                        set: { statusColorsRaw = StatusColorSettings.updating(statusColorsRaw, status, to: $0) }
                    ), supportsOpacity: false)
                    if t.statusOverrides[status] != nil {
                        Button("恢复默认") { statusColorsRaw = StatusColorSettings.updating(statusColorsRaw, status, to: nil) }
                            .buttonStyle(.borderless)
                    }
                }
            }
            if !statusColorsRaw.isEmpty {
                Button("全部恢复默认") { statusColorsRaw = "" }
            }
        } header: {
            Text("状态颜色")
        } footer: {
            Text("用于任务卡片的底色和进度条，以及菜单栏面板。「未开始」指开始时间还没到的任务。颜色只保存在这台 Mac 上。")
        }
    }

    private var todaySection: some View {
        Section {
            Picker("页面样式", selection: $todayStyleRaw) {
                ForEach(TodayStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Text((TodayStyle(rawValue: todayStyleRaw) ?? .classic).detail)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("「今天」页")
        } footer: {
            Text("日程读取系统日历中今天的事件，第一次使用时需要允许读取日历；在「从日历导入」中取消勾选的日历不会显示。只影响这台 Mac。")
        }
    }

    private var appearanceSection: some View {
        Section("外观") {
            Picker("深浅色", selection: $appearance) {
                ForEach(AppearanceMode.allCases) { Text($0.label).tag($0.rawValue) }
            }
            Picker("顶部浮光", selection: $glowRaw) {
                ForEach(GlowStyle.allCases) { Text($0.displayName).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Toggle("衬线字体", isOn: $serif)
            Picker("显示大小", selection: $displayScaleRaw) {
                ForEach(DisplayScale.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Text("整体缩放主窗口的侧栏和页面内容；设置窗口与弹窗保持系统大小。")
                .font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                Text("主题色")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 60), spacing: 8)], spacing: 10) {
                    ForEach(ThemeAccent.allCases) { accentSwatch($0) }
                }
                Text("「经典」与手机配色一致；其他主题会改变主色与系统控件的颜色；状态色在「任务卡片 → 状态颜色」中单独设置。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            TaskStatusPreview(statuses: [.undergo, .notStarted])
        }
    }

    private var dailySummarySection: some View {
        Section {
            Toggle("每日摘要通知", isOn: $dailySummaryEnabled)
                .disabled(!notificationsEnabled)
            if dailySummaryEnabled {
                LabeledContent("推送时间") {
                    DeadlinerDatePicker(selection: Binding(
                        get: { Calendar.current.date(bySettingHour: dailySummaryMinutes / 60, minute: dailySummaryMinutes % 60,
                                                     second: 0, of: Date()) ?? Date() },
                        set: {
                            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                            dailySummaryMinutes = (c.hour ?? 9) * 60 + (c.minute ?? 0)
                        }
                    ), components: .time)
                }
            }
        } header: {
            Text("每日摘要")
        } footer: {
            Text("与安卓相同：每天固定时间推送一条通知，显示今天到期、已逾期和进行中的任务数，点开进入概览。需要先启用通知。")
        }
        .onChange(of: dailySummaryEnabled) { notifications?.refresh() }
        .onChange(of: dailySummaryMinutes) { notifications?.refresh() }
        .onChange(of: notificationsEnabled) { notifications?.refresh() }
    }

    private var dailyBriefSection: some View {
        Section {
            Toggle("每日概览弹窗", isOn: $briefEnabled)
            if briefEnabled {
                Toggle("每天第一次打开电脑时弹出", isOn: $briefOnFirstOpen)
                Toggle("每天固定时间弹出", isOn: $briefFixedTime)
                if briefFixedTime {
                    LabeledContent("弹出时间") {
                        DeadlinerDatePicker(selection: Binding(
                            get: { Calendar.current.date(bySettingHour: briefFixedMinutes / 60, minute: briefFixedMinutes % 60,
                                                         second: 0, of: Date()) ?? Date() },
                            set: {
                                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                                briefFixedMinutes = (c.hour ?? 9) * 60 + (c.minute ?? 0)
                            }
                        ), components: .time)
                    }
                }
            }
        } header: {
            Text("每日概览")
        } footer: {
            Text("在所有窗口最上层显示正在进行的任务和今天的习惯（分两组）。「第一次打开电脑」指每天第一次启动、唤醒或解锁这台 Mac，需要 Deadliner 正在运行。可以在「通用」中开启「登录时打开 Deadliner」，这样登录后就会弹出。")
        }
    }

    private var notificationSection: some View {
        Section {
            Toggle("启用通知", isOn: Binding(get: { notificationsEnabled }, set: { setNotifications($0) }))
            if notificationsEnabled {
                Toggle("任务临近到期提醒", isOn: $notifyTaskNearby)
                if notifyTaskNearby {
                    Picker("提前", selection: $notifyNearbyHours) {
                        ForEach(NotificationSettings.nearbyHourOptions, id: \.self) { hours in
                            Text(TaskReminderOptions.phrase(hours: hours)).tag(hours)
                        }
                    }
                }
                Toggle("任务到期时提醒", isOn: $notifyTaskDue)
                Toggle("习惯打卡提醒", isOn: $notifyHabits)
                Toggle("23:59 截止的任务改在白天提醒", isOn: $notifyDaytime)
                if notifyDaytime {
                    LabeledContent("白天提醒时间") {
                        DeadlinerDatePicker(selection: Binding(
                            get: { Calendar.current.date(bySettingHour: notifyDaytimeMinutes / 60, minute: notifyDaytimeMinutes % 60,
                                                         second: 0, of: Date()) ?? Date() },
                            set: {
                                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                                notifyDaytimeMinutes = (c.hour ?? 9) * 60 + (c.minute ?? 0)
                            }
                        ), components: .time)
                    }
                }
            }
            if notificationsDenied {
                HStack {
                    Text("系统设置中没有允许 Deadliner 发送通知。").font(.caption).foregroundStyle(t.error)
                    Spacer()
                    Button("打开系统设置") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    }
                }
            }
        } header: {
            Text("通知")
        } footer: {
            Text("到期和习惯提醒由 Core 计算，与手机一致；临近提醒默认提前 1 天，可以改成提前几小时或几天（只在这台 Mac 上）。23:59 截止的任务原本在午夜前后提醒，开启后改在白天时间提醒（临近提醒移到它所在那天的白天）。同一时刻的多条任务提醒会合并成一条。习惯提醒会提前排好，退出 Deadliner 后也照常弹出；习惯和任务不多时能排到几周后，多时只有几天。")
        }
        .onChange(of: notifyNearbyHours) { notifications?.refresh(force: true) }
        .onChange(of: notifyTaskNearby) { notifications?.refresh(force: true) }
        .onChange(of: notifyTaskDue) { notifications?.refresh(force: true) }
        .onChange(of: notifyHabits) { notifications?.refresh(force: true) }
        .onChange(of: notifyDaytime) { notifications?.refresh(force: true) }
        .onChange(of: notifyDaytimeMinutes) { notifications?.refresh(force: true) }
        .task {
            if notificationsEnabled { notificationsDenied = await NotificationController.authorizationStatus() == .denied }
        }
    }

    private func setNotifications(_ enabled: Bool) {
        guard enabled else {
            notificationsEnabled = false
            notificationsDenied = false
            notifications?.refresh(force: true)
            return
        }
        _Concurrency.Task {
            let granted = await NotificationController.requestAuthorization()
            notificationsDenied = !granted
            notificationsEnabled = granted
            notifications?.refresh(force: true)
        }
    }

    private var backupSection: some View {
        Section {
            LabeledContent("导出备份") {
                Button("导出…") { exportBackup() }
            }
            LabeledContent("导入备份") {
                Button("导入…") { chooseBackupToImport() }
            }
            if let backupMessage {
                Text(verbatim: backupMessage).font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("备份")
        } footer: {
            Text("导出全部任务、习惯、分类与专注记录，格式与手机端一致。导入会替换这台 Mac 上的全部数据，导入前自动保存一份当前数据。")
        }
        .confirmationDialog("用「\(pendingImport?.fileName ?? "")」替换这台 Mac 上的全部数据？",
                            isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }),
                            presenting: pendingImport) { item in
            Button("导入并替换", role: .destructive) { importBackup(item) }
        } message: { _ in
            Text("导入前会把当前数据自动保存到本机。\n\n启用同步时，导入不会删除手机或云端的数据：下次同步会按修改时间合并，云端较新的内容会保留。")
        }
    }

    private func chooseBackupToImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let raw = try LocalBackup.check(Data(contentsOf: url))
            pendingImport = PendingImport(fileName: url.lastPathComponent, raw: raw)
        } catch {
            backupMessage = error.localizedDescription
        }
    }

    private func importBackup(_ item: PendingImport) {
        guard let backup else { return }
        do {
            let safety = try backup.restore(item.raw, safetyDirectory: LocalBackup.defaultSafetyDirectory())
            backupMessage = String(localized: "已导入。原来的数据保存在 \(safety.path(percentEncoded: false))")
            onBackupImported?()
        } catch {
            backupMessage = error.localizedDescription
        }
    }

    private func exportBackup() {
        guard let backup else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = LocalBackup.suggestedFileName()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try backup.export(to: url)
            backupMessage = String(localized: "已导出到 \(url.path(percentEncoded: false))")
        } catch {
            backupMessage = String(localized: "导出失败：\(error.localizedDescription)")
        }
    }

    private var aboutSection: some View {
        Section("关于") {
            LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
            LabeledContent("检查更新") {
                HStack(spacing: 8) {
                    switch updateState {
                    case .idle: EmptyView()
                    case .checking: ProgressView().controlSize(.small)
                    case .result(.upToDate(let current)): Text("已是最新版本（\(current)）").foregroundStyle(.secondary)
                    case .result(.available(let version, let page)):
                        Text("发现新版本 \(version)")
                        Link("前往下载", destination: page)
                    case .failed(let message): Text("检查失败：\(message)").foregroundStyle(.red).lineLimit(2)
                    }
                    Button("检查") { checkForUpdates() }
                        .disabled(updateState == .checking)
                }
            }
            if case .result(.available) = updateState, LifiSettings.isAvailable {
                Text("下载页提供的是公开版，不含 Lifi AI；当前使用的 AI 版需要在本机重新打包。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("新手引导") {
                Button("重新显示") { UserDefaults.standard.set(false, forKey: Onboarding.doneKey) }
            }
            LabeledContent("Core") {
                Text(MacCoreContainer.coreVersion)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
    }

    enum UpdateState: Equatable {
        case idle, checking
        case result(UpdateChecker.Outcome)
        case failed(String)
    }

    private func checkForUpdates() {
        updateState = .checking
        _Concurrency.Task {
            do { updateState = .result(try await UpdateChecker.check()) } catch { updateState = .failed(error.localizedDescription) }
        }
    }

    private func accentSwatch(_ accent: ThemeAccent) -> some View {
        let selected = accentRaw == accent.rawValue
        let color = accent.color ?? DeadlinerPalette.of(t.isDark ? .dark : .light).primary
        return Button { accentRaw = accent.rawValue } label: {
            VStack(spacing: 4) {
                Circle()
                    .fill(color)
                    .frame(width: 24, height: 24)
                    .overlay(Circle().strokeBorder(t.onSurface, lineWidth: selected ? 2.5 : 0).padding(-4))
                Text(accent.displayName)
                    .font(.caption)
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("主题色 \(accent.displayName)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Status

    private var statusText: String {
        switch sync.status {
        case .disabled: String(localized: "同步未启用")
        case .backingUp: String(localized: "正在备份云端数据…")
        case .awaitingConfirmation: String(localized: "等待确认：云端没有找到同步文件")
        case .idle: String(localized: "等待同步")
        case .syncing: String(localized: "正在同步…")
        case .succeeded(let date): String(localized: "上次同步：\(date.formatted(date: .omitted, time: .shortened))")
        case .failed(let reason): String(localized: "同步失败：\(reason)")
        }
    }

    private var statusIcon: String {
        switch sync.status {
        case .disabled: "icloud.slash"
        case .idle, .syncing, .backingUp: "arrow.triangle.2.circlepath"
        case .awaitingConfirmation: "questionmark.circle"
        case .succeeded: "checkmark.icloud"
        case .failed: "exclamationmark.icloud"
        }
    }

    private var statusTint: Color {
        switch sync.status {
        case .disabled, .idle, .syncing, .backingUp: .secondary
        case .awaitingConfirmation: .orange
        case .succeeded: .green
        case .failed: .red
        }
    }

    // MARK: - Actions

    private func save() {
        do {
            try sync.save(form, password: password.isEmpty ? nil : password)
            if !password.isEmpty { passwordAccount = form }
            password = ""
            message = form.enabled ? String(localized: "已保存，开始同步") : String(localized: "已保存，同步已关闭")
        } catch {
            message = error.localizedDescription
        }
    }

    private func invalidateProbe() {
        probeTask?.cancel()
        probeTask = nil
        probing = false
        checks = []
    }

    private func probe() {
        invalidateProbe()
        probing = true
        let account = form
        let typed = password
        probeTask = _Concurrency.Task {
            let secret = typed.isEmpty ? await sync.storedPassword(for: account) : typed
            guard !_Concurrency.Task.isCancelled else { return }
            guard let secret, !secret.isEmpty else {
                message = String(localized: "请填写应用密码")
                probing = false
                return
            }
            let result = await WebDavProbe(settings: account, password: secret).run()
            guard !_Concurrency.Task.isCancelled, form == account, password == typed else { return }
            checks = result
            probing = false
        }
    }
}
