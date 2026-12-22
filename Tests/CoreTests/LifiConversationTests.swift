import SwiftUI
import XCTest
import Shared
@testable import DeadlinerTestHost

@MainActor
final class FakeLifi: LifiClient {
    var listener: IosLifiEventListener?
    var sent: [String] = []
    var submitted: [String] = []
    var closed = false
    var blocked: CheckedContinuation<Void, Error>?
    var delay = false
    func start(listener: IosLifiEventListener) { self.listener = listener }
    func processInput(text: String) async throws {
        sent.append(text)
        if delay { try await withCheckedThrowingContinuation { blocked = $0 } }
    }
    func submitToolResult(toolCallId: String, tool: String, payload: String) async throws { submitted.append(payload) }
    func extract(_ text: String, kind: String) async throws -> String { "" }
    func cancelRun() async throws {}
    func close() { closed = true }
    func event(_ event: CoreEvent) async {
        listener?.onEvent(event: event)
        await _Concurrency.Task.yield()
        await _Concurrency.Task.yield()
    }
    func ask(_ id: String, _ call: ToolCall) async {
        await event(CoreEvent.OnToolRequest(id: id, tool: call, executionMode: nil))
    }
    func finish(tasks: [AiTaskProposal] = [], habits: [AiHabitProposal] = []) async {
        let result = MixedResult(primaryIntent: nil, routedAgents: [], tasks: tasks, habits: habits,
                                 retrievedTasks: [], retrievedHabits: [], newMemories: [], chatResponse: "done",
                                 sessionSummary: nil, userProfile: nil, toolCalls: [])
        await event(CoreEvent.OnFinish(result: result))
    }
}

@MainActor
final class LifiConversationTests: XCTestCase {
    private var directory: URL!
    private var container: MacCoreContainer!
    private var store: LifiAssistantStore!
    private var tasks: TaskCommands!
    private var clients: [FakeLifi] = []
    private var db: DeadlinerDatabase { container.database }
    private var original: [String: Any] = [:]
    private var savedKeys: [String] { [LifiSettings.autoApproveReadKey, LifiSettings.silentAddKey] }
    private var taskCards: [LifiAssistantStore.Proposal] {
        store.messages.flatMap { message -> [LifiAssistantStore.Proposal] in
            if case .tasks(let rows) = message.kind { return rows }
            return []
        }
    }
    private var habitCards: [LifiAssistantStore.HabitProposal] {
        store.messages.flatMap { message -> [LifiAssistantStore.HabitProposal] in
            if case .habits(let rows) = message.kind { return rows }
            return []
        }
    }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        container = MacCoreContainer(databaseURL: directory.appendingPathComponent("qa.db"), deviceId: "ai-synthetic")
        tasks = TaskCommands(database: db, writes: container.writes) {}
        for key in savedKeys {
            original[key] = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.set(false, forKey: key)
        }
        store = LifiAssistantStore(database: db, taskCommands: tasks, habitCommands: HabitCommands(database: db, writes: container.writes) {},
                                   provider: { [unowned self] _ in
            LifiProvider(identity: "fixture") { [unowned self] in
                let client = FakeLifi()
                clients.append(client)
                return client
            }
        }) {}
    }

    override func tearDown() async throws {
        for key in savedKeys { UserDefaults.standard.set(original[key], forKey: key) }
        clients.forEach { $0.blocked?.resume(throwing: CancellationError()); $0.blocked = nil }
        store?.close()
        container?.close()
        try FileManager.default.removeItem(at: directory)
    }

    private func approvalToken() throws -> String {
        try XCTUnwrap(store.messages.compactMap { message -> String? in
            if case .approval(let id, _, _, nil) = message.kind { return id }
            return nil
        }.last)
    }

    private func start() async throws -> FakeLifi {
        store.send("QA")
        await _Concurrency.Task.yield()
        return try XCTUnwrap(clients.last)
    }

    private func update(_ uid: String) -> ToolCall.UpdateDeadline {
        ToolCall.UpdateDeadline(taskId: uid, newDueTime: "2027-01-03 15:00", agent: nil, reason: "move", executionMode: nil)
    }

    private func create(note: String = "QA") -> ToolCall.CreateTask {
        ToolCall.CreateTask(name: "plan", dueTime: "2027-01-03 15:00", note: note, agent: nil, reason: nil, executionMode: nil)
    }

    func testStopExpiresUnansweredApprovalAndRejectsLateWrite() async throws {
        let uid = try tasks.save(TaskDraft(title: "target"))
        let client = try await start()
        await client.ask("late", update(uid))
        let token = try approvalToken()
        store.cancel()
        XCTAssertFalse(store.isRunning)
        store.resolve(token, .once)
        XCTAssertNil(tasks.item(uid)?.dueAt)
        XCTAssertTrue(store.messages.contains { if case .approval(token, _, _, .some) = $0.kind { return true }; return false })
        let before = store.messages
        await client.event(CoreEvent.OnTextStream(chunk: "obsolete"))
        await client.finish()
        XCTAssertEqual(store.messages, before)
    }

    func testFinishOrErrorClearsPendingApproval() async throws {
        let uid = try tasks.save(TaskDraft(title: "target"))
        for error in [true, false] {
            let client = try await start()
            await client.ask("action", update(uid))
            let token = try approvalToken()
            if error { await client.event(CoreEvent.OnError(message: "APPROVAL_EXPIRED")) }
            else { await client.finish() }
            store.resolve(token, .once)
            XCTAssertNil(tasks.item(uid)?.dueAt)
            XCTAssertFalse(store.isRunning)
        }
    }

    func testBusySendKeepsDraftAndResetRejectsDelayedFailure() async throws {
        store.send("first")
        let old = try XCTUnwrap(clients.first)
        old.delay = true
        for _ in 0..<20 where old.blocked == nil { await _Concurrency.Task.yield() }
        XCTAssertNotNil(old.blocked)
        XCTAssertFalse(store.send("must remain unsent"))
        XCTAssertEqual(old.sent, ["first"])
        store.reset()
        let current = try await start()
        old.blocked?.resume(throwing: URLError(.timedOut))
        old.blocked = nil
        for _ in 0..<4 { await _Concurrency.Task.yield() }
        XCTAssertTrue(store.isRunning)
        XCTAssertEqual(current.sent, ["QA"])
        XCTAssertEqual(store.messages.count, 1)
    }

    /// 授权按钮在最小的 Lifi 窗口（420 宽，内容 388）里换行显示，不截断、不撑宽。
    func testReadApprovalButtonsWrapInANarrowWindow() async throws {
        let client = try await start()
        await client.ask("read", ToolCall.ReadTasks(timeRangeDays: 1, status: "OPEN", keywords: [], limit: 20, sort: nil, agent: nil, reason: nil, executionMode: nil))
        XCTAssertTrue(store.isReadApproval(try approvalToken()))
        // 只留按钮这一行：标题一个字、没有说明，高度变化只来自按钮换行。
        let message = LifiAssistantStore.Message(kind: .approval(id: try approvalToken(), title: "示", detail: "", resolved: nil))
        func height(_ width: CGFloat) -> CGFloat {
            NSHostingView(rootView: LifiMessageRow(message: message, store: store).frame(width: width)).fittingSize.height
        }
        // 四个按钮在 388 宽里英文要两行，中文一行就够。
        if AppLanguage.isEnglish {
            XCTAssertGreaterThan(height(388), height(900) + 10)
        } else {
            XCTAssertEqual(height(388), height(900), accuracy: 0.5)
        }
    }

    func testReusedToolIDCannotBeApprovedByAnOlderCard() async throws {
        let uid = try tasks.save(TaskDraft(title: "target"))
        let old = try await start()
        await old.ask("tool", update(uid))
        let first = try approvalToken()
        store.cancel()
        let current = try await start()
        await current.ask("tool", update(uid))
        let second = try approvalToken()
        XCTAssertNotEqual(first, second)
        store.resolve(first, .once)
        XCTAssertNil(tasks.item(uid)?.dueAt)
        store.resolve(second, .once)
        XCTAssertEqual(tasks.item(uid)?.dueAt, LifiDrafts.parseDue("2027-01-03 15:00"))
    }

    func testReadPermissionCannotAuthorizeAWritingTool() async throws {
        let uid = try tasks.save(TaskDraft(title: "target"))
        let client = try await start()
        await client.ask("write", update(uid))
        let token = try approvalToken()
        store.resolve(token, .always)
        XCTAssertFalse(UserDefaults.standard.bool(forKey: LifiSettings.autoApproveReadKey))
        XCTAssertNil(tasks.item(uid)?.dueAt)
        store.resolve(token, .once)
        XCTAssertEqual(tasks.item(uid)?.dueAt, LifiDrafts.parseDue("2027-01-03 15:00"))
    }

    func testApprovalNamesItsTaskAndRejectsChangedDeadline() async throws {
        let uid = try tasks.save(TaskDraft(title: "Which task"))
        let client = try await start()
        await client.ask("modify", update(uid))
        let token = try approvalToken()
        XCTAssertTrue(store.messages.contains { if case .approval(token, _, let detail, nil) = $0.kind { return detail.contains("Which task") }; return false })
        var edited = try XCTUnwrap(tasks.draft(for: uid))
        edited.dueAt = LifiDrafts.parseDue("2027-02-20 17:15")
        try tasks.save(edited)
        store.resolve(token, .once)
        XCTAssertEqual(tasks.item(uid)?.dueAt, edited.dueAt)
    }

    func testResetRotatesSessionPreservesProfileAndBlocksOldEvents() async throws {
        let old = db.memory.activeLifiSessionId()
        db.memory.updateUserProfile(profile: "synthetic")
        let client = try await start()
        store.reset()
        XCTAssertTrue(client.closed)
        XCTAssertNotEqual(old, db.memory.activeLifiSessionId())
        XCTAssertEqual(db.memory.getUserProfile(), "synthetic")
        await client.event(CoreEvent.OnTextStream(chunk: "late"))
        XCTAssertTrue(store.messages.isEmpty)
    }

    func testCreationAppearsBeforeFinishDeduplicatesAndRequiresConfirmation() async throws {
        let client = try await start()
        await client.ask("create", create())
        XCTAssertEqual(taskCards.count, 1)
        XCTAssertTrue(db.tasks.list().isEmpty)
        await client.finish(tasks: [AiTaskProposal(title: "plan", dueAt: "2027-01-03T15:00:00", note: nil)])
        XCTAssertEqual(taskCards.count, 1)
        XCTAssertEqual(taskCards.first?.draft.note, "QA")
        let message = try XCTUnwrap(store.messages.first { if case .tasks = $0.kind { return true }; return false })
        store.addAllTasks(message: message.id)
        store.addAllTasks(message: message.id)
        XCTAssertEqual(db.tasks.list().filter { !$0.isDeleted }.count, 1)
        store.toggleTask(message: message.id, proposal: try XCTUnwrap(taskCards.first?.id))
        XCTAssertTrue(db.tasks.list().filter { !$0.isDeleted }.isEmpty)
    }

    func testSilentCreationSavesOnceEvenWithFinalEchoAndDuplicateEvents() async throws {
        UserDefaults.standard.set(true, forKey: LifiSettings.silentAddKey)
        let client = try await start()
        await client.ask("create", create())
        await client.ask("create", create())
        XCTAssertEqual(db.tasks.list().filter { !$0.isDeleted }.count, 1)
        await client.finish(tasks: [AiTaskProposal(title: "plan", dueAt: "2027-01-03T15:00", note: nil)])
        await client.finish(tasks: [AiTaskProposal(title: "late", dueAt: nil, note: nil)])
        XCTAssertEqual(db.tasks.list().filter { !$0.isDeleted }.map(\.title), ["plan"])
    }

    func testNeverModeCannotReadEvenWhenAutomaticReadingIsEnabled() async throws {
        UserDefaults.standard.set(true, forKey: LifiSettings.autoApproveReadKey)
        let client = try await start()
        let call = ToolCall.ReadHabits(keywords: [], agent: nil, reason: nil, executionMode: .auto_)
        await client.event(CoreEvent.OnToolRequest(id: "blocked", tool: call, executionMode: .never))
        XCTAssertFalse(store.isRunning)
        XCTAssertTrue(client.closed)
        XCTAssertTrue(client.submitted.isEmpty)
        XCTAssertFalse(store.messages.contains { if case .approval = $0.kind { return true }; return false })
    }

    func testExplicitReadPromptOverridesAutomaticReadPermission() async throws {
        UserDefaults.standard.set(true, forKey: LifiSettings.autoApproveReadKey)
        let client = try await start()
        let call = ToolCall.ReadHabits(keywords: [], agent: nil, reason: nil, executionMode: .askuser)
        await client.event(CoreEvent.OnToolRequest(id: "read", tool: call, executionMode: .auto_))
        XCTAssertTrue(client.submitted.isEmpty)
        let approval = try approvalToken()
        XCTAssertFalse(store.isReadApproval(approval))
        store.resolve(approval, .session)
        store.resolve(approval, .always)
        await _Concurrency.Task.yield()
        XCTAssertTrue(client.submitted.isEmpty)
        store.resolve(approval, .once)
        await _Concurrency.Task.yield()
        XCTAssertEqual(client.submitted.count, 1)
    }

    func testProhibitionRevokesPendingWriteEvenOnReplayOfTheSameID() async throws {
        let id = try tasks.save(TaskDraft(title: "pending"))
        let client = try await start()
        await client.ask("deadline", update(id))
        let approval = try approvalToken()
        await client.event(CoreEvent.OnToolRequest(id: "deadline", tool: update(id), executionMode: .never))
        store.resolve(approval, .once)
        XCTAssertNil(tasks.item(id)?.dueAt)
        XCTAssertTrue(client.closed)
        XCTAssertFalse(store.isRunning)
    }

    func testNeverOnToolPreventsSilentCreationAndItsLateSummary() async throws {
        UserDefaults.standard.set(true, forKey: LifiSettings.silentAddKey)
        let client = try await start()
        let call = ToolCall.CreateTask(name: "plan", dueTime: "2027-01-03 15:00", note: "QA",
                                       agent: nil, reason: nil, executionMode: .never)
        await client.event(CoreEvent.OnToolRequest(id: "blocked", tool: call, executionMode: .auto_))
        await client.finish(tasks: [echo("QA"), echo(nil)])
        XCTAssertTrue(client.submitted.isEmpty)
        XCTAssertTrue(client.closed)
        XCTAssertTrue(taskCards.isEmpty)
        XCTAssertTrue(db.tasks.list().isEmpty)
    }

    private func echo(_ note: String?) -> AiTaskProposal {
        AiTaskProposal(title: "plan", dueAt: "2027-01-03T15:00:00", note: note)
    }

    func testDifferentNotesFromTwoToolsSurviveSummaryAndCanBeUndoneSeparately() async throws {
        UserDefaults.standard.set(true, forKey: LifiSettings.silentAddKey)
        let client = try await start()
        await client.ask("one", create(note: "first"))
        await client.ask("one", create(note: "ignore replay"))
        await client.ask("two", create(note: "second"))
        await client.ask("three", create(note: "second"))
        XCTAssertEqual(taskCards.map(\.draft.note), ["first", "second"])
        await client.finish(tasks: [echo("first"), echo("second"), echo(nil), echo("  ")])
        XCTAssertEqual(taskCards.map(\.draft.note), ["first", "second"])
        XCTAssertEqual(Set(taskCards.compactMap(\.addedId)).count, 2)
        XCTAssertEqual(db.tasks.list().filter { !$0.isDeleted }.map(\.note).sorted(), ["first", "second"])
        let first = try XCTUnwrap(store.messages.first { if case .tasks = $0.kind { return true }; return false })
        store.toggleTask(message: first.id, proposal: try XCTUnwrap(taskCards.first?.id))
        XCTAssertEqual(db.tasks.list().filter { !$0.isDeleted }.map(\.note), ["second"])
    }

    func testFinalOnlyDifferentNotesRemainDistinctWithExactDuplicatesRemoved() async throws {
        let client = try await start()
        await client.finish(tasks: [echo("first"), echo("second"), echo("first")])
        XCTAssertEqual(taskCards.map(\.draft.note), ["first", "second"])
        XCTAssertTrue(db.tasks.list().isEmpty)
        let message = try XCTUnwrap(store.messages.first { if case .tasks = $0.kind { return true }; return false })
        store.addAllTasks(message: message.id)
        XCTAssertEqual(db.tasks.list().map(\.note).sorted(), ["first", "second"])
    }

    func testChangedSummaryNoteNeedsReviewWithoutBlockingUnrelatedTasks() async throws {
        UserDefaults.standard.set(true, forKey: LifiSettings.silentAddKey)
        let client = try await start()
        await client.ask("one", create(note: "original"))
        await client.finish(tasks: [echo("revised"), echo(nil), AiTaskProposal(title: "other", dueAt: nil, note: nil)])
        XCTAssertEqual(taskCards.map(\.draft.note), ["original", "revised", ""])
        let revised = try XCTUnwrap(taskCards.first { $0.draft.note == "revised" })
        XCTAssertNil(revised.addedId)
        XCTAssertEqual(db.tasks.list().map(\.title).sorted(), ["other", "plan"])
        XCTAssertEqual(db.tasks.list().first { $0.title == "plan" }?.note, "original")
    }

    func testCreatedHabitRetainsDatesUnitIncrementAndReminder() async throws {
        let client = try await start()
        let schedule = HabitSchedule(kind: .weeklyDays, startOn: "2027-03-14", endOn: "2027-04-15", weekdaysMask: 21, algorithmKey: nil)
        let goal = HabitGoal(window: .week, targetCount: 6)
        let tracking = HabitTracking(mode: .quantity, unit: "km", defaultIncrement: 2)
        let reminder = HabitReminder(localTime: "07:15", isEnabled: true)
        let call = ToolCall.CreateHabit(name: "Run", schedule: schedule, goal: goal, tracking: tracking, reminder: reminder,
                                        compatibilityWarning: nil, agent: nil, reason: nil, executionMode: nil)
        await client.ask("habit", call)
        XCTAssertEqual(habitCards.count, 1)
        await client.finish(habits: [AiHabitProposal(name: "Run", schedule: schedule, goal: goal, tracking: tracking, reminder: reminder)])
        XCTAssertEqual(habitCards.count, 1)
        let draft = try XCTUnwrap(habitCards.first?.draft)
        XCTAssertEqual(HabitDates.string(draft.startOn), "2027-03-14")
        XCTAssertEqual(draft.endOn.map(HabitDates.string), "2027-04-15")
        XCTAssertEqual(draft.trackingMode, .quantity)
        XCTAssertEqual(draft.unit, "km")
        XCTAssertEqual(draft.defaultIncrement, 2)
        XCTAssertEqual(draft.weekdaysMask, 21)
        XCTAssertEqual(HabitCommands.localTime(draft.reminderTime), "07:15")
    }

    func testDeadlineWriteApprovalDoesNotDisclosePrivateNotes() async throws {
        let uid = try tasks.save(TaskDraft(title: "move me", note: "QA-private-note-1219"))
        let client = try await start()
        await client.ask("write", update(uid))
        store.resolve(try approvalToken(), .once)
        for _ in 0..<100 where client.submitted.isEmpty { await _Concurrency.Task.yield() }
        let payload = try XCTUnwrap(client.submitted.first)
        XCTAssertFalse(payload.contains("QA-private-note-1219"))
        XCTAssertTrue(payload.contains(uid))
        XCTAssertEqual(tasks.item(uid)?.note, "QA-private-note-1219")
        XCTAssertEqual(tasks.item(uid)?.dueAt, LifiDrafts.parseDue("2027-01-03 15:00"))
    }

    func testUndoDoesNotRemoveSubsequentlyEditedTask() async throws {
        let client = try await start()
        await client.ask("create", create())
        let message = try XCTUnwrap(store.messages.first { if case .tasks = $0.kind { return true }; return false })
        let card = try XCTUnwrap(taskCards.first?.id)
        store.toggleTask(message: message.id, proposal: card)
        let uid = try XCTUnwrap(taskCards.first?.addedId)
        var draft = try XCTUnwrap(tasks.draft(for: uid))
        draft.note = "user changes"
        try tasks.save(draft)
        store.toggleTask(message: message.id, proposal: card)
        XCTAssertEqual(tasks.item(uid)?.note, "user changes")
        XCTAssertEqual(taskCards.first?.addedId, uid)
    }

    func testSilentUndoDoesNotRemoveCheckedInHabit() async throws {
        UserDefaults.standard.set(true, forKey: LifiSettings.silentAddKey)
        let client = try await start()
        let today = HabitDates.string(Date())
        let schedule = HabitSchedule(kind: .weeklyDays, startOn: today, endOn: nil, weekdaysMask: 127, algorithmKey: nil)
        let goal = HabitGoal(window: .scheduledDay, targetCount: 1)
        let tracking = HabitTracking(mode: .checkOff, unit: nil, defaultIncrement: 1)
        await client.finish(habits: [AiHabitProposal(name: "Read", schedule: schedule, goal: goal, tracking: tracking, reminder: nil)])
        let message = try XCTUnwrap(store.messages.first { if case .habits = $0.kind { return true }; return false })
        let card = try XCTUnwrap(habitCards.first)
        let uid = try XCTUnwrap(card.addedId)
        _ = db.habits.applyPrimaryRecordAction(habitUid: uid, occurredOn: today, occurredAt: CoreClock.now())
        XCTAssertFalse(db.habits.records(habitUid: uid).isEmpty)
        store.toggleHabit(message: message.id, proposal: card.id)
        XCTAssertEqual(db.habits.find(uid: uid)?.isDeleted, false)
        XCTAssertEqual(habitCards.first?.addedId, uid)
        XCTAssertFalse(db.habits.records(habitUid: uid).isEmpty)
    }

    func testSameNameHabitsRemainDistinctByScheduleAndIgnoreExactEchoes() async throws {
        let client = try await start()
        let goal = HabitGoal(window: .scheduledDay, targetCount: 1)
        let tracking = HabitTracking(mode: .checkOff, unit: nil, defaultIncrement: 1)
        var proposals: [AiHabitProposal] = []
        for mask: Int32 in [1, 2] {
            let schedule = HabitSchedule(kind: .weeklyDays, startOn: "2027-01-03", endOn: nil,
                                         weekdaysMask: KotlinInt(int: mask), algorithmKey: nil)
            await client.ask("habit-\(mask)", ToolCall.CreateHabit(name: "Read", schedule: schedule,
                goal: goal, tracking: tracking, reminder: nil, compatibilityWarning: nil, agent: nil, reason: nil, executionMode: nil))
            proposals.append(AiHabitProposal(name: "Read", schedule: schedule, goal: goal, tracking: tracking, reminder: nil))
        }
        await client.finish(habits: proposals)
        XCTAssertEqual(habitCards.map { $0.draft.weekdaysMask }, [1,2])
    }

    func testExplicitEmptyReadWindowDoesNotSendOtherDates() throws {
        let now = Date()
        let secret = "unrelated-private-note"
        _ = try tasks.save(TaskDraft(title: "unrelated", note: secret, dueAt: now.addingTimeInterval(31 * 86400)))
        let request = ToolCall.ReadTasks(timeRangeDays: 1, status: "OPEN", keywords: [], limit: 20,
                                         sort: nil, agent: nil, reason: nil, executionMode: nil)
        let tool = LifiToolExecutor(database: db) {}
        let json = tool.execute(request, now: now).json
        XCTAssertFalse(json.contains(secret))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual((object["tasks"] as? [Any])?.count, 0)
        _ = try tasks.save(TaskDraft(title: "in range", note: "approved", dueAt: now.addingTimeInterval(3600)))
        let second = tool.execute(request, now: now).json
        XCTAssertTrue(second.contains("approved"))
        XCTAssertFalse(second.contains(secret))
    }

    func testReadLimitsStatusAndUnrestrictedDateAreExplicit() throws {
        for index in 0..<51 {
            _ = try tasks.save(TaskDraft(title: "visible-\(index)", dueAt: Date().addingTimeInterval(400 * 86400)))
        }
        let done = try tasks.save(TaskDraft(title: "private completed"))
        try tasks.toggleComplete(done)
        func result(days: KotlinInt?, status: String?, limit: Int32) throws -> [String: Any] {
            let request = ToolCall.ReadTasks(timeRangeDays: days, status: status, keywords: [], limit: limit,
                                             sort: nil, agent: nil, reason: nil, executionMode: nil)
            let json = LifiToolExecutor(database: db) {}.execute(request).json
            return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        }
        let all = try result(days: 0, status: "UNKNOWN", limit: .max)["tasks"] as? [[String: Any]]
        XCTAssertEqual(all?.count, 50)
        XCTAssertFalse(all?.contains { $0["id"] as? String == done } ?? true)
        XCTAssertEqual(try result(days: -1, status: "OPEN", limit: 1)["ok"] as? Bool, false)
        XCTAssertEqual((try result(days: nil, status: "OPEN", limit: 1)["tasks"] as? [Any])?.count, 1)
        XCTAssertEqual((try result(days: 0, status: "DONE", limit: 1)["tasks"] as? [[String: Any]])?.first?["id"] as? String, done)
    }

    /// 天数只限制将来：逾期很久和没有截止时间的也要读到，否则 Lifi 会说没有逾期任务。
    func testReadIncludesOldOverdueAndUndatedTasks() throws {
        let now = Date()
        _ = try tasks.save(TaskDraft(title: "undated"))
        _ = try tasks.save(TaskDraft(title: "tomorrow", dueAt: now.addingTimeInterval(86400)))
        _ = try tasks.save(TaskDraft(title: "overdue", dueAt: now.addingTimeInterval(-60 * 86400)))
        _ = try tasks.save(TaskDraft(title: "later", dueAt: now.addingTimeInterval(20 * 86400)))
        let finished = try tasks.save(TaskDraft(title: "finished", dueAt: now.addingTimeInterval(-60 * 86400)))
        try tasks.toggleComplete(finished)
        func names(_ days: Int32?, _ status: String?, limit: Int32 = 20) throws -> [String] {
            let request = ToolCall.ReadTasks(timeRangeDays: days.map { KotlinInt(int: $0) }, status: status, keywords: [], limit: limit,
                                             sort: nil, agent: nil, reason: nil, executionMode: nil)
            let json = LifiToolExecutor(database: db) {}.execute(request, now: now).json
            let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            return try XCTUnwrap(object["tasks"] as? [[String: Any]]).compactMap { $0["name"] as? String }
        }
        XCTAssertEqual(try names(nil, nil), ["overdue", "tomorrow", "undated"])
        XCTAssertEqual(try names(3, "OPEN"), ["overdue", "tomorrow", "undated"])
        XCTAssertEqual(try names(nil, nil, limit: 2), ["overdue", "tomorrow"], "没有截止时间的不能挤掉快到期的")
        XCTAssertEqual(try names(3, "DONE"), [], "已完成的仍只看前后几天")
        XCTAssertEqual(try names(3, "ALL"), ["overdue", "tomorrow", "undated"])
        XCTAssertEqual(try names(0, "DONE"), ["finished"])
    }

    /// 逾期很久的任务再多，也不能挤掉快到期的；已完成的不算逾期。
    func testReadKeepsUpcomingTasksWhenManyAreOverdue() throws {
        let now = Date()
        for day in 31...55 { _ = try tasks.save(TaskDraft(title: "old\(day)", dueAt: now.addingTimeInterval(Double(-day) * 86400))) }
        _ = try tasks.save(TaskDraft(title: "undated"))
        _ = try tasks.save(TaskDraft(title: "soon", dueAt: now.addingTimeInterval(3600)))
        let finished = try tasks.save(TaskDraft(title: "finished", dueAt: now.addingTimeInterval(-3600)))
        try tasks.toggleComplete(finished)
        func read(_ days: Int32?, _ status: String?) throws -> (names: [String], summary: [String: Int]) {
            let request = ToolCall.ReadTasks(timeRangeDays: days.map { KotlinInt(int: $0) }, status: status, keywords: [], limit: 20,
                                             sort: nil, agent: nil, reason: nil, executionMode: nil)
            let json = LifiToolExecutor(database: db) {}.execute(request, now: now).json
            let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            return (try XCTUnwrap(object["tasks"] as? [[String: Any]]).compactMap { $0["name"] as? String },
                    try XCTUnwrap(object["summary"] as? [String: Int]))
        }
        let open = try read(nil, nil)
        XCTAssertEqual(open.names, (31...49).reversed().map { "old\($0)" } + ["soon"])
        XCTAssertEqual(open.summary, ["count": 20, "overdue": 19, "dueSoon24h": 1])
        let done = try read(3, "DONE")
        XCTAssertEqual(done.names, ["finished"])
        XCTAssertEqual(done.summary, ["count": 1, "overdue": 0, "dueSoon24h": 0])
    }

    /// 用户看到的读取范围必须与实际读取的一致。
    func testReadApprovalDescribesActualRange() {
        func detail(_ days: Int32, _ status: String?) -> String {
            LifiAssistantStore.approvalDetail(ToolCall.ReadTasks(timeRangeDays: KotlinInt(int: days), status: status, keywords: [], limit: 20,
                                                                 sort: nil, agent: nil, reason: nil, executionMode: nil), canRememberRead: false)
        }
        XCTAssertTrue(detail(3, nil).hasPrefix(localizedExpectation("包括今后 3 天内到期、已逾期和没有截止时间的任务。",
                                                                    "Includes overdue tasks, tasks without a deadline, and tasks due in the next 3 days.")))
        XCTAssertTrue(detail(3, "DONE").hasPrefix(localizedExpectation("时间范围为当前时间前后各 3 天。",
                                                                       "The time window extends 3 days before and after the current time.")))
        XCTAssertTrue(detail(3, "ALL").hasPrefix(localizedExpectation("进行中的任务包括今后 3 天内到期、已逾期和没有截止时间的；其他任务只包括前后各 3 天。",
                                                                      "Active tasks: overdue, without a deadline, or due in the next 3 days. Other tasks: only 3 days before and after now.")))
        XCTAssertTrue(detail(0, nil).hasPrefix(localizedExpectation("可能包含任意日期的任务。", "Tasks from any date may be included.")))
    }

    func testSwitchMovesChatToHistoryOnceAndForgetsTheOldContext() async throws {
        let suite = "qa-switch-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("https://old.example.test/v1", forKey: LifiSettings.urlKey)
        defaults.set("original", forKey: LifiSettings.modelKey)
        let old = db.memory.activeLifiSessionId()
        db.memory.saveSession(sessionId: old, payload: "synthetic history")
        db.memory.updateUserProfile(profile: "synthetic profile")
        let first = try await start()
        let form = AIServiceForm(defaults: defaults)
        form.url = "https://new.example.test/v1"
        form.key = "synthetic"
        XCTAssertTrue(form.save { _, _ in true })
        XCTAssertTrue(store.applyPendingProviderChange(defaults: defaults))
        let new = db.memory.activeLifiSessionId()
        XCTAssertNotEqual(old, new)
        XCTAssertTrue(first.closed)
        XCTAssertTrue(store.messages.isEmpty)
        XCTAssertEqual(db.memory.getUserProfile(), "synthetic profile")
        // 发给旧服务的上下文不留着，旧对话只在历史里查看。
        XCTAssertEqual(db.memory.readSession(sessionId: old), "")
        XCTAssertEqual(store.history.map(\.title), ["QA"])
        XCTAssertFalse(store.applyPendingProviderChange(defaults: defaults))
        XCTAssertEqual(db.memory.activeLifiSessionId(), new)
    }

    func testMalformedTimeCannotBeSilentlySavedAsNoDeadline() async throws {
        UserDefaults.standard.set(true, forKey: LifiSettings.silentAddKey)
        let client = try await start()
        await client.finish(tasks: [AiTaskProposal(title: "invalid date", dueAt: "2027-02-30 09:00", note: nil)])
        XCTAssertTrue(db.tasks.list().isEmpty)
        XCTAssertTrue(taskCards.isEmpty)
    }
}
