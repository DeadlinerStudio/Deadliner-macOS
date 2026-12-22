import XCTest
import Shared
@testable import DeadlinerTestHost

/// 对话保存、历史和重新处理。用替身代替 AI 服务，数据库在临时目录。
@MainActor
final class LifiHistoryTests: XCTestCase {
    private var directory: URL!
    private var container: MacCoreContainer!
    private var tasks: TaskCommands!
    private var store: LifiAssistantStore!
    private var clients: [FakeLifi] = []
    private var configured = true
    private var original: [String: Any] = [:]
    private var db: DeadlinerDatabase { container.database }
    private var client: FakeLifi { clients.last! }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        container = MacCoreContainer(databaseURL: directory.appendingPathComponent("qa.db"), deviceId: "lifi-history")
        tasks = TaskCommands(database: db, writes: container.writes) {}
        for key in [LifiSettings.autoApproveReadKey, LifiSettings.silentAddKey, LifiSettings.hideThinkingKey] {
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
        LifiAssistantStore(database: db, taskCommands: tasks, habitCommands: HabitCommands(database: db, writes: container.writes) {},
                           provider: { [unowned self] _ in
            guard configured else { throw LifiAssistantStore.LifiError(message: "not configured") }
            return LifiProvider(identity: "fixture") { [unowned self] in
                let client = FakeLifi()
                clients.append(client)
                return client
            }
        }) {}
    }

    /// 退出应用再打开。
    private func relaunch() {
        store.close()
        store = open()
    }

    private func send(_ text: String) async {
        XCTAssertTrue(store.send(text))
        await _Concurrency.Task.yield()
    }

    private func chat(_ text: String) async {
        await send(text)
        await client.finish()
    }

    private func fail(_ code: String = "HTTP_500") async {
        await client.event(CoreEvent.OnError(message: code))
    }

    private func create(_ title: String, note: String = "") -> ToolCall.CreateTask {
        ToolCall.CreateTask(name: title, dueTime: "2027-01-03 15:00", note: note, agent: nil, reason: nil, executionMode: nil)
    }

    private var taskCards: [LifiAssistantStore.Proposal] {
        store.messages.flatMap { message -> [LifiAssistantStore.Proposal] in
            if case .tasks(let rows) = message.kind { return rows }
            return []
        }
    }

    private func toggle(_ proposal: LifiAssistantStore.Proposal) throws {
        let message = try XCTUnwrap(store.messages.first {
            if case .tasks(let rows) = $0.kind { return rows.contains { $0.id == proposal.id } }
            return false
        })
        store.toggleTask(message: message.id, proposal: proposal.id)
    }

    // MARK: - 保存与恢复

    func testRelaunchKeepsTheChatButNothingInItCanStillRun() async throws {
        let target = try tasks.save(TaskDraft(title: "target"))
        await send("plan")
        await client.event(CoreEvent.OnTextStream(chunk: "hello"))
        await client.ask("one", create("kept"))
        await client.ask("two", create("unsaved"))
        try toggle(taskCards[0])
        await client.ask("three", ToolCall.UpdateDeadline(taskId: target, newDueTime: "2027-01-03 15:00", agent: nil, reason: nil, executionMode: nil))
        store.draft = "half a sentence"
        let session = db.memory.activeLifiSessionId()
        let ids = store.messages.map(\.id)
        relaunch()

        XCTAssertFalse(store.isRunning)
        XCTAssertEqual(Array(store.messages.map(\.id).prefix(ids.count)), ids)
        XCTAssertEqual(store.messages.last?.kind, .stopped)
        XCTAssertEqual(store.draft, "half a sentence")
        XCTAssertEqual(db.memory.activeLifiSessionId(), session, "没有换过服务时接着同一个会话聊")
        let approval = try XCTUnwrap(store.messages.compactMap { message -> (String, String?)? in
            if case .approval(let id, _, _, let resolved) = message.kind { return (id, resolved) }
            return nil
        }.first)
        XCTAssertEqual(approval.1, localizedExpectation("已失效", "Expired"))
        store.resolve(approval.0, .once)
        XCTAssertNil(tasks.item(target)?.dueAt)
        XCTAssertEqual(taskCards.map { $0.addedId != nil }, [true, false])
        XCTAssertTrue(taskCards.allSatisfy(\.isClosed))
        for card in taskCards { try toggle(card) }
        for message in store.messages { store.addAllTasks(message: message.id) }
        XCTAssertEqual(Set(db.tasks.list().map(\.title)), ["target", "kept"], "恢复的卡片不能再添加或撤回")

        await send("next")
        XCTAssertEqual(client.sent, ["next"])
    }

    func testStreamedReplyIsSavedOnceASecondAndSurvivesACrash() async throws {
        await send("plan")
        for _ in 0..<20 { await client.event(CoreEvent.OnTextStream(chunk: "a")) }
        XCTAssertNil(db.memory.readSession(sessionId: LifiConversation.currentKey), "不能每个字都写库")
        try await _Concurrency.Task.sleep(for: .milliseconds(1300))
        XCTAssertNotNil(db.memory.readSession(sessionId: LifiConversation.currentKey))
        // 应用意外退出：没有机会关闭对话。
        let reopened = open()
        XCTAssertEqual(reopened.messages.map(\.kind), [.user("plan"), .assistant(String(repeating: "a", count: 20)), .stopped])
        XCTAssertFalse(reopened.isRunning)
        XCTAssertEqual(reopened.retryMessageId, reopened.messages.last?.id)
        XCTAssertTrue(store.isRunning)
    }

    func testNewChatKeepsTheLastFortyAndTheyCanBeDeleted() async throws {
        for index in 0...LifiConversation.historyLimit {
            await chat("chat \(index)\nsecond line")
            store.reset()
        }
        XCTAssertTrue(store.messages.isEmpty)
        XCTAssertEqual(store.history.count, LifiConversation.historyLimit)
        XCTAssertEqual(store.history.first?.title, "chat 40")
        XCTAssertEqual(store.history.last?.title, "chat 1")
        store.reset()
        XCTAssertEqual(store.history.count, LifiConversation.historyLimit, "空的对话不进历史")

        store.deleteHistory(try XCTUnwrap(store.history.first?.id))
        store.draft = "draft"
        relaunch()
        XCTAssertEqual(store.history.first?.title, "chat 39")
        XCTAssertEqual(store.history.count, 39)

        await chat("current")
        store.clearHistory()
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertFalse(store.messages.isEmpty)
        store.reset()
        await chat("latest")
        store.clearAll()
        relaunch()
        XCTAssertTrue(store.history.isEmpty && store.messages.isEmpty && store.draft.isEmpty)
        for key in [LifiConversation.currentKey, LifiConversation.historyKey] {
            let saved = db.memory.readSession(sessionId: key) ?? ""
            XCTAssertFalse(saved.contains("latest") || saved.contains("current") || saved.contains("chat"))
        }
    }

    /// 更换服务后旧对话只能看：它的内容和 Core 存着的上下文都不能再发出去。
    func testOldChatIsNeverSentAfterTheProviderChanged() async throws {
        let old = db.memory.activeLifiSessionId()
        await send("private words")
        db.memory.saveSession(sessionId: "runtime_v2_" + old, payload: "private words")
        await fail()
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: LifiSettings.rotationPendingKey)
        defer { defaults.removeObject(forKey: LifiSettings.rotationPendingKey) }
        store.retry()
        await _Concurrency.Task.yield()
        XCTAssertEqual(clients.flatMap(\.sent), ["private words"], "重试不能把旧对话发给新服务")
        XCTAssertTrue(store.messages.isEmpty)
        XCTAssertEqual(store.history.map(\.title), ["private words"])
        XCTAssertNotEqual(db.memory.activeLifiSessionId(), old)
        XCTAssertEqual(db.memory.readSession(sessionId: "runtime_v2_" + old), "")
        XCTAssertFalse(defaults.bool(forKey: LifiSettings.rotationPendingKey))
    }

    /// 应用在换会话和保存之间退出时，保存的对话属于旧会话。
    func testChatFromAnotherSessionOpensAsHistory() async throws {
        await chat("before")
        store.close()
        _ = db.memory.startNewLifiSession()
        store = open()
        XCTAssertTrue(store.messages.isEmpty)
        XCTAssertEqual(store.history.map(\.title), ["before"])
        relaunch()
        XCTAssertEqual(store.history.count, 1)
    }

    /// 更新到会保存对话的版本前，模型还记得以前的内容，但窗口里看不到。
    func testContextWithoutAVisibleChatIsNotContinued() {
        store.close()
        let old = db.memory.activeLifiSessionId()
        db.memory.saveSession(sessionId: old, payload: "earlier context")
        store = open()
        XCTAssertNotEqual(db.memory.activeLifiSessionId(), old)
        XCTAssertEqual(db.memory.readSession(sessionId: old), "")
    }

    func testDamagedStorageIsSkippedAndDoesNotBlockTheChat() async throws {
        await chat("first")
        store.reset()
        await chat("second")
        store.close()
        // 一条看不懂的消息只丢掉它自己。
        let saved = try XCTUnwrap(db.memory.readSession(sessionId: LifiConversation.historyKey))
        XCTAssertTrue(saved.contains(#""assistant""#))
        db.memory.saveSession(sessionId: LifiConversation.historyKey, payload: saved.replacingOccurrences(of: #""assistant""#, with: #""future""#))
        store = open()
        XCTAssertEqual(store.history.first?.messages.map(\.kind), [.user("first")])
        XCTAssertEqual(store.messages.count, 2)

        for broken in ["", "{", "[]", "null", #"{"sessionId":1}"#, #"[1,{"id":"x"}]"#] {
            store.close()
            db.memory.saveSession(sessionId: LifiConversation.currentKey, payload: broken)
            db.memory.saveSession(sessionId: LifiConversation.historyKey, payload: broken)
            store = open()
            XCTAssertTrue(store.messages.isEmpty && store.history.isEmpty, broken)
            await chat("again")
            relaunch()
            XCTAssertEqual(store.messages.first?.kind, .user("again"), broken)
        }
    }

    func testSavedChatHasASizeLimit() {
        typealias Message = LifiAssistantStore.Message
        let long = String(repeating: "长", count: 50_000)
        let text = LifiConversation.sealed([Message(kind: .user("q")), Message(kind: .assistant(long))])
        XCTAssertEqual(text.last?.kind, .assistant(String(repeating: "长", count: LifiConversation.textLimit) + "…"))
        let many = (0..<1000).map { Message(kind: $0 % 2 == 0 ? .user("\($0)") : .assistant("a")) }
        XCTAssertEqual(LifiConversation.sealed(many).map(\.id), many.suffix(LifiConversation.messageLimit).map(\.id))
        let heavy = (0..<100).map { _ in Message(kind: .user(String(repeating: "a", count: 10_000))) }
        XCTAssertEqual(LifiConversation.sealed(heavy).map(\.id), heavy.suffix(30).map(\.id))
        XCTAssertTrue(LifiConversation.sealed([Message(kind: .error("not configured"))]).isEmpty)
    }

    /// 对话只留在这台 Mac：不写变更日志（同步的来源），也不进备份文件。
    func testChatStaysOutOfSyncAndBackups() async throws {
        let marker = "lifi-marker-\(UUID().uuidString)"
        let pending = db.changeLog.pending().count
        await chat(marker)
        store.reset()
        await chat(marker)
        store.draft = marker
        relaunch()
        XCTAssertTrue(db.memory.readSession(sessionId: LifiConversation.historyKey)?.contains(marker) == true)
        XCTAssertTrue(db.memory.readSession(sessionId: LifiConversation.currentKey)?.contains(marker) == true)
        XCTAssertEqual(db.changeLog.pending().count, pending)
        let file = directory.appendingPathComponent("backup.json")
        try LocalBackup(database: db).export(to: file)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains(marker))
    }

    /// 清空之后，数据库文件里也找不到原文：删掉的页要用零覆盖。
    func testClearedChatsAreErasedFromTheDatabaseFile() async throws {
        let marker = "lifi-marker-\(UUID().uuidString)"
        func files() throws -> [Data] {
            try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).map { try Data(contentsOf: $0) }
        }
        for _ in 0..<5 {
            await chat(marker + String(repeating: " word", count: 3000))
            db.memory.saveSession(sessionId: "runtime_v2_" + db.memory.activeLifiSessionId(), payload: marker + String(repeating: " word", count: 3000))
            store.reset()
        }
        await chat(marker)
        store.draft = marker
        relaunch()
        XCTAssertTrue(try files().contains { $0.range(of: Data(marker.utf8)) != nil })
        store.clearAll()
        store.close()
        container.close()
        XCTAssertFalse(try files().contains { $0.range(of: Data(marker.utf8)) != nil })
    }

    // MARK: - 重新处理

    func testRetryAppearsOnlyAfterAnUnfinishedTurnAndSendsTheSameWords() async throws {
        XCTAssertNil(store.retryMessageId)
        await chat("fine")
        XCTAssertNil(store.retryMessageId)
        await send("again")
        XCTAssertNil(store.retryMessageId)
        await fail()
        XCTAssertEqual(store.messages.last?.kind, .failed(LifiErrorTexts.describe(code: "HTTP_500")))
        XCTAssertEqual(store.retryMessageId, store.messages.last?.id)
        XCTAssertFalse(store.retryKeepsWrites)
        store.retry()
        await _Concurrency.Task.yield()
        XCTAssertEqual(client.sent, ["fine", "again", "again"])
        XCTAssertNil(store.retryMessageId)
        store.cancel()
        XCTAssertEqual(store.messages.last?.kind, .stopped)
        XCTAssertEqual(store.retryMessageId, store.messages.last?.id)
        await chat("something else")
        XCTAssertNil(store.retryMessageId)
        store.retry()
        await _Concurrency.Task.yield()
        XCTAssertEqual(client.sent, ["something else"])
    }

    /// 已经添加的不会因为重新处理再加一遍，没添加的旧草案由新的代替。
    func testRetryKeepsWritesAndNeverAddsThemTwice() async throws {
        await send("plan two things")
        await client.ask("one", create("kept"))
        await client.ask("two", create("skipped"))
        try toggle(taskCards[0])
        await fail()
        XCTAssertTrue(store.retryKeepsWrites)
        UserDefaults.standard.set(true, forKey: LifiSettings.silentAddKey)
        store.retry()
        await _Concurrency.Task.yield()
        let sent = try XCTUnwrap(client.sent.last)
        XCTAssertTrue(sent.hasPrefix("plan two things\n\n") && sent.contains("2"), "同样的文字会被 Core 当成重复操作拦下")
        XCTAssertEqual(store.messages.last?.kind, .user("plan two things"), "说明只发给模型，不显示")
        await client.ask("three", create("kept"))
        await client.ask("four", create("skipped"))
        XCTAssertEqual(taskCards.map(\.draft.title), ["kept", "skipped", "kept", "skipped"])
        XCTAssertEqual(taskCards.map(\.isClosed), [false, true, true, false])
        XCTAssertEqual(taskCards.map { $0.addedId != nil }, [true, false, true, false])
        XCTAssertEqual(db.tasks.list().map(\.title), ["kept"], "已经写入过时不静默添加")
        try toggle(taskCards[3])
        XCTAssertEqual(db.tasks.list().count, 2)
        // 撤回第一次添加的，后面列出的「已添加」也不再成立。
        try toggle(taskCards[0])
        XCTAssertEqual(taskCards.map { $0.addedId != nil }, [false, false, false, true])
        await client.finish()
        XCTAssertNil(store.retryMessageId)

        // 正常结束后再说同一句话是新的请求。
        await send("plan two things")
        XCTAssertEqual(client.sent.last, "plan two things")
        await client.ask("five", create("fresh"))
        XCTAssertTrue(db.tasks.list().contains { $0.title == "fresh" })
    }

    func testApprovedDeadlineChangeIsKeptAndMentionedOnRetry() async throws {
        let id = try tasks.save(TaskDraft(title: "target"))
        await send("move it")
        await client.ask("one", ToolCall.UpdateDeadline(taskId: id, newDueTime: "2027-01-03 15:00", agent: nil, reason: nil, executionMode: nil))
        guard case .approval(let token, _, _, nil)? = store.messages.last?.kind else { return XCTFail("没有等待确认") }
        store.resolve(token, .once)
        XCTAssertNotNil(tasks.item(id)?.dueAt)
        relaunch()
        XCTAssertTrue(store.retryKeepsWrites)
        store.retry()
        await _Concurrency.Task.yield()
        XCTAssertNotEqual(client.sent.last, "move it")
        // 再次修改仍要重新确认。
        await client.ask("one", ToolCall.UpdateDeadline(taskId: id, newDueTime: "2027-02-03 15:00", agent: nil, reason: nil, executionMode: nil))
        guard case .approval(_, _, _, nil)? = store.messages.last?.kind else { return XCTFail("修改必须再次确认") }
    }

    func testTodayCardFollowsRetryAndExplainsWhyNothingWasSent() async throws {
        configured = false
        store.sendBrief("arrange")
        XCTAssertEqual(store.brief?.phase, .failed("not configured"))
        configured = true
        store.sendBrief("arrange")
        await _Concurrency.Task.yield()
        await fail("HTTP_401")
        XCTAssertEqual(store.brief?.phase, .failed(LifiErrorTexts.describe(code: "HTTP_401")))
        store.retry()
        XCTAssertEqual(store.brief?.phase, .running(localizedExpectation("Lifi 正在思考…", "Lifi is thinking…")))
        store.cancel()
        XCTAssertEqual(store.brief?.phase, .done)
        XCTAssertEqual(store.brief?.stopped, true)
        relaunch()
        XCTAssertEqual(store.brief?.stopped, true)
    }

    /// 昨天的「安排今天」写着昨天的日期和日程，在对话窗口重试后也不能当成今天的建议。
    func testRetryingYesterdaysPlanDoesNotFillTodaysCard() async throws {
        store.sendBrief("arrange")
        await _Concurrency.Task.yield()
        store.cancel()
        store.close()
        var saved = try XCTUnwrap(LifiConversation.read(LifiConversation.Current.self, key: LifiConversation.currentKey, from: db))
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: Date()))
        saved.briefDate = yesterday
        LifiConversation.write(saved, key: LifiConversation.currentKey, to: db)
        store = open()
        store.retry()
        await _Concurrency.Task.yield()
        XCTAssertEqual(client.sent, ["arrange"])
        XCTAssertEqual(store.brief?.date.map { Calendar.current.isDate($0, inSameDayAs: yesterday) }, true)
    }

    func testNetworkRetryIsShownEvenWhenThinkingIsHidden() async {
        UserDefaults.standard.set(true, forKey: LifiSettings.hideThinkingKey)
        await send("hello")
        await client.event(CoreEvent.OnThinking(agentName: "Lifi", phase: "retrying", message: nil))
        XCTAssertEqual(store.status, localizedExpectation("网络暂时不可用，正在重试…", "The network is unavailable. Retrying…"))
        await client.event(CoreEvent.OnThinking(agentName: "Lifi", phase: "responding", message: nil))
        XCTAssertEqual(store.status, localizedExpectation("Lifi 正在思考…", "Lifi is thinking…"))
    }
}
