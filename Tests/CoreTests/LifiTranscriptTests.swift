import XCTest
import SwiftUI
import Shared
@testable import DeadlinerTestHost

/// 对话窗口、历史和设置的界面，以及跟随滚动。
@MainActor
final class LifiTranscriptTests: XCTestCase {
    private var directory: URL!
    private var container: MacCoreContainer!
    private var store: LifiAssistantStore!
    private var client: FakeLifi!
    private var original: [String: Any] = [:]

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-snapshots"), withIntermediateDirectories: true)
        container = MacCoreContainer(databaseURL: directory.appendingPathComponent("qa.db"), deviceId: "lifi-view")
        for key in [LifiSettings.silentAddKey, LifiSettings.hideThinkingKey, LifiSettings.autoApproveReadKey] {
            original[key] = UserDefaults.standard.object(forKey: key) ?? NSNull()
            UserDefaults.standard.set(false, forKey: key)
        }
        store = open()
    }

    override func tearDown() async throws {
        for (key, value) in original { UserDefaults.standard.set(value is NSNull ? nil : value, forKey: key) }
        store?.close()
        container?.close()
        try FileManager.default.removeItem(at: directory)
    }

    private func open() -> LifiAssistantStore {
        LifiAssistantStore(database: container.database, taskCommands: TaskCommands(database: container.database, writes: container.writes) {},
                           habitCommands: HabitCommands(database: container.database, writes: container.writes) {},
                           provider: { [unowned self] _ in
            LifiProvider(identity: "fixture") { [unowned self] in
                client = FakeLifi()
                return client
            }
        }) {}
    }

    private func send(_ text: String) async {
        XCTAssertTrue(store.send(text))
        await _Concurrency.Task.yield()
    }

    private func reply(_ text: String) async { await client.event(CoreEvent.OnTextStream(chunk: text)) }

    // MARK: - 跟随

    func testFollowStopsWhenTheUserScrollsUpAndResumesAtTheBottom() {
        let follow = ScrollFollow()
        func at(_ offset: CGFloat, _ content: CGFloat, _ viewport: CGFloat = 400) -> Bool {
            follow.update(.init(offset: offset, content: content, viewport: viewport))
        }
        XCTAssertTrue(at(0, 1000), "打开时到最新")
        XCTAssertFalse(at(600, 1000))
        XCTAssertTrue(at(600, 1040), "回答变长")
        XCTAssertFalse(at(640, 1040))
        XCTAssertFalse(at(630, 1040), "往上滚一点也算在翻看")
        XCTAssertFalse(follow.isFollowing)
        XCTAssertFalse(at(630, 1200), "翻看时不拉回")
        XCTAssertFalse(at(630, 1200, 300), "改窗口大小不算滚动")
        XCTAssertFalse(at(880, 1200, 300), "离底部不远就恢复跟随")
        XCTAssertTrue(follow.isFollowing)
        XCTAssertTrue(at(880, 1300, 300))
        XCTAssertFalse(at(500, 1300, 300))
        follow.resume()
        XCTAssertTrue(at(500, 1320, 300))
        // 内容变短（过程提示消失、开始新对话）时系统会自己往上收，不是用户在翻看。
        XCTAssertFalse(at(900, 1200, 300))
        XCTAssertFalse(at(0, 200, 300))
        XCTAssertTrue(follow.isFollowing)
    }

    /// 真实窗口里的滚动：回答变长时跟到底部，往上翻后停住。
    func testWindowFollowsAGrowingReply() async throws {
        await send("hello")
        await reply(String(repeating: "line of the reply\n\n", count: 80))
        let hosting = NSHostingView(rootView: LifiAssistantView(store: store, openSettings: {}).environment(\.palette, .light).environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 480, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = hosting
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func settle() async throws {
            for _ in 0..<4 {
                hosting.layoutSubtreeIfNeeded()
                try await _Concurrency.Task.sleep(for: .milliseconds(80))
            }
        }
        func scrollView(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, (scroll.documentView?.frame.height ?? 0) > 700 { return scroll }
            return view.subviews.lazy.compactMap(scrollView).first
        }
        try await settle()
        let scroll = try XCTUnwrap(scrollView(hosting))
        func distance() -> CGFloat { (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.maxY }
        XCTAssertLessThanOrEqual(abs(distance()), 1, "打开时在最新")
        await reply(String(repeating: "more of the reply\n\n", count: 30))
        try await settle()
        XCTAssertLessThanOrEqual(abs(distance()), 1, "跟到最新")

        scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY - 300))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await settle()
        let top = scroll.contentView.bounds.minY
        await reply(String(repeating: "even more\n\n", count: 30))
        try await settle()
        XCTAssertEqual(scroll.contentView.bounds.minY, top, accuracy: 1, "翻看旧内容时不拉回")
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            .write(to: FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-snapshots/lifi-scrolled-light.png"))

        store.cancel()
        await send("next question")
        try await settle()
        XCTAssertLessThanOrEqual(abs(distance()), 1, "发出新的一句后回到最新")
    }

    /// 上次没发出去的文字还在，打开窗口后直接打字要接在后面，而不是整段替换。
    func testUnsentTextIsNotSelectedWhenTheWindowOpens() async throws {
        store.draft = "没发出去的一段话"
        let window = NSWindow.offscreen(LifiAssistantView(store: store, openSettings: {}).deadlinerTheme(), size: NSSize(width: 480, height: 640))
        defer { window.closeOffscreen() }
        try await _Concurrency.Task.sleep(for: .milliseconds(400))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 8, length: 0))
        editor.insertText("。", replacementRange: editor.selectedRange())
        XCTAssertEqual(store.draft, "没发出去的一段话。")
        // 用户自己全选的不能被后来的回答取消。
        editor.selectAll(nil)
        await send("hello")
        await reply("hi")
        try await _Concurrency.Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 9))
    }

    func testCardListsEverythingThatWillBeSaved() {
        let calendar = Calendar.current
        let start = calendar.date(from: DateComponents(year: 2031, month: 3, day: 4, hour: 9, minute: 5))!
        let text = LifiMessageRow.taskSummary(TaskDraft(title: "t", startAt: start, dueAt: start.addingTimeInterval(86_400)))
        XCTAssertEqual(text.split(separator: "\n").count, 2)
        XCTAssertTrue(text.hasPrefix(localizedExpectation("开始：", "Starts: ")))
        XCTAssertTrue(text.contains("2031"), "不是今年的要写出年份")
        let year = String(calendar.component(.year, from: Date()))
        XCTAssertFalse(LifiMessageRow.taskSummary(TaskDraft(title: "t", dueAt: Date())).contains(year))
        XCTAssertEqual(LifiMessageRow.taskSummary(TaskDraft(title: "t")), localizedExpectation("未设置截止时间", "No deadline"))
        var habit = HabitDraft(name: "water")
        habit.trackingMode = .quantity
        habit.unit = "ml"
        habit.targetCount = 2000
        XCTAssertFalse(LifiAssistantView.habitSummary(habit).contains("250"))
        habit.defaultIncrement = 250
        XCTAssertTrue(LifiAssistantView.habitSummary(habit).contains("250 ml"))
    }

    // MARK: - 截图

    private func shoot<V: View>(_ name: String, _ size: NSSize, titled: Bool = false, _ view: () -> V) throws {
        for (scheme, key, palette) in [(ColorScheme.light, "light", DeadlinerPalette.light), (.dark, "dark", .dark)] {
            _ = try Snapshot.capture(view().background(palette.pageBg), size: size, scheme: scheme, name: "\(name)-\(key)", titled: titled, settle: 0.8)
        }
    }

    private func fill() async {
        let note = localizedExpectation("带上上周的会议纪要和报价单，先核对数量再确认交付日期。对方的联系人换了，电话在邮件里；如果当天来不及，就改到第二天上午，并提前告诉大家。会议室已经订好，需要投影。",
                                        "Bring last week's minutes and the quote. Check the quantities before confirming the delivery date. The contact changed; the number is in the email. If time runs out, move it to the next morning and tell everyone early. The room is booked and needs a projector.")
        await send(localizedExpectation("明天下午 3 点和产品开评审会，再帮我建一个喝水的习惯", "Review meeting with Product tomorrow at 3 PM, and set up a water habit"))
        await client.ask("one", ToolCall.CreateTask(name: localizedExpectation("产品评审会", "Product review meeting"), dueTime: "2027-01-03 15:00", note: note,
                                                    agent: nil, reason: nil, executionMode: nil))
        await client.finish(habits: [AiHabitProposal(name: localizedExpectation("喝水", "Drink water"),
                                                     schedule: HabitSchedule(kind: .weeklyDays, startOn: HabitDates.string(Date()), endOn: nil, weekdaysMask: 127, algorithmKey: nil),
                                                     goal: HabitGoal(window: .scheduledDay, targetCount: 2000),
                                                     tracking: HabitTracking(mode: .quantity, unit: "ml", defaultIncrement: 250), reminder: nil)])
    }

    func testRenderChatWithCardsFailureAndRetry() async throws {
        await fill()
        await send(localizedExpectation("把周五的截止时间都往后推一天", "Push all of Friday's deadlines back one day"))
        await client.event(CoreEvent.OnError(message: "HTTP_401"))
        XCTAssertNotNil(store.retryMessageId)
        store.draft = localizedExpectation("还没发出去的文字", "Something not sent yet")
        try shoot("lifi-chat", NSSize(width: 480, height: 640), titled: true) { LifiAssistantView(store: store, openSettings: {}) }
        try shoot("lifi-chat-narrow", NSSize(width: 420, height: 480), titled: true) { LifiAssistantView(store: store, openSettings: {}) }
    }

    func testRenderStoppedChatWithKeptWritesAndRetrying() async throws {
        await send(localizedExpectation("安排明天的评审会", "Plan tomorrow's review"))
        await reply(localizedExpectation("我先列一条任务，确认后就会添加。", "Here is one task. It is added once you confirm it."))
        await client.ask("one", ToolCall.CreateTask(name: localizedExpectation("产品评审会", "Product review meeting"), dueTime: "2027-01-03 15:00", note: "",
                                                    agent: nil, reason: nil, executionMode: nil))
        for message in store.messages { store.addAllTasks(message: message.id) }
        store.cancel()
        XCTAssertTrue(store.retryKeepsWrites)
        try shoot("lifi-stopped", NSSize(width: 420, height: 480), titled: true) { LifiAssistantView(store: store, openSettings: {}) }
        store.retry()
        await _Concurrency.Task.yield()
        await client.event(CoreEvent.OnThinking(agentName: "Lifi", phase: "retrying", message: nil))
        try shoot("lifi-retrying", NSSize(width: 420, height: 480), titled: true) { LifiAssistantView(store: store, openSettings: {}) }
    }

    func testRenderHistoryAndSettings() async throws {
        try shoot("lifi-history-empty", NSSize(width: 320, height: 110)) {
            LifiHistoryList(history: store.history, open: { _ in }, delete: { _ in }, clear: {})
        }
        for index in 0..<12 {
            await send(index == 10 ? localizedExpectation("把这周要交付的任务按重要程度和截止时间排一下优先级，再告诉我先做哪一件", "Rank everything due this week by importance and deadline, then tell me which one to start with")
                                   : localizedExpectation("第 \(index + 1) 段对话", "Conversation number \(index + 1)"))
            await client.finish()
            store.reset()
        }
        await fill()
        store.reset()
        try shoot("lifi-history", NSSize(width: 320, height: 470)) {
            LifiHistoryList(history: store.history, open: { _ in }, delete: { _ in }, clear: {})
        }
        let saved = try XCTUnwrap(store.history.first)
        try shoot("lifi-history-detail", NSSize(width: 480, height: 640)) { LifiHistoryDetail(conversation: saved, delete: {}, close: {}) }
        try shoot("lifi-settings", NSSize(width: 620, height: 1250)) {
            Form { LifiSettingsSection(database: container.database, store: store) }.formStyle(.grouped)
        }
    }

    func testRenderTodayCardAfterStopAndFailure() throws {
        let actions = TodayLifiCard.Actions(canStart: true, plan: {}, stop: {}, resolve: { _, _ in }, openLifi: {})
        try shoot("today-lifi-states", NSSize(width: 340, height: 330)) {
            VStack(spacing: 12) {
                TodayLifiCard(brief: TodayLifiBrief(phase: .failed(LifiErrorTexts.describe(code: "AI_REQUEST_FAILED")), reply: "", proposals: 0, date: Date()), actions: actions)
                TodayLifiCard(brief: TodayLifiBrief(phase: .done, reply: "", proposals: 0, stopped: true, date: Date()), actions: actions)
            }
            .padding(12)
        }
    }
}
