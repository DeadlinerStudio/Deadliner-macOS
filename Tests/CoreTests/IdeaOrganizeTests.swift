import SwiftUI
import XCTest
import Shared
@testable import DeadlinerTestHost

/// 灵感的 AI 整理与共用草稿：保存成功前灵感不动，过期的结果不使用。
@MainActor
final class IdeaOrganizeTests: XCTestCase {
    private var directory: URL!
    private var model: AppModel!
    private var store: CaptureStore { model.capture }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("organize-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        model = AppModel(container: MacCoreContainer(databaseURL: directory.appendingPathComponent("db.sqlite"), deviceId: "qa"))
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    /// 可以控制何时返回的 AI 替身，不连网络。
    @MainActor
    private final class FakeAI {
        var requests: [(text: String, kind: String)] = []
        private var waiting: [CheckedContinuation<String, Error>] = []
        func extract(_ text: String, _ kind: String) async throws -> String {
            requests.append((text, kind))
            return try await withCheckedThrowingContinuation { waiting.append($0) }
        }
        func finish(_ result: Result<String, Error>) async {
            await settle { !self.waiting.isEmpty }
            waiting.removeFirst().resume(with: result)
            await settle { false }
        }
        private func settle(_ done: () -> Bool) async {
            for _ in 0..<20 where !done() { await _Concurrency.Task.yield() }
        }
    }

    private func idea(_ text: String) throws -> String { try XCTUnwrap(store.create(text)) }

    private func organizer(_ ids: Set<String>, _ target: IdeaOrganizer.Target = .task) throws -> IdeaOrganizer {
        try XCTUnwrap(IdeaOrganizer(ideas: store.latest(ids), target: target))
    }

    private func notice(_ organizer: IdeaOrganizer) -> String? {
        if case .editing(let notice) = organizer.phase { return notice }
        return nil
    }

    private let task = #"{"title":"交季度报告","dueAt":"2027-04-01T08:00","note":"带附件","ready":true,"source":"AI"}"#

    func testAIFillsTheFormAndTheIdeaLeavesOnlyAfterSaving() async throws {
        let id = try idea("下个月初要交季度报告")
        let ai = FakeAI(), request = try organizer([id])
        request.recognize(in: store, using: ai.extract)
        XCTAssertEqual(request.phase, .recognizing)
        await ai.finish(.success(task))
        XCTAssertEqual(ai.requests.map(\.kind), ["TASK"])
        XCTAssertEqual(ai.requests.map(\.text), ["下个月初要交季度报告"])
        XCTAssertNotNil(notice(request))
        XCTAssertEqual(request.task.title, "交季度报告")
        XCTAssertEqual(request.task.note, "带附件")
        XCTAssertNotNil(request.task.dueAt)
        XCTAssertEqual(store.items.map(\.id), [id])
        XCTAssertTrue(model.container.database.tasks.list().isEmpty)

        _ = try model.taskCommands.save(request.task)
        XCTAssertTrue(store.markConsumed(request.ideas))
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(store.organizedIdeas().map(\.id), [id], "整理过的可以恢复")
    }

    func testHabitGetsRepeatGoalAndReminder() async throws {
        let id = try idea("想每周一三五晚上九点读二十页书")
        let ai = FakeAI(), request = try organizer([id], .habit)
        request.recognize(in: store, using: ai.extract)
        await ai.finish(.success(#"{"kind":"HABIT","title":"读书","weekdaysMask":21,"targetCount":2,"period":"DAILY","reminderTime":"21:00","ready":true,"source":"AI"}"#))
        XCTAssertEqual(ai.requests.map(\.kind), ["HABIT"])
        XCTAssertEqual(request.habit.name, "读书")
        XCTAssertEqual(request.habit.weekdaysMask, 21)
        XCTAssertEqual(request.habit.targetCount, 2)
        XCTAssertEqual(HabitCommands.localTime(request.habit.reminderTime), "21:00")
        XCTAssertNoThrow(try model.habitCommands.save(request.habit))
    }

    /// 几条合在一起发送；没有备注时保留全部原文，一条也不丢。
    func testSeveralIdeasBecomeOneItemWithoutTouchingTheList() async throws {
        let first = try idea("季度报告")
        try await _Concurrency.Task.sleep(nanoseconds: 5_000_000)
        let second = try idea("四月一日早上八点前交")
        let ai = FakeAI(), request = try organizer([first, second])
        request.recognize(in: store, using: ai.extract)
        await ai.finish(.success(#"{"title":"交季度报告","dueAt":"2027-04-01T08:00","ready":true,"source":"AI"}"#))
        XCTAssertEqual(ai.requests.map(\.text), ["季度报告\n四月一日早上八点前交"])
        XCTAssertTrue(request.task.note.contains("季度报告") && request.task.note.contains("四月一日早上八点前交"))
        XCTAssertEqual(store.items.map(\.id), [second, first], "还没保存，不应合并或移走")
        XCTAssertTrue(store.markConsumed(request.ideas))
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(Set(store.organizedIdeas().map(\.id)), [first, second])
    }

    func testResultIsDroppedWhenAnIdeaChangedOrDisappeared() async throws {
        let other = CaptureStore(database: model.container.database, writes: model.container.writes)
        for change in ["edit", "delete", "organize"] {
            let id = try idea("原文 \(change)")
            let ai = FakeAI(), request = try organizer([id])
            request.recognize(in: store, using: ai.extract)
            switch change {
            case "edit": XCTAssertTrue(other.update(id, text: "新内容"))
            case "delete": other.delete([id])
            default: XCTAssertTrue(other.markConsumed(id))
            }
            await ai.finish(.success(task))
            guard case .failed(_, .outdated) = request.phase else { return XCTFail("\(change) 之后仍使用了旧结果") }
            XCTAssertEqual(request.task.title, "原文 \(change)")
            XCTAssertEqual(request.text, change == "edit" ? "新内容" : "", "显示的原文是现在的正文")
            request.organizeDirectly(in: store)
            if change == "edit" {
                XCTAssertEqual(request.task.title, "新内容")
                XCTAssertEqual(request.phase, .editing(notice: nil))
            } else {
                guard case .failed = request.phase else { return XCTFail("已经不在列表里，不能再整理") }
            }
        }

        // 列表先刷新：不等 AI 返回就停下，迟到的结果也不再填进来。
        let id = try idea("等待中")
        let ai = FakeAI(), request = try organizer([id])
        request.recognize(in: store, using: ai.extract)
        request.dropIfOutdated(store)
        XCTAssertEqual(request.phase, .recognizing)
        store.update(id, text: "等待中（改）")
        request.dropIfOutdated(store)
        guard case .failed(_, .outdated) = request.phase else { return XCTFail() }
        await ai.finish(.success(task))
        guard case .failed = request.phase else { return XCTFail() }

        // 重试使用最新的正文。
        request.recognize(in: store, using: ai.extract)
        await ai.finish(.success(task))
        XCTAssertEqual(ai.requests.last?.text, "等待中（改）")
        XCTAssertEqual(request.task.title, "交季度报告")
        XCTAssertTrue(store.markConsumed(request.ideas))
    }

    /// 用户核对时灵感又被别处改了：任务照常保存，改过的灵感留在列表里。
    func testIdeaEditedDuringReviewStaysInTheList() async throws {
        let first = try idea("一"), second = try idea("二")
        let request = try organizer([first, second])
        XCTAssertNil(notice(request))
        store.update(second, text: "二（改）")
        XCTAssertFalse(store.markConsumed(request.ideas))
        XCTAssertEqual(store.items.map(\.text), ["二（改）"])
        XCTAssertNil(IdeaOrganizer(ideas: store.latest([first]), target: .task), "已整理的不能再整理一次")
    }

    func testFailureCancelAndMissingSetupKeepTheIdea() async throws {
        let id = try idea("第一行\n第二行")
        let ai = FakeAI(), request = try organizer([id])
        request.recognize(in: store, using: ai.extract)
        await ai.finish(.failure(LifiAssistantStore.LifiError(message: "setup")))
        XCTAssertEqual(request.phase, .failed("setup", .setup))
        request.recognize(in: store, using: ai.extract)
        await ai.finish(.failure(URLError(.timedOut)))
        XCTAssertEqual(request.phase, .failed(LifiErrorTexts.describe(URLError(.timedOut)), .other))
        // 切换服务会让正在进行的请求以取消结束，要告诉用户原因，不能一直转圈。
        request.recognize(in: store, using: ai.extract)
        await ai.finish(.failure(CancellationError()))
        guard case .failed(let reason, .other) = request.phase else { return XCTFail() }
        XCTAssertEqual(reason, localizedExpectation("AI 服务或对话已更改，没有使用这次的结果。请重试。",
                                                    "The AI service or conversation changed, so this result wasn't used. Please try again."))

        // 改为直接整理：迟到的 AI 结果不覆盖表单。
        request.recognize(in: store, using: ai.extract)
        request.organizeDirectly(in: store)
        await ai.finish(.success(task))
        XCTAssertEqual(request.phase, .editing(notice: nil))
        XCTAssertEqual(request.task.title, "第一行")
        XCTAssertEqual(request.task.note, "第二行")
        XCTAssertEqual(store.items.map(\.id), [id])
    }

    /// AI 没能给出一件明确的事时，按原文填表单并说明，不丢内容也不替用户猜。
    func testUnusableAnswersFallBackToTheOriginalText() async throws {
        let id = try idea("开会\n交报告")
        let ai = FakeAI(), request = try organizer([id])
        var notices: Set<String> = []
        for json in [
            QuickAddAiResult.shared.tasks(proposals: [AiTaskProposal(title: "开会", dueAt: nil, note: nil), AiTaskProposal(title: "交报告", dueAt: nil, note: nil)]).toJson(),
            QuickAddAiResult.shared.tasks(proposals: []).toJson(),
        ] {
            request.recognize(in: store, using: ai.extract)
            await ai.finish(.success(json))
            XCTAssertEqual(request.task.title, "开会")
            XCTAssertEqual(request.task.note, "交报告")
            notices.insert(try XCTUnwrap(notice(request)))
        }
        request.recognize(in: store, using: ai.extract)
        await ai.finish(.success("not json"))
        XCTAssertEqual(request.task.title, "开会")
        XCTAssertTrue(notices.contains(try XCTUnwrap(notice(request))))
        XCTAssertEqual(notices.count, 2)

        // 时间读不出来：名称照用，时间留空并说明。
        request.recognize(in: store, using: ai.extract)
        await ai.finish(.success(#"{"title":"开会","dueAt":"2027-02-30 09:00","ready":false,"source":"AI","message":"截止时间无效，请展开修正"}"#))
        XCTAssertEqual(request.task.title, "开会")
        XCTAssertNil(request.task.dueAt)
        XCTAssertEqual(notice(request), localizedExpectation("AI 给出的截止时间无法识别，请对照原文设置。",
                                                            "The deadline from AI couldn't be read. Compare with the original text and set it."))
        // 单位和特殊日程没有带过来，也要说明。
        let habit = try organizer([id], .habit)
        habit.recognize(in: store, using: ai.extract)
        await ai.finish(.success(#"{"kind":"HABIT","title":"阅读","targetCount":20,"source":"AI","ready":false,"message":"提案包含高级日程或计量单位，请展开确认"}"#))
        XCTAssertEqual(habit.habit.name, "阅读")
        XCTAssertEqual(notice(habit), localizedExpectation("AI 识别到单位、起止日期或特殊的重复方式，但没有填进来，请对照原文补充。",
                                                          "AI found a unit, start or end date, or special repeat that isn't filled in here. Compare with the original text and add it."))
    }

    func testDraftIsKeptUntilItIsSaved() throws {
        store.draft = "  \n "
        XCTAssertFalse(store.saveDraft())
        XCTAssertEqual(store.draft, "  \n ")
        store.draft = "写了一半"
        store.refresh()
        _ = try idea("别处新建的")
        XCTAssertEqual(store.draft, "写了一半")
        XCTAssertTrue(store.saveDraft())
        XCTAssertEqual(store.draft, "")
        XCTAssertTrue(store.items.contains { $0.text == "写了一半" })
        XCTAssertFalse(store.saveDraft(), "连按两次回车只保存一条")
        XCTAssertEqual(store.items.count, 2)
    }

    // MARK: - 截图

    private func capture<V: View>(_ view: V, _ size: NSSize, _ name: String, titled: Bool = false) throws {
        for scheme in [ColorScheme.light, .dark] {
            try Snapshot.capture(view.deadlinerTheme().environment(\.colorScheme, scheme).background(Color(nsColor: .windowBackgroundColor)),
                                 size: size, scheme: scheme, name: "\(name)-\(scheme == .dark ? "dark" : "light")", titled: titled)
        }
    }

    private func sheet(_ request: IdeaOrganizer) -> some View {
        IdeaOrganizeSheet(organizer: request, store: store, taskCommands: model.taskCommands, categoryCommands: model.categoryCommands,
                          habitCommands: model.habitCommands, categories: model.categoryCommands.list(), extract: { _, _ in "" },
                          onSaved: {}, onClose: {})
    }

    func testRenderOrganizeSheet() async throws {
        let text = localizedExpectation("下个月初要把季度报告交上去\n带上打印好的附件，先给小王看一遍", "Hand in the quarterly report early next month\nBring the printed attachments and let Sam read it first")
        let id = try idea(text)
        // 截图的窗口关闭时会取消识别（与关掉弹窗相同），所以每张图用各自的请求。
        func shoot(_ target: IdeaOrganizer.Target, _ name: String, _ change: (IdeaOrganizer, FakeAI) async throws -> Void) async throws {
            let ai = FakeAI(), request = try organizer([id], target)
            request.recognize(in: store, using: ai.extract)
            try await change(request, ai)
            try capture(sheet(request), target == .habit ? NSSize(width: 540, height: 700) : NSSize(width: 520, height: 640), name, titled: true)
        }
        try await shoot(.task, "idea-ai-recognizing") { _, _ in }
        try await shoot(.task, "idea-ai-task") { await $1.finish(.success(self.task)) }
        try await shoot(.task, "idea-ai-setup") {
            await $1.finish(.failure(LifiAssistantStore.LifiError(message: String(localized: "请先在「设置 → Lifi AI」中启用并填写服务地址、模型和 API Key"))))
        }
        try await shoot(.habit, "idea-ai-habit") {
            await $1.finish(.success(#"{"kind":"HABIT","title":"阅读","weekdaysMask":21,"targetCount":20,"reminderTime":"21:00","source":"AI","ready":false,"message":"提案包含高级日程或计量单位，请展开确认"}"#))
        }
        try await shoot(.habit, "idea-ai-outdated") { request, _ in
            store.delete([id])
            request.dropIfOutdated(store)
        }
    }

    func testRenderEntrances() throws {
        let long = localizedExpectation("也许可以开始每周复盘\n周日晚上 20:00\n准备一份固定的模板，把这周完成的、拖延的和下周要做的都列出来", "Maybe start a weekly review\nSundays 20:00\nPrepare a template that lists what got done, what slipped and what comes next week")
        try capture(QuickCaptureView(store: store) {}, NSSize(width: 440, height: 160), "quick-capture-empty")
        store.draft = long
        try capture(QuickCaptureView(store: store) {}, NSSize(width: 440, height: 200), "quick-capture-draft")
        try capture(TodayIdeasCard(ideas: [], now: Date(), text: .constant(long), onAdd: { _ in }).padding(16),
                    NSSize(width: 420, height: 180), "today-idea-draft")
        try capture(TodayIdeasCard(ideas: [], now: Date(), text: .constant(""), onAdd: { _ in }).padding(16),
                    NSSize(width: 420, height: 120), "today-idea-empty")
        let summary = MenuBarSummary()
        try capture(MenuBarPanelContent(summary: summary, style: .list, sections: [.quickAdd], syncStatus: .idle, now: Date())
            .environment(\.forceLegacyGlass, true), NSSize(width: 340, height: 120), "menu-bar-quick-add")
    }
}
