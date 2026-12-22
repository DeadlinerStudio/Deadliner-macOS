import XCTest
import SwiftUI
import ScreenCaptureKit
@testable import DeadlinerTestHost

/// 用占位数据渲染任务页截图（浅色 / 深色），供人工对照手机界面。
/// 截图保存在测试进程临时目录下的 `deadliner-snapshots/`，路径会打印到测试日志。
@MainActor
final class TaskListSnapshotTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testRenderTaskListLightAndDark() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, tokens, scheme) in [("tasks-light", DeadlinerPalette.light, ColorScheme.light), ("tasks-dark", DeadlinerPalette.dark, ColorScheme.dark)] {
            let view = TaskListContent(
                tasks: TaskListStore.sorted(sampleTasks, by: .dueDate),
                totalCount: sampleTasks.count,
                categories: sampleCategories,
                isLoading: false,
                errorMessage: nil,
                searchText: "",
                now: now
            )
            .environment(\.palette, tokens)
            .environment(\.colorScheme, scheme)

            // ImageRenderer 画不出 ScrollView / TextField，改为放进屏幕外的真实窗口后抓取位图。
            let size = NSSize(width: 1180, height: 560)
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = hosting
            window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
            window.orderBack(nil)
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            hosting.layoutSubtreeIfNeeded()

            let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            window.orderOut(nil)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            if name.hasPrefix("sheet-") {
            var colors = Set<Int>()
            for y in stride(from: rep.pixelsHigh / 12, to: rep.pixelsHigh, by: 5) {
                for x in stride(from: 0, to: rep.pixelsWide, by: 5) {
                    if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.8 {
                        colors.insert(Int(c.redComponent * 255) << 16 | Int(c.greenComponent * 255) << 8 | Int(c.blueComponent * 255))
                    }
                }
            }
            XCTAssertGreaterThan(colors.count, 20, name)
        }
        let url = directory.appendingPathComponent("\(name).png")
            try png.write(to: url)
            print("SNAPSHOT \(url.path)")
        }
    }

    /// 编辑器与分类管理的截图（使用临时数据库，数据为占位内容）。
    func testRenderEditorAndCategoryManager() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deadliner-snapshot-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = MacCoreContainer(databaseURL: directory.appendingPathComponent("db.sqlite"), deviceId: "snapshot")
        defer { container.close() }
        let commands = TaskCommands(database: container.database) {}
        let categoryCommands = CategoryCommands(database: container.database) {}
        let draft = TaskDraft(
            id: "preview", title: "示例任务 A", note: "示例备注", startAt: nil, dueAt: now.addingTimeInterval(86400 * 3),
            categoryId: categoryCommands.list().first?.id, isStarred: true,
            subtasks: [.init(id: "1", content: "子任务一", isCompleted: true), .init(id: "2", content: "子任务二", isCompleted: false)]
        )
        for (scheme, tokens) in [(ColorScheme.light, DeadlinerPalette.light), (ColorScheme.dark, DeadlinerPalette.dark)] {
            let suffix = scheme == .dark ? "dark" : "light"
            try capture(
                TaskEditorSheet(commands: commands, categoryCommands: categoryCommands, draft: draft) {}
                    .environment(\.palette, tokens).environment(\.colorScheme, scheme),
                size: NSSize(width: 520, height: 660), scheme: scheme, name: "editor-\(suffix)"
            )
            try capture(
                CategoryManagerSheet(commands: categoryCommands) {}
                    .environment(\.palette, tokens).environment(\.colorScheme, scheme),
                size: NSSize(width: 480, height: 560), scheme: scheme, name: "categories-\(suffix)"
            )
        }
    }

    /// 习惯页、归档页与带侧栏的整体布局截图（占位数据）。
    func testRenderHabitsArchiveAndSidebar() async throws {
        func habit(_ id: String, _ name: String, done: Int, target: Int, kind: HabitItem.ActionKind = .checkOff, unit: String? = nil,
                   window: HabitItem.GoalWindow = .scheduledDay, due: Bool = true, completed: Bool = false, category: String? = nil) -> HabitItem {
            HabitItem(id: id, name: name, note: "", colorHex: nil, categoryId: category, doneCount: done, targetCount: target,
                      isCompleted: completed, canApplyPrimaryAction: due, actionKind: kind, actionAmount: kind == .addQuantity ? 250 : 1,
                      unit: unit, goalWindow: window, scheduleKind: .weeklyDays, weekdaysMask: nil, isDue: due,
                      dueReason: due ? "DUE" : "WEEKDAY_NOT_SELECTED", hintKind: nil, daysUntil: nil)
        }
        let calendar = Calendar.current
        let monday = calendar.date(from: calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now))!
        let week = (0..<7).map { offset -> HabitDay in
            let date = HabitDates.string(calendar.date(byAdding: .day, value: offset, to: monday)!)
            return HabitDay(date: date, completed: offset % 3, total: 3, fraction: Double(offset % 3) / 3)
        }
        let selected = week[3].date
        let habitsView = HabitsContent(
            daily: [habit("1", "示例习惯 A", done: 1, target: 1, completed: true, category: "c2"),
                    habit("2", "示例习惯 B", done: 500, target: 2000, kind: .addQuantity, unit: "ml"),
                    habit("3", "示例习惯 C", done: 0, target: 1, category: "c3")],
            period: [habit("4", "示例习惯 D", done: 2, target: 3, window: .week)],
            upcoming: [habit("5", "示例习惯 E", done: 0, target: 1, due: false)],
            week: week, selectedDate: selected, categories: sampleCategories, isLoading: false, errorMessage: nil,
            searchText: ""
        )
        let archiveView = ArchiveContent(
            tasks: Array(sampleTasks.prefix(2)).map { var task = $0; task.state = .archived; return task },
            habits: [.init(id: "h", name: "示例习惯 F", colorHex: "#10B981", categoryId: nil)],
            categories: sampleCategories
        )
        for (scheme, tokens) in [(ColorScheme.light, DeadlinerPalette.light), (ColorScheme.dark, DeadlinerPalette.dark)] {
            let suffix = scheme == .dark ? "dark" : "light"
            try await captureGlass(
                HStack(spacing: 0) { Sidebar(page: .constant(.habits)); habitsView }
                    .environment(\.palette, tokens).environment(\.colorScheme, scheme),
                size: NSSize(width: 1240, height: 680), scheme: scheme, name: "habits-\(suffix)"
            )
            try capture(
                archiveView.environment(\.palette, tokens).environment(\.colorScheme, scheme),
                size: NSSize(width: 1000, height: 480), scheme: scheme, name: "archive-\(suffix)"
            )
        }
    }

    /// 习惯编辑器与专注页截图（占位数据）。
    func testRenderHabitEditorAndFocus() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deadliner-snapshot-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = MacCoreContainer(databaseURL: directory.appendingPathComponent("db.sqlite"), deviceId: "snapshot")
        defer { container.close() }
        var draft = HabitDraft()
        draft.id = "preview"
        draft.name = "示例习惯 A"
        draft.colorHex = "#10B981"
        draft.weekdaysMask = 0b001_0101
        draft.trackingMode = .quantity
        draft.unit = "ml"
        draft.defaultIncrement = 250
        draft.targetCount = 2000
        draft.reminderEnabled = true
        let categories = CategoryCommands(database: container.database) {}.list()
        let sessions: [FocusStore.Session] = (0..<5).map { index in
            let start = now.addingTimeInterval(Double(-index) * 9000)
            return .init(id: "\(index)", title: "示例任务 \(index + 1)", isHabit: index == 2, isCountdown: index % 2 == 0,
                         startedAt: start, endedAt: start.addingTimeInterval(1500), durationSeconds: 1500,
                         completionKind: index == 0 ? "FOCUS_AND_TASK_COMPLETED" : "FOCUS_ONLY")
        }
        for (scheme, tokens) in [(ColorScheme.light, DeadlinerPalette.light), (ColorScheme.dark, DeadlinerPalette.dark)] {
            let suffix = scheme == .dark ? "dark" : "light"
            try capture(
                HabitEditorSheet(commands: HabitCommands(database: container.database) {}, categories: categories, draft: draft) {}
                    .environment(\.palette, tokens).environment(\.colorScheme, scheme),
                size: NSSize(width: 540, height: 700), scheme: scheme, name: "habit-editor-\(suffix)"
            )
            try capture(
                FocusContent(today: .init(totalSeconds: 3000, sessionCount: 2), thisWeek: .init(totalSeconds: 27000, sessionCount: 14),
                             thisMonth: .init(totalSeconds: 90000, sessionCount: 51), allTime: .init(totalSeconds: 540000, sessionCount: 300),
                             sessions: sessions)
                    .environment(\.palette, tokens).environment(\.colorScheme, scheme),
                size: NSSize(width: 1000, height: 640), scheme: scheme, name: "focus-\(suffix)"
            )
        }
    }

    /// 设置页截图（隔离的 UserDefaults 与钥匙串，不含任何真实服务器信息）。
    func testRenderSettings() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deadliner-snapshot-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = MacCoreContainer(databaseURL: directory.appendingPathComponent("db.sqlite"), deviceId: "snapshot")
        defer { container.close() }
        let suite = "deadliner-snapshot-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        SyncSettings(serverURL: "https://dav.example.com/dav/", username: "user@example.com", enabled: false).save(to: defaults)
        let sync = SyncController(database: container.database,
                                  keychain: KeychainPasswordStore(service: "com.deadliner.macos.snapshot.\(UUID().uuidString)"),
                                  defaults: defaults) {}
        // 只构造、不启动：不注册系统通知，也不读写真实数据。
        let backup = LocalBackup(database: container.database)
        let notifications = NotificationController(database: container.database) { _, _ in }
        for (scheme, tokens) in [(ColorScheme.light, DeadlinerPalette.light), (ColorScheme.dark, DeadlinerPalette.dark)] {
            for category in SettingsCategory.allCases {
                try await captureGlass(
                    SettingsView(sync: sync, backup: backup, notifications: notifications, pinnedCategory: category)
                        .environment(\.palette, tokens).environment(\.colorScheme, scheme),
                    size: NSSize(width: 820, height: 720), scheme: scheme,
                    name: "settings-\(category.rawValue)-\(scheme == .dark ? "dark" : "light")"
                )
            }
            // 主窗口中的卡片布局：分类卡片，以及点进去的分类。
            for pinned in [nil, SettingsCategory.today] {
                try await captureGlass(
                    NavigationSplitView { Text("侧栏") } detail: {
                        SettingsView(sync: sync, backup: backup, notifications: notifications, pinnedCategory: pinned, layout: .page)
                    }
                    .environment(\.palette, tokens).environment(\.colorScheme, scheme),
                    size: NSSize(width: 1100, height: 640), scheme: scheme,
                    name: "settings-page-\(pinned?.rawValue ?? "cards")-\(scheme == .dark ? "dark" : "light")", titled: true
                )
            }
        }
    }

    /// 整窗截图：真实的 AppModel + 临时数据库（占位数据），逐页截取。
    func testRenderFullWindowPages() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deadliner-window-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(container: MacCoreContainer(databaseURL: directory.appendingPathComponent("db.sqlite"), deviceId: "window"))
        defer { model.stop() }

        let categories = model.categoryCommands.list()
        let calendar = Calendar.current
        let inDays = { (days: Double) in Date().addingTimeInterval(days * 86400) }
        let drafts: [TaskDraft] = [
            TaskDraft(title: "示例任务 A", note: "示例备注", dueAt: inDays(3), categoryId: categories[0].id, isStarred: true,
                      subtasks: [.init(id: "s1", content: "一", isCompleted: true), .init(id: "s2", content: "二", isCompleted: false)]),
            TaskDraft(title: "示例任务 B", dueAt: inDays(0.2), categoryId: categories[1].id),
            TaskDraft(title: "示例任务 C", dueAt: inDays(-1), categoryId: categories[2].id),
            TaskDraft(title: "示例任务 D", startAt: inDays(2), dueAt: inDays(9)),
            TaskDraft(title: "示例任务 E", dueAt: inDays(14)),
        ]
        for draft in drafts { try model.taskCommands.save(draft) }
        var habit = HabitDraft()
        habit.name = "示例习惯 A"
        habit.startOn = calendar.date(byAdding: .day, value: -7, to: Date())!
        try model.habitCommands.save(habit)
        habit.name = "示例习惯 B"
        habit.trackingMode = .quantity
        habit.unit = "ml"
        habit.defaultIncrement = 250
        habit.targetCount = 2000
        try model.habitCommands.save(habit)
        model.start()
        // 截图不需要新手引导弹窗。
        UserDefaults.standard.set(true, forKey: Onboarding.doneKey)

        for (scheme, tokens) in [(ColorScheme.light, DeadlinerPalette.light), (ColorScheme.dark, DeadlinerPalette.dark)] {
            // 单独截一张看图标方块与角标。
            try await captureGlass(
                Sidebar(page: .constant(.habits), syncStatus: .succeeded(now), syncNow: {}, profile: model.profile,
                        taskList: model.taskList, habitList: model.habitList)
                    .background(tokens.pageBg)
                    .environment(\.palette, tokens).environment(\.colorScheme, scheme),
                size: NSSize(width: 240, height: 560), scheme: scheme, name: "sidebar-\(scheme == .dark ? "dark" : "light")"
            )
            for page in [AppModel.Page.today, .tasks, .habits, .settings] {
                model.page = page
                try await _Concurrency.Task.sleep(for: .milliseconds(600))
                try await captureGlass(
                    MainView(model: model).environment(\.palette, tokens).environment(\.colorScheme, scheme),
                    size: NSSize(width: 1280, height: 760), scheme: scheme,
                    name: "window-\(page.rawValue)-\(scheme == .dark ? "dark" : "light")", titled: true
                )
            }
        }
    }

    /// 视图里所有的滚动视图（按子视图顺序）。
    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
    }

    /// 任务统计的分享窗口（占位数据）。
    func testRenderStatsShareSheet() throws {
        let calendar = OverviewPeriod.calendar
        let start = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))!
        let end = calendar.date(from: DateComponents(year: 2026, month: 11, day: 30))!
        let daily = (0..<30).map { OverviewStore.DayCount(date: OverviewPeriod.key(calendar.date(byAdding: .day, value: $0, to: start)!), completed: ($0 * 7) % 5) }
        let review = OverviewStore.MonthReview(daily: daily, totalTasks: 48, completedTasks: 39, completionRate: 81, overdueTasks: 3,
                                               mostActivePeriod: .evening, averageCompletionMinutes: 1500)
        let data = StatsShareData.range(scope: .selectedMonth, start: start, end: end, review: review,
                                        distribution: OverviewStore.History(completed: 39, pending: 9, abandoned: 2, overdue: 3),
                                        periods: [], timing: [:], focus: nil,
                                        now: calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 12))!)
        // 截图前清掉测试宿主里上次留下的选择，用默认排版与内容。
        for key in [StatsShareSettings.layoutKey, StatsShareSettings.styleKey, StatsShareSettings.paletteKey, StatsShareSettings.sectionsKey,
                    StatsShareSettings.itemsKey(.summary, allTime: false)] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        for (name, tokens, scheme) in [("stats-share-sheet-light", DeadlinerPalette.light, ColorScheme.light),
                                       ("stats-share-sheet-dark", DeadlinerPalette.dark, ColorScheme.dark)] {
            try capture(StatsShareSheet(data: data).background(tokens.groupBg).environment(\.palette, tokens).environment(\.colorScheme, scheme),
                        size: NSSize(width: 940, height: 760), scheme: scheme, name: name, titled: true)
        }
        // 长图排版，右栏滚到「内容」的勾选项。
        UserDefaults.standard.set(StatsShareLayout.report.rawValue, forKey: StatsShareSettings.layoutKey)
        defer { UserDefaults.standard.removeObject(forKey: StatsShareSettings.layoutKey) }
        try capture(StatsShareSheet(data: data).background(DeadlinerPalette.light.groupBg).environment(\.palette, DeadlinerPalette.light),
                    size: NSSize(width: 940, height: 760), scheme: .light, name: "stats-share-sheet-content", titled: true,
                    scrollBy: 640, scrollIndex: 1)
    }

    /// 「今天」页：宽窗口左右两栏、窄窗口上下排列（占位数据）。
    func testRenderTodayPage() throws {
        func habit(_ id: String, _ name: String, done: Int, target: Int, quantity: Bool = false,
                   window: HabitItem.GoalWindow = .scheduledDay) -> HabitItem {
            HabitItem(id: id, name: name, note: "", colorHex: nil, categoryId: id == "h1" ? "c2" : nil, doneCount: done, targetCount: target,
                      isCompleted: done >= target, canApplyPrimaryAction: true, actionKind: quantity ? .addQuantity : .checkOff,
                      actionAmount: quantity ? 250 : 1, unit: quantity ? "ml" : nil, goalWindow: window, scheduleKind: .weeklyDays,
                      weekdaysMask: nil, isDue: true, dueReason: "DUE", hintKind: nil, daysUntil: nil)
        }
        let habits = TodayPlan.Habits(
            daily: [habit("h1", "示例习惯 A", done: 1, target: 1), habit("h2", "示例习惯 B", done: 500, target: 2000, quantity: true),
                    habit("h3", "示例习惯 C", done: 0, target: 1)],
            period: [habit("h4", "示例周期目标", done: 1, target: 3, window: .week)]
        )
        for scheme in [ColorScheme.light, .dark] {
            let tokens = scheme == .dark ? DeadlinerPalette.dark : DeadlinerPalette.light
            for (width, layout) in [(1300.0, CardLayout.single), (720.0, .double)] {
                try capture(
                    TodayContent(tasks: sampleTasks, categories: sampleCategories, habits: habits, now: now,
                                 collapsed: .constant([.notStarted]), layout: layout)
                        .background(tokens.pageBg)
                        .environment(\.palette, tokens).environment(\.colorScheme, scheme),
                    size: NSSize(width: width, height: width > 1000 ? 760 : 1100), scheme: scheme,
                    name: "today-\(Int(width))-\(scheme == .dark ? "dark" : "light")"
                )
            }
        }
    }

    /// 「今天」页的标准与完整样式（占位数据）：今天已完成、日程 / 时间轴、专注、接下来 7 天、灵感、Lifi。
    func testRenderTodayStyles() throws {
        var tasks = sampleTasks
        tasks.append(TaskItem(id: "done-today", title: "今天完成的示例", note: "", startAt: nil, dueAt: now.addingTimeInterval(3600),
                              state: .completed, isStarred: false, categoryId: "c1", subtaskDone: 0, subtaskTotal: 0,
                              createdAt: now.addingTimeInterval(-86400), updatedAt: nil, completedAt: now.addingTimeInterval(-1800)))
        tasks.append(TaskItem(id: "tonight", title: "今晚到期的示例", note: "", startAt: nil, dueAt: now.addingTimeInterval(3600 * 3),
                              state: .active, isStarred: false, categoryId: nil, subtaskDone: 0, subtaskTotal: 0,
                              createdAt: now.addingTimeInterval(-86400), updatedAt: nil))
        func event(_ title: String, _ start: TimeInterval, _ end: TimeInterval, allDay: Bool = false) -> CalendarBridge.Event {
            CalendarBridge.Event(id: title, title: title, start: now.addingTimeInterval(start), end: now.addingTimeInterval(end),
                                 isAllDay: allDay, notes: "", calendarId: "c", calendarTitle: "示例日历")
        }
        let events = [event("示例全天事件", -3600 * 8, 3600 * 16, allDay: true), event("示例会议", -3600 * 3, -3600 * 2),
                      event("示例讨论", -1800, 1800), event("示例晚饭", 3600 * 2, 3600 * 3)]
        let ideas = (1...4).map { CaptureStore.Idea(id: "i\($0)", text: "示例灵感 \($0)", createdAt: now.addingTimeInterval(-3600 * Double($0)), updatedAt: nil) }
        let habits = TodayPlan.Habits(daily: [], period: [])
        let lifi = TodayLifiCard.Actions(canStart: true, plan: {}, stop: {}, resolve: { _, _ in }, openLifi: {})
        let reply = "### 建议顺序\n1. **先处理示例任务 C**：已经逾期一天。\n2. 示例讨论之后做今晚到期的示例。\n- 下午集中处理示例任务 B"
        let briefs: [String: TodayLifiBrief] = [
            "full-1300-light": TodayLifiBrief(phase: .done, reply: reply, proposals: 1, date: now),
            "full-1300-dark": TodayLifiBrief(phase: .approval(.init(id: "a", title: "允许读取任务列表？", detail: "为了回答你的问题，Lifi 需要查看相关内容。", isRead: true)),
                                             reply: "", proposals: 0, date: now),
            "full-720-light": TodayLifiBrief(phase: .running(nil), reply: "好的，我先看看你今天的任务。", proposals: 0, date: now),
        ]
        for (style, scheme, width) in [(TodayStyle.standard, ColorScheme.light, 1300.0), (.full, .light, 1300), (.full, .dark, 1300),
                                       (.full, .light, 720), (.standard, .light, 720)] {
            let tokens = scheme == .dark ? DeadlinerPalette.dark : DeadlinerPalette.light
            let key = "\(style.rawValue)-\(Int(width))-\(scheme == .dark ? "dark" : "light")"
            try capture(
                TodayContent(tasks: tasks, categories: sampleCategories, habits: habits, now: now,
                             collapsed: .constant([.notStarted]), style: style, calendar: .events(events), focusSeconds: 4800,
                             ideas: ideas, onAllowCalendar: {}, onAddIdea: { _ in }, onOpenIdeas: {},
                             lifiBrief: briefs[key], lifiActions: lifi)
                    .background(tokens.pageBg)
                    .environment(\.palette, tokens).environment(\.colorScheme, scheme),
                size: NSSize(width: width, height: width > 1000 ? 1100 : 2000), scheme: scheme,
                name: "today-\(style.rawValue)-\(Int(width))-\(scheme == .dark ? "dark" : "light")"
            )
        }
        // 左栏很长、往下滚：右栏跟着停在顶部；Lifi 的长回复折叠。
        var many = tasks
        for i in 0..<10 {
            many.append(TaskItem(id: "more-\(i)", title: "进行中的示例 \(i + 1)", note: "", startAt: nil,
                                 dueAt: now.addingTimeInterval(86400 * Double(3 + i)), state: .active, isStarred: false, categoryId: nil,
                                 subtaskDone: 0, subtaskTotal: 0, createdAt: now.addingTimeInterval(-86400), updatedAt: nil))
        }
        let longReply = (1...14).map { "\($0). 示例建议第 \($0) 条" }.joined(separator: "\n")
        for (scroll, name) in [(CGFloat(0), "today-full-long-top"), (900, "today-full-long-scrolled")] {
            try capture(
                TodayContent(tasks: many, categories: sampleCategories, habits: habits, now: now, style: .full,
                             calendar: .events(events), focusSeconds: 4800, ideas: ideas, onAllowCalendar: {}, onAddIdea: { _ in },
                             onOpenIdeas: {}, lifiBrief: TodayLifiBrief(phase: .done, reply: longReply, proposals: 0, date: now),
                             lifiActions: lifi)
                    .background(DeadlinerPalette.light.pageBg)
                    .environment(\.palette, DeadlinerPalette.light).environment(\.colorScheme, .light),
                size: NSSize(width: 1300, height: 900), scheme: .light, name: name, scrollBy: scroll
            )
        }
        // 任务很少、右栏很长：灵感与 Lifi 放到左栏底部。
        try capture(
            TodayContent(tasks: Array(tasks.prefix(2)), categories: sampleCategories, habits: habits, now: now, style: .full,
                         calendar: .events(events), focusSeconds: 4800, ideas: ideas, onAllowCalendar: {}, onAddIdea: { _ in },
                         onOpenIdeas: {}, lifiActions: lifi)
                .background(DeadlinerPalette.light.pageBg)
                .environment(\.palette, DeadlinerPalette.light).environment(\.colorScheme, .light),
            size: NSSize(width: 1300, height: 1100), scheme: .light, name: "today-full-few-tasks"
        )
        // 还没允许读取日历时。
        try capture(
            TodayContent(tasks: tasks, categories: sampleCategories, habits: habits, now: now, style: .standard,
                         calendar: .needsAccess, onAllowCalendar: {})
                .background(DeadlinerPalette.light.pageBg)
                .environment(\.palette, DeadlinerPalette.light).environment(\.colorScheme, .light),
            size: NSSize(width: 1300, height: 760), scheme: .light, name: "today-standard-needs-access"
        )
    }

    /// 展开「尚未开始」让内容超过一屏、出现滚动条时，页面不变窄也不左移（传统样式的滚动条会占宽度）：
    /// 两种状态下顶部的概要一行（横跨整页，页面变窄或移动都会改变它）除最右侧滚动条那一条外逐像素相同。
    /// 下方的卡片有出现时的进度动画，两次截图的动画进度不同，不参与比较。
    func testTodayLayoutDoesNotShiftWhenScrollbarAppears() throws {
        var tasks = sampleTasks
        for i in 0..<16 {
            tasks.append(TaskItem(id: "later-\(i)", title: "尚未开始的示例 \(i + 1)", note: "", startAt: now.addingTimeInterval(86400 * Double(2 + i)),
                                  dueAt: now.addingTimeInterval(86400 * Double(20 + i)), state: .active, isStarred: false, categoryId: nil,
                                  subtaskDone: 0, subtaskTotal: 0, createdAt: now.addingTimeInterval(-86400), updatedAt: nil))
        }
        let size = NSSize(width: 1300, height: 760)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-snapshots", isDirectory: true)
        func render(_ collapsed: Set<TodayPlan.Group>, _ name: String) throws -> NSBitmapImageRep {
            try capture(
                TodayContent(tasks: tasks, categories: sampleCategories, habits: nil, now: now, collapsed: .constant(collapsed))
                    .background(DeadlinerPalette.light.pageBg)
                    .environment(\.palette, DeadlinerPalette.light).environment(\.colorScheme, .light),
                size: size, scheme: .light, name: name
            )
            return try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: directory.appendingPathComponent("\(name).png"))))
        }
        let fits = try render([.notStarted], "today-scroll-fits")
        let overflows = try render([], "today-scroll-overflows")
        print("SCROLLER GUTTER \(ScrollerGutter.width)")
        let scale = fits.pixelsWide / Int(size.width)
        let right = fits.pixelsWide - Int((ScrollerGutter.width + 4).rounded(.up)) * scale
        var differing = 0
        for y in stride(from: 0, to: 100 * scale, by: 2) {
            for x in stride(from: 0, to: right, by: 2) where fits.colorAt(x: x, y: y) != overflows.colorAt(x: x, y: y) {
                differing += 1
            }
        }
        XCTAssertEqual(differing, 0, "滚动条出现后页面内容移动了")
    }

    /// 菜单栏面板（两种风格，Liquid Glass 与旧系统毛玻璃）与菜单栏样式截图（占位数据）。
    func testRenderMenuBarPanelAndLabels() async throws {
        func habit(_ id: String, _ name: String, done: Int, target: Int, quantity: Bool = false) -> HabitItem {
            HabitItem(id: id, name: name, note: "", colorHex: nil, categoryId: nil, doneCount: done, targetCount: target,
                      isCompleted: done >= target, canApplyPrimaryAction: true, actionKind: quantity ? .addQuantity : .checkOff,
                      actionAmount: quantity ? 250 : 1, unit: quantity ? "ml" : nil, goalWindow: .scheduledDay, scheduleKind: .weeklyDays,
                      weekdaysMask: nil, isDue: true, dueReason: "DUE", hintKind: nil, daysUntil: nil)
        }
        let now = self.now
        let focusDays = (0..<7).map { FocusStore.DayPoint(date: HabitDates.string(now.addingTimeInterval(Double($0 - 6) * 86400)), seconds: [1800, 5400, 0, 7200, 3600, 9000, 2400][$0]) }
        let summary = MenuBarSummary.make(
            tasks: sampleTasks, habits: [habit("h1", "示例习惯 A", done: 1, target: 1), habit("h2", "示例习惯 B", done: 500, target: 2000, quantity: true)],
            today: HabitDay(date: "x", completed: 1, total: 2, fraction: 0.5), focusTodaySeconds: 4800, focusDays: focusDays, now: now
        )
        for (scheme, tokens) in [(ColorScheme.light, DeadlinerPalette.light), (ColorScheme.dark, DeadlinerPalette.dark)] {
            let suffix = scheme == .dark ? "dark" : "light"
            for style in PanelStyle.allCases {
                for legacy in [false, true] {
                    let panel = MenuBarPanelContent(summary: summary, style: style, sections: PanelSection.defaults,
                                                    syncStatus: .succeeded(now), now: now)
                        .padding(30)
                        .background(LinearGradient(colors: [.purple, .orange], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .environment(\.palette, tokens).environment(\.colorScheme, scheme).environment(\.forceLegacyGlass, legacy)
                    let size = NSSize(width: 440, height: 860)
                    let name = "menubar-\(style.rawValue)-\(suffix)\(legacy ? "-legacy" : "")"
                    if #available(macOS 26.0, *), !legacy {
                        try await captureGlass(panel, size: size, scheme: scheme, name: name)
                    } else {
                        try capture(panel, size: size, scheme: scheme, name: name)
                    }
                }
            }
            // 自定义数据格、「本周」范围与横向专注图表。
            try capture(
                MenuBarPanelContent(summary: summary, style: .dashboard, sections: PanelSection.defaults, syncStatus: .succeeded(now), now: now,
                                    focusOrientation: .horizontal, stats: [.dueTomorrow, .pendingThisWeek, .activeThisWeek, .focusThisWeek],
                                    upcomingRange: .week)
                    .padding(30)
                    .background(LinearGradient(colors: [.purple, .orange], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .environment(\.palette, tokens).environment(\.colorScheme, scheme).environment(\.forceLegacyGlass, true),
                size: NSSize(width: 440, height: 900), scheme: scheme, name: "menubar-custom-\(suffix)"
            )
            try capture(
                VStack(alignment: .trailing, spacing: 14) {
                    ForEach(StatusItemStyle.allCases) { style in
                        StatusLabelView(summary: summary, style: style, fields: [.today, .overdue, .habits, .focus, .next], now: now)
                            .frame(height: 22)
                    }
                }
                .padding(16)
                .environment(\.palette, tokens).environment(\.colorScheme, scheme),
                size: NSSize(width: 420, height: 180), scheme: scheme, name: "menubar-labels-\(suffix)"
            )
        }
    }

    /// `titled` 为 true 时使用带标题栏的真实窗口，并让 SwiftUI 接管工具栏与标题，截图包含工具栏。
    /// README 用的截图（示例数据）：任务、习惯与菜单栏面板，浅色与深色各一张。
    /// 生成后复制到 `assets/`：`cp …/deadliner-snapshots/readme-*.png assets/`。
    func testRenderReadmeScreenshots() throws {
        func habit(_ id: String, _ name: String, done: Int, target: Int, quantity: Bool = false, completed: Bool = false,
                   category: String? = nil) -> HabitItem {
            HabitItem(id: id, name: name, note: "", colorHex: nil, categoryId: category, doneCount: done, targetCount: target,
                      isCompleted: completed, canApplyPrimaryAction: true, actionKind: quantity ? .addQuantity : .checkOff,
                      actionAmount: quantity ? 250 : 1, unit: quantity ? "ml" : nil, goalWindow: .scheduledDay,
                      scheduleKind: .weeklyDays, weekdaysMask: nil, isDue: true, dueReason: "DUE", hintKind: nil, daysUntil: nil)
        }
        let calendar = Calendar.current
        let monday = calendar.date(from: calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now))!
        let week = (0..<7).map { offset -> HabitDay in
            let date = HabitDates.string(calendar.date(byAdding: .day, value: offset, to: monday)!)
            return HabitDay(date: date, completed: offset % 3, total: 3, fraction: Double(offset % 3) / 3)
        }
        let habits = [habit("1", "示例习惯 A", done: 1, target: 1, completed: true, category: "c2"),
                      habit("2", "示例习惯 B", done: 500, target: 2000, quantity: true),
                      habit("3", "示例习惯 C", done: 0, target: 1, category: "c3")]
        let now = self.now
        let focusDays = (0..<7).map { FocusStore.DayPoint(date: HabitDates.string(now.addingTimeInterval(Double($0 - 6) * 86400)), seconds: [1800, 5400, 0, 7200, 3600, 9000, 2400][$0]) }
        let summary = MenuBarSummary.make(tasks: sampleTasks, habits: Array(habits.prefix(2)),
                                          today: HabitDay(date: "x", completed: 1, total: 2, fraction: 0.5),
                                          focusTodaySeconds: 4800, focusDays: focusDays, now: now, focusWeekSeconds: 21600)

        for (scheme, tokens) in [(ColorScheme.light, DeadlinerPalette.light), (ColorScheme.dark, DeadlinerPalette.dark)] {
            let suffix = scheme == .dark ? "dark" : "light"
            func page<Content: View>(_ title: String, _ subtitle: String, @ViewBuilder _ content: () -> Content) -> some View {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.headline)
                        Text(subtitle).font(.caption).foregroundStyle(tokens.onSurfaceVariant)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 18)
                    content()
                }
                .background(tokens.pageBg)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
                .padding(36)
                .background(LinearGradient(colors: [Color(hex: 0x6D83F2), Color(hex: 0xC084FC)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .environment(\.palette, tokens).environment(\.colorScheme, scheme).environment(\.forceLegacyGlass, true)
            }
            try capture(page("任务", "\(sampleTasks.count) 个任务") {
                TaskListContent(tasks: TaskListStore.sorted(sampleTasks, by: .dueDate), totalCount: sampleTasks.count,
                                categories: sampleCategories, isLoading: false, errorMessage: nil, now: now, layout: .double)
            }, size: NSSize(width: 1180, height: 520), scheme: scheme, name: "readme-tasks-\(suffix)")
            try capture(page("习惯", "今天 1/3") {
                HabitsContent(daily: habits, period: [], upcoming: [], week: week, selectedDate: week[4].date,
                              categories: sampleCategories, isLoading: false, errorMessage: nil, searchText: "")
            }, size: NSSize(width: 1000, height: 640), scheme: scheme, name: "readme-habits-\(suffix)")
            try capture(
                MenuBarPanelContent(summary: summary, style: .dashboard, sections: PanelSection.defaults, syncStatus: .succeeded(now), now: now)
                    .padding(36)
                    .background(LinearGradient(colors: [Color(hex: 0x6D83F2), Color(hex: 0xC084FC)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .environment(\.palette, tokens).environment(\.colorScheme, scheme).environment(\.forceLegacyGlass, true),
                size: NSSize(width: 450, height: 860), scheme: scheme, name: "readme-menubar-\(suffix)"
            )
        }
    }

    /// 超长的 AI 预览不应把截止时间警告推到可滚动区域外。
    func testInvalidDeadlineWarningRemainsVisible() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("qa-preview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let container = MacCoreContainer(databaseURL: directory.appendingPathComponent("db.sqlite"), deviceId: "qa")
        defer { container.close(); try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(container: container)
        let entry = QuickAddState()
        entry.text = "QA"
        let lines = String(repeating: "A long line in the preview\n", count: 40)
        let response = try JSONSerialization.data(withJSONObject: [
            "title": lines, "source": "AI", "note": lines, "dueAt": "2027-02-30 09:00", "ready": true
        ])
        entry.recognize { _, _ in String(decoding: response, as: UTF8.self) }
        for _ in 0..<100 where entry.recognizing { await Task.yield() }
        XCTAssertTrue(entry.canAdd && entry.invalidDeadline)
        for scheme in [ColorScheme.light, .dark] {
            let name = "quick-add-invalid-\(scheme == .dark ? "dark" : "light")"
            let view = QuickAddSheet(lifi: model.lifi, taskCommands: model.taskCommands, habitCommands: model.habitCommands,
                                     openTaskEditor: { _ in }, openHabitEditor: { _ in }, onAdded: { _ in }, onClose: {}, entry: entry)
            try capture(view.deadlinerTheme().environment(\.colorScheme, scheme), size: NSSize(width: 460, height: 380),
                        scheme: scheme, name: name)
            XCTAssertGreaterThan(try redPixels(name), 25, name)
        }
    }

    /// 读下面的正文区域，跳过标题栏、焦点和按钮。警告在浅色和深色底上都要可辨认。
    private func redPixels(_ name: String, rows: ClosedRange<Double> = 0.33...1) throws -> Int {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-snapshots/\(name).png")
        let rep = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: url)))
        var count = 0
        for y in stride(from: Int(Double(rep.pixelsHigh) * rows.lowerBound), to: Int(Double(rep.pixelsHigh) * rows.upperBound), by: 2) {
            for x in stride(from: 16, to: rep.pixelsWide - 16, by: 2) {
                if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                   c.redComponent - max(c.greenComponent, c.blueComponent) > 0.30 { count += 1 }
            }
        }
        return count
    }

    /// 没有把握的句子说明原因，截止早于开始时编辑器里直接说明。主按钮的切换由 `needsReview` 决定，不在图里。
    func testReviewStatesAreVisible() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("qa-review-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let container = MacCoreContainer(databaseURL: directory.appendingPathComponent("db.sqlite"), deviceId: "qa")
        defer { container.close(); try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(container: container)
        let entry = QuickAddState()
        entry.text = localizedExpectation("明晚8点吃饭", "Dinner tonight at 8")
        XCTAssertTrue(entry.needsReview)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .dark ? "dark" : "light"
            try capture(QuickAddSheet(lifi: model.lifi, taskCommands: model.taskCommands, habitCommands: model.habitCommands,
                                      openTaskEditor: { _ in }, openHabitEditor: { _ in }, onAdded: { _ in }, onClose: {}, entry: entry)
                            .deadlinerTheme().environment(\.colorScheme, scheme),
                        size: NSSize(width: 460, height: 380), scheme: scheme, name: "quick-add-review-\(suffix)")
            try capture(TaskEditorSheet(commands: model.taskCommands, categoryCommands: model.categoryCommands,
                                        draft: TaskDraft(title: localizedExpectation("示例任务", "Example task"), startAt: start,
                                                         dueAt: start.addingTimeInterval(-3600))) {}
                            .deadlinerTheme().environment(\.colorScheme, scheme),
                        size: NSSize(width: 520, height: 660), scheme: scheme, name: "editor-invalid-dates-\(suffix)")
            XCTAssertGreaterThan(try redPixels("quick-add-review-\(suffix)"), 25, suffix)
            // 只看「时间」分组，下面的分类胶囊里也有红色。
            XCTAssertGreaterThan(try redPixels("editor-invalid-dates-\(suffix)", rows: 0.35...0.55), 25, suffix)
        }
    }

    @MainActor
    private final class CalendarFixture: CalendarImportSource {
        var hasReadAccess = true
        var revokeWhileReading = false
        var rows: [CalendarBridge.Event] = []
        var requests = 0
        var queries = 0
        func requestAccess() async throws {
            requests += 1
            if !hasReadAccess { throw CalendarBridge.BridgeError.denied }
        }
        func calendars() -> [CalendarBridge.Calendar_] { [.init(id: "qa", title: "QA", source: "Local")] }
        func upcomingEvents(days: Int, excluding: Set<String>, now: Date) -> [CalendarBridge.Event] {
            queries += 1
            if revokeWhileReading { hasReadAccess = false }
            return rows.filter { !excluding.contains($0.calendarId) }
        }
    }

    private func calendarRow(_ id: String, notes: String = "") -> CalendarBridge.Event {
        let start = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 18, hour: id == "all" ? 0 : 23))!
        return .init(id: id, title: id == "all" ? "QA · Two days" : "QA · Overnight",
                     start: start, end: start.addingTimeInterval(id == "all" ? 172800 : 7200), isAllDay: id == "all",
                     notes: notes, calendarId: "qa", calendarTitle: "QA")
    }

    func testCalendarSelectionChecksEveryOccurrenceBeforeFirstWrite() throws {
        let source = CalendarFixture()
        let rows = [calendarRow("all"), calendarRow("overnight")]
        let selected = Set(rows.map(\.id))
        func confirmed(_ excluded: Set<String> = []) throws -> [CalendarBridge.Event]? {
            try CalendarImportSheet.confirmedEvents(rows, selected: selected, days: 30, source: source, excluded: excluded)
        }
        source.rows = rows.reversed()
        XCTAssertEqual(try confirmed(), rows)
        XCTAssertNil(try confirmed(["qa"]))
        source.rows = [rows[0]]
        XCTAssertNil(try confirmed())
        source.rows = [rows[0], calendarRow("overnight", notes: "changed")]
        XCTAssertNil(try confirmed())
        source.rows = rows + [rows[0]]
        XCTAssertNil(try confirmed())
        XCTAssertNil(try CalendarImportSheet.confirmedEvents(rows, selected: [], days: 30, source: source, excluded: []))
    }

    func testCalendarRevocationBeforeOrDuringReadCannotReusePreview() {
        let source = CalendarFixture()
        let rows = [calendarRow("all")]
        source.rows = rows
        source.hasReadAccess = false
        func confirm() throws -> [CalendarBridge.Event]? {
            try CalendarImportSheet.confirmedEvents(rows, selected: ["all"], days: 7, source: source, excluded: [])
        }
        XCTAssertThrowsError(try confirm()) { XCTAssertEqual($0 as? CalendarBridge.BridgeError, .denied) }
        XCTAssertEqual(source.queries, 0)
        source.hasReadAccess = true
        source.revokeWhileReading = true
        XCTAssertThrowsError(try confirm()) { XCTAssertEqual($0 as? CalendarBridge.BridgeError, .denied) }
        XCTAssertEqual(source.queries, 1)
        XCTAssertEqual(source.requests, 0)
    }

    /// Exercise actual sheet layouts without a user calendar, notifications, network or Keychain.
    func testRenderSupplementarySheets() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(container: MacCoreContainer(databaseURL: directory.appendingPathComponent("qa.db"), deviceId: "sheets"))
        defer { model.stop() }
        let category = try XCTUnwrap(model.categoryCommands.list().first)
        let draft = TaskDraft(title: "QA · Review the calendar", note: "Note · 示例备注", startAt: Date().addingTimeInterval(-3600),
                              dueAt: Date().addingTimeInterval(7300), categoryId: category.id, isStarred: true,
                              subtasks: [.init(id: "1", content: "Confirm the start date", isCompleted: true),
                                         .init(id: "2", content: "Check the last day", isCompleted: false)])
        let id = try model.taskCommands.save(draft)
        model.profile.setNickname("QA")
        model.taskList.start()
        for _ in 0..<100 where model.taskList.tasks.isEmpty { try await _Concurrency.Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.taskList.tasks.map(\.id), [id])
        for (scheme, tokens) in [(ColorScheme.light, DeadlinerPalette.light), (ColorScheme.dark, DeadlinerPalette.dark)] {
            func sheet<V: View>(_ view: V, _ w: CGFloat, _ h: CGFloat, _ key: String, titled: Bool = false) throws {
                try capture(view.background(tokens.pageBg).environment(\.palette, tokens).environment(\.colorScheme, scheme),
                            size: NSSize(width: w, height: h), scheme: scheme, name: "sheet-\(key)-\(scheme == .dark ? "dark" : "light")",
                            titled: titled)
            }
            try sheet(TaskDetailSheet(taskId: id, task: model.taskCommands.item, category: { $0 == category.id ? category : nil },
                                      commands: model.taskCommands, onEdit: {}, onShare: {}, onShareAndroid: {}, onClose: {}),
                      480, 600, "task-detail", titled: true)
            try sheet(CategoryBrowserSheet(commands: model.categoryCommands, onClose: {}, openTask: { _ in }, filterTasks: { _ in }),
                      520, 600, "categories", titled: true)
            try sheet(OnboardingView(openSyncSettings: {}, notificationsChanged: {}, finish: {}), 560, 440, "onboarding")
            try sheet(ProfileSheet(store: model.profile, onClose: {}), 380, 300, "profile")
            try sheet(DailyBriefView(model: model), 400, 480, "daily-brief")
            try sheet(LifiAssistantView(store: model.lifi, openSettings: {}), 420, 520, "lifi", titled: true)
            for granted in [true, false] {
                let fixture = CalendarFixture()
                fixture.hasReadAccess = granted
                fixture.rows = [calendarRow("all"), calendarRow("overnight")]
                try sheet(CalendarImportSheet(commands: model.taskCommands, source: fixture, onClose: {}, onImported: { _ in }),
                          520, 600, granted ? "calendar" : "calendar-denied", titled: true)
                XCTAssertEqual(fixture.requests, 1)
                XCTAssertEqual(fixture.queries, granted ? 1 : 0)
            }
        }
        XCTAssertEqual(model.taskList.tasks.map(\.id), [id])
    }

    private func capture<V: View>(_ view: V, size: NSSize, scheme: ColorScheme, name: String, titled: Bool = false,
                                  scrollBy: CGFloat? = nil, scrollIndex: Int = 0) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        let style: NSWindow.StyleMask = titled ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.borderless]
        let window = NSWindow(contentRect: hosting.frame, styleMask: style, backing: .buffered, defer: false)
        if titled {
            hosting.sceneBridgingOptions = .all
            window.toolbarStyle = .unified
        }
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(titled ? 1.2 : 0.5))
        hosting.layoutSubtreeIfNeeded()
        if let scrollBy, let scrollView = Self.scrollViews(in: hosting).dropFirst(scrollIndex).first {
            let clip = scrollView.contentView
            clip.scroll(to: NSPoint(x: 0, y: clip.bounds.origin.y + scrollBy))
            scrollView.reflectScrolledClipView(clip)
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            hosting.layoutSubtreeIfNeeded()
        }
        // 带标题栏时截取整个窗口框架（含工具栏），否则只截内容。
        let target: NSView = titled ? (window.contentView?.superview ?? hosting) : hosting
        let rep = try XCTUnwrap(target.bitmapImageRepForCachingDisplay(in: target.bounds))
        target.cacheDisplay(in: target.bounds, to: rep)
        window.orderOut(nil)
        try saveSnapshot(rep, directory: directory, name: name)
    }

    /// Liquid Glass 由窗口合成器绘制。只读取 TestHost 自己创建的这一个窗口，不读取整个屏幕或其他应用。
    private func captureGlass<V: View>(_ view: V, size: NSSize, scheme: ColorScheme, name: String, titled: Bool = false) async throws {
        guard #available(macOS 26.0, *) else {
            return try capture(view, size: size, scheme: scheme, name: name, titled: titled)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let hosting = NSHostingView(rootView: view)
        let style: NSWindow.StyleMask = titled ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.borderless]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false)
        if titled {
            hosting.sceneBridgingOptions = .all
            window.toolbarStyle = .unified
        }
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = hosting
        // ScreenCaptureKit 要求窗口与显示器有交集。置于桌面后面，不盖住用户窗口或接收点击。
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.ignoresMouseEvents = true
        window.center()
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await _Concurrency.Task.sleep(for: .milliseconds(titled ? 1_200 : 500))
        let list = try await SCShareableContent.currentProcess
        let own = try XCTUnwrap(list.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let filter = SCContentFilter(desktopIndependentWindow: own)
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width * window.backingScaleFactor)
        config.height = Int(window.frame.height * window.backingScaleFactor)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try saveSnapshot(NSBitmapImageRep(cgImage: image), directory: directory, name: name)
    }

    private func saveSnapshot(_ rep: NSBitmapImageRep, directory: URL, name: String) throws {
        if name.hasPrefix("menubar-dashboard-") || name.hasPrefix("menubar-list-") {
            // 系统玻璃在离屏缓存中有时只剩下面几个命令。检查上半部确有内容，而非空 PNG。
            var colors = Set<Int>()
            for y in stride(from: rep.pixelsHigh / 10, to: rep.pixelsHigh / 2, by: 7) {
                for x in stride(from: rep.pixelsWide / 5, to: rep.pixelsWide * 4 / 5, by: 7) {
                    if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.8 {
                        colors.insert(Int(c.redComponent * 255) << 16 | Int(c.greenComponent * 255) << 8 | Int(c.blueComponent * 255))
                    }
                }
            }
            XCTAssertGreaterThan(colors.count, 40, "\(name) 菜单栏主体未被捕获")
        }
        if name.hasPrefix("sheet-") {
            var colors = Set<Int>()
            for y in stride(from: rep.pixelsHigh / 12, to: rep.pixelsHigh, by: 5) {
                for x in stride(from: 0, to: rep.pixelsWide, by: 5) {
                    if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.8 {
                        colors.insert(Int(c.redComponent * 255) << 16 | Int(c.greenComponent * 255) << 8 | Int(c.blueComponent * 255))
                    }
                }
            }
            XCTAssertGreaterThan(colors.count, 20, name)
        }
        let url = directory.appendingPathComponent("\(name).png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        print("SNAPSHOT \(url.path)")
    }

    private var sampleCategories: [String: CategoryItem] {
        [
            "c1": CategoryItem(id: "c1", name: "工作", iconKey: "briefcase", colorHex: "#4A90E2", sortOrder: 0),
            "c2": CategoryItem(id: "c2", name: "学习", iconKey: "book", colorHex: "#7ED321", sortOrder: 1),
            "c3": CategoryItem(id: "c3", name: "生活", iconKey: "home", colorHex: "#F5A623", sortOrder: 2),
        ]
    }

    private var sampleTasks: [TaskItem] {
        func make(_ id: String, _ title: String, note: String = "", due: TimeInterval?, start: TimeInterval? = nil,
                  state: TaskItem.State = .active, starred: Bool = false, category: String? = nil, sub: (Int, Int) = (0, 0)) -> TaskItem {
            TaskItem(id: id, title: title, note: note, startAt: start.map { now.addingTimeInterval($0) },
                     dueAt: due.map { now.addingTimeInterval($0) }, state: state, isStarred: starred, categoryId: category,
                     subtaskDone: sub.0, subtaskTotal: sub.1, createdAt: now.addingTimeInterval(-86400 * 6), updatedAt: nil)
        }
        return [
            make("1", "示例任务 A", note: "示例备注", due: 86400 * 3, starred: true, category: "c1", sub: (1, 3)),
            make("2", "示例任务 B", due: 3600 * 5, category: "c2"),
            make("3", "示例任务 C", note: "这是一段比较长的示例备注，用来检查单行截断是否正常", due: -3600 * 26, category: "c3"),
            make("4", "示例任务 D", due: 86400 * 12, start: 86400 * 2),
            make("5", "示例任务 E：标题很长很长很长很长很长很长很长很长很长", due: 86400 * 1.5, category: "c1", sub: (2, 2)),
            make("6", "示例任务 F", due: nil),
            make("7", "示例任务 G", due: -86400, state: .completed, category: "c2"),
            make("8", "示例任务 H", due: 86400, state: .abandoned),
        ]
    }
}
