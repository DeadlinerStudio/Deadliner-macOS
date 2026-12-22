import Shared
import SwiftUI
import XCTest
@testable import DeadlinerTestHost

/// 找到标签含有这段文字的按钮并按下。SwiftUI 的无障碍节点没有声明 NSAccessibilityProtocol，只能按选择器读取。
@MainActor
func press(_ text: String, in window: NSWindow) -> Bool {
    func value(_ node: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        return node.responds(to: selector) ? node.perform(selector)?.takeUnretainedValue() : nil
    }
    func search(_ node: NSObject, depth: Int) -> Bool {
        let label = ["accessibilityLabel", "accessibilityTitle"].compactMap { value(node, $0) as? String }.joined(separator: " ")
        if value(node, "accessibilityRole") as? String == "AXButton", label.contains(text) {
            let press = NSSelectorFromString("accessibilityPerformPress")
            typealias Press = @convention(c) (NSObject, Selector) -> Bool
            return node.responds(to: press) && unsafeBitCast(node.method(for: press), to: Press.self)(node, press)
        }
        return depth < 40 && ((value(node, "accessibilityChildren") as? [NSObject]) ?? []).contains { search($0, depth: depth + 1) }
    }
    return search(window, depth: 0)
}

/// 专注页、记录详情和任务、习惯窗口专注区在真实窗口里的行为与截图。
extension FocusHistoryTests {
    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    private func wait(_ seconds: Double = 5, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try await _Concurrency.Task.sleep(for: .milliseconds(20)) }
    }

    func testScrollingToTheEndLoadsEarlierRecordsWithoutBlockingTheMainThread() async throws {
        let task = try makeTask("QA report")
        try seed((0..<6000).map { Row(id: "s\($0)", target: task, title: "QA", daysAgo: $0 / 8, hour: 20 - Double($0 % 8), seconds: 1500) })
        store.refresh()
        let hosting = NSHostingView(rootView: FocusView(store: store).environment(\.focusStore, store).frame(width: 900, height: 700))
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        // 主线程上每 5 毫秒记一次时间，取最长的间隔。
        var last = Date(), longest = 0.0
        let ticker = Timer(timeInterval: 0.005, repeats: true) { _ in
            MainActor.assumeIsolated { longest = max(longest, Date().timeIntervalSince(last)); last = Date() }
        }
        RunLoop.main.add(ticker, forMode: .common)
        defer { ticker.invalidate() }

        // 50 条记录加日期标题约 2800 点高；不滚动就不会继续加载。
        func height() -> CGFloat { scrollView(in: hosting)?.documentView?.frame.height ?? 0 }
        try await wait { height() > 1500 }
        try await _Concurrency.Task.sleep(for: .milliseconds(600))
        let firstPage = height()
        XCTAssertGreaterThan(firstPage, 1500)
        XCTAssertLessThan(firstPage, 6000)
        for _ in 0..<8 {
            let before = height(), scroll = try XCTUnwrap(scrollView(in: hosting))
            scroll.contentView.scroll(to: NSPoint(x: 0, y: before - 700))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await wait { height() > before + 1500 }
            XCTAssertGreaterThan(height(), before + 1500, "滚动到底应该继续加载")
        }
        XCTAssertLessThan(longest, 0.4, "读取和翻页都不能卡住界面")

        // 更正中间的一条后仍然停在原处。
        let scroll = try XCTUnwrap(scrollView(in: hosting))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 5000))
        try await _Concurrency.Task.sleep(for: .milliseconds(300))
        let position = scroll.contentView.bounds.minY, total = height()
        let first = await store.history(limit: 1)
        let message = await delete(try XCTUnwrap(first?.days.first?.sessions.first))
        XCTAssertNil(message)
        try await _Concurrency.Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(scroll.contentView.bounds.minY, position, accuracy: 60)
        // 总高度是估算的，删掉一行后会差一点；缩回第一页时会差两万多。
        XCTAssertEqual(height(), total, accuracy: 500)
    }

    // MARK: - 弹窗

    private func escape(_ window: NSWindow) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                     isARepeat: false, keyCode: 53)!
        if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
    }

    /// 习惯窗口 → 目标历史 → 记录详情叠三层：Esc 每次只关最上面一层，正在调整时长时先取消调整。
    func testNestedSheetsCloseOneAtATimeWithEscape() throws {
        let sample = try seedSample()
        let commands = HabitCommands(database: container.database) {}
        let timer = FocusTimerStore(database: container.database, alarm: FocusAlarmPortCompanion.shared.NONE) {}
        timer.start()
        defer { timer.stop() }
        let editor = HabitEditorSheet(commands: commands, categories: [], draft: try XCTUnwrap(commands.draft(for: sample.habit.id)), onClose: {})
            .environment(\.focusStore, store).environment(\.focusTimer, timer).defaultScrollAnchor(.bottom)
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 540, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: editor)
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        // 平时 SwiftUI 不生成无障碍节点；打开这个标志后才能按名称找到按钮。
        func setAccessible(_ on: Bool) {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: on), with: "AXEnhancedUserInterface")
        }
        setAccessible(true)
        defer { setAccessible(false) }
        func spin(_ seconds: Double = 4, until condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        let all = localizedExpectation("查看全部 21 条记录…", "Show All 21 Records…")
        spin { press(all, in: window) }
        spin { window.attachedSheet != nil }
        let history = try XCTUnwrap(window.attachedSheet, "应打开这个习惯的专注历史")
        spin { press("00:03", in: history) }
        spin { history.attachedSheet != nil }
        let detail = try XCTUnwrap(history.attachedSheet, "应打开记录详情")
        XCTAssertTrue(press(localizedExpectation("调整时长…", "Adjust Duration…"), in: detail))
        spin(1) { false }
        escape(detail)
        spin(1) { false }
        XCTAssertNotNil(history.attachedSheet, "第一次 Esc 只取消调整")
        escape(detail)
        spin { history.attachedSheet == nil }
        XCTAssertNil(history.attachedSheet)
        XCTAssertNotNil(window.attachedSheet)

        // 在详情里删除：确认后只关闭详情，历史留着并更新。
        spin { press("00:03", in: history) }
        spin { history.attachedSheet != nil }
        let again = try XCTUnwrap(history.attachedSheet)
        XCTAssertTrue(press(localizedExpectation("删除记录…", "Delete Record…"), in: again))
        spin { again.attachedSheet != nil }
        let confirmation = try XCTUnwrap(again.attachedSheet, "删除前要先确认")
        XCTAssertEqual(container.database.focusSessions.find(uid: "water")?.isDeleted, false)
        _ = press(localizedExpectation("删除", "Delete"), in: confirmation) // 系统警告框的按钮按下后也返回 false，看下面的结果
        spin { history.attachedSheet == nil }
        XCTAssertNil(history.attachedSheet)
        XCTAssertEqual(container.database.focusSessions.find(uid: "water")?.isDeleted, true)
        XCTAssertNotNil(window.attachedSheet)
        spin(1) { false }
        XCTAssertFalse(press("00:03", in: history), "删掉的记录不再列出")

        escape(history)
        spin { window.attachedSheet == nil }
        XCTAssertNil(window.attachedSheet)
    }

    // MARK: - 截图
    // 截图测试都是同步方法：异步方法占着主线程时，界面里的 `.task` 跑不起来，只能截到加载中的样子。

    /// 等一个异步结果，期间主线程照常处理界面。
    private func load<T>(_ work: @escaping @MainActor () async -> T?) throws -> T {
        var result: T??
        _Concurrency.Task { result = .some(await work()) }
        let deadline = Date().addingTimeInterval(5)
        while result == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return try XCTUnwrap(result ?? nil)
    }

    private struct Sample {
        var task: FocusStore.Target
        var habit: FocusStore.Target
    }

    private func seedSample() throws -> Sample {
        let commands = TaskCommands(database: container.database) {}
        let categories = CategoryCommands(database: container.database) {}.list()
        let day = Calendar.current.startOfDay(for: Date())
        let report = try makeTask("QA draft", category: categories[0].id, start: day.addingTimeInterval(-86400), due: day.addingTimeInterval(5 * 86400))
        let long = try makeTask("QA · Prepare the quarterly planning document for every team 准备每个小组都会用到的季度计划文档", category: categories[1].id)
        let others = try (1...5).map { try makeTask("QA task \($0)", category: $0 < 4 ? categories[0].id : nil) }
        let water = try makeHabit("QA water", category: categories[1].id), reading = try makeHabit("QA reading")
        var rows = [
            Row(id: "report", target: report, title: "QA draft", hour: 0.1, seconds: 3909, span: 4000, kind: "FOCUS_AND_TASK_COMPLETED"),
            Row(id: "water", target: water, title: "QA water", hour: 0.05, seconds: 65, countdown: false, kind: "FOCUS_AND_HABIT_RECORDED", amount: 300),
            Row(target: long, title: "QA", daysAgo: 1, hour: 14, seconds: 5400, kind: "COUNTDOWN_ELAPSED"),
            Row(target: reading, title: "QA reading", daysAgo: 1, hour: 9, countdown: false, kind: "HABIT_BECAME_INACTIVE"),
        ]
        for (index, target) in others.enumerated() {
            rows.append(Row(target: target, title: "QA", daysAgo: 2 + index, hour: 10, seconds: 300 * (5 - index)))
        }
        for index in 0..<60 {
            rows.append(Row(target: index % 3 == 0 ? water : report, title: "QA draft", daysAgo: 3 + index / 2, hour: index % 2 == 0 ? 9 : 12))
        }
        try seed(rows)
        try commands.delete(others[4].id)
        var draft = try XCTUnwrap(commands.draft(for: report.id))
        draft.title = "QA final report"
        try commands.save(draft)
        try commands.toggleComplete(report.id)
        store.refresh()
        return Sample(task: report, habit: water)
    }

    private func save<V: View>(_ view: V, _ name: String, _ width: CGFloat, _ height: CGFloat, titled: Bool = true, settle: TimeInterval = 0.8) throws {
        for (scheme, tokens) in [(ColorScheme.light, DeadlinerPalette.light), (ColorScheme.dark, DeadlinerPalette.dark)] {
            try Snapshot.capture(view.environment(\.focusStore, store).background(tokens.pageBg), size: NSSize(width: width, height: height),
                                 scheme: scheme, name: "\(name)-\(scheme == .dark ? "dark" : "light")", titled: titled, settle: settle)
        }
    }

    func testRenderFocusPage() throws {
        _ = try seedSample()
        XCTAssertEqual(store.recentDays.count, 7)
        XCTAssertEqual(store.recentDays.map { $0.taskSeconds + $0.habitSeconds }, store.recentDays.map(\.seconds))
        XCTAssertEqual(store.recentDays.last?.habitSeconds, 65)
        try save(FocusView(store: store), "focus", 900, 1100)
        try save(FocusView(store: store), "focus-narrow", 480, 900)
        let allocation = try load { await self.store.allocation() }
        try save(FocusAllocationBlock(allocation: allocation, byCategory: true).padding(20), "focus-by-category", 720, 300, titled: false)
        try save(FocusAllocationBlock(allocation: allocation, showsAll: true).padding(20), "focus-all-items", 720, 620, titled: false)
        let empty = FocusStore.Summary(totalSeconds: 0, sessionCount: 0)
        let blank = FocusStore.History(days: [], count: 0, seconds: 0, todaySeconds: 0, hasMore: false)
        func content(_ history: FocusStore.History?, _ error: String?) -> FocusContent {
            FocusContent(today: empty, thisWeek: empty, thisMonth: empty, allTime: empty, allocation: nil, history: history, loadError: error)
        }
        try save(content(blank, nil), "focus-empty", 900, 420, titled: false)
        try save(content(nil, "QA disk error"), "focus-error", 900, 420, titled: false)
    }

    func testRenderTargetHistoryAndDetails() throws {
        let sample = try seedSample()
        try save(FocusHistorySheet(store: store, target: sample.task, title: "QA final report") {}, "focus-target-history", 480, 560)
        let report = try load { await self.store.session("report") }, water = try load { await self.store.session("water") }
        try save(FocusSessionSheet(store: store, session: report) {}, "focus-record-task", 440, 520)
        try save(FocusSessionSheet(store: store, session: water) {}, "focus-record-habit", 440, 520)
        try save(FocusSessionSheet(store: store, session: report, adjusting: true) {}, "focus-record-adjusting", 440, 520)
        let deleted = try load { await self.delete(water) == nil }
        XCTAssertTrue(deleted)
        try save(FocusSessionSheet(store: store, session: water) {}, "focus-record-missing", 440, 520)
    }

    func testRenderFocusSectionsInTaskAndHabitWindows() throws {
        let sample = try seedSample()
        let timer = FocusTimerStore(database: container.database, alarm: FocusAlarmPortCompanion.shared.NONE) {}
        timer.start()
        defer { timer.stop() }
        _ = try load { try? await self.wait { timer.isLoaded && !timer.isBusy } }
        var route: FocusRoute?
        let binding = Binding(get: { route }, set: { route = $0 })
        try save(Form { FocusStartSection(targetId: sample.habit.id, isHabit: true, route: binding) }.formStyle(.grouped).environment(\.focusTimer, timer),
                 "focus-section-habit", 540, 620, titled: false)
        let commands = TaskCommands(database: container.database) {}
        try save(TaskDetailSheet(taskId: sample.task.id, task: commands.item, category: { _ in nil }, commands: commands,
                                 onEdit: {}, onShare: {}, onClose: {}).environment(\.focusTimer, timer).defaultScrollAnchor(.bottom), "task-detail-focus", 480, 600)
        XCTAssertNil(route)
    }
}
