import AppKit
import XCTest
@testable import DeadlinerTestHost

/// 分享链接来自他人：超长链接、过高的密钥计算次数、解压后过大的内容都直接拒绝；解析在后台进行。
@MainActor
final class ShareLinkLimitsTests: XCTestCase {
    private func link(iterations: Int) throws -> String {
        var draft = TaskDraft()
        draft.title = "示例：分享任务"
        let valid = try TaskShareLink.encode(draft)
        var components = try XCTUnwrap(URLComponents(string: valid))
        components.queryItems = components.queryItems?.map { $0.name == "i" ? URLQueryItem(name: "i", value: "\(iterations)") : $0 }
        return try XCTUnwrap(components.string)
    }

    func testRejectsOversizedAndExpensiveLinks() throws {
        var draft = TaskDraft()
        draft.title = "示例：分享任务"
        let valid = try TaskShareLink.encode(draft)
        XCTAssertEqual(try TaskShareLink.decode(valid).title, "示例：分享任务")

        let long = valid + "&pad=" + String(repeating: "a", count: TaskShareLink.maxLinkLength)
        XCTAssertThrowsError(try TaskShareLink.decode(long)) { XCTAssertEqual($0 as? TaskShareLink.LinkError, .corrupted) }

        let start = Date()
        XCTAssertThrowsError(try TaskShareLink.decode(try link(iterations: 5_000_000))) {
            XCTAssertEqual($0 as? TaskShareLink.LinkError, .corrupted)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "超出上限时不应先做密钥计算")
    }

    func testAndroidV6OnlySharesDocumentedFieldsAndKeepsV1Default() throws {
        let due = try XCTUnwrap(TaskShareLink.parseLocal("2027-01-16T14:35:59"))
        let draft = TaskDraft(title: "Mac → Android 完成 QA", note: "Line 1\n第二行 🧪", startAt: due.addingTimeInterval(-3600),
                              dueAt: due, categoryId: "private", isStarred: true,
                              subtasks: [.init(id: "old", content: "child", isCompleted: true)])
        let full = try TaskShareLink.encode(draft)
        XCTAssertTrue(full.hasPrefix(TaskShareLink.prefix + "?v=1&"))
        let restored = try TaskShareLink.decode(full)
        XCTAssertEqual(restored.subtasks.first?.content, "child")
        XCTAssertTrue(restored.isStarred)
        let android = try TaskShareLink.encode(draft, format: .android)
        XCTAssertTrue(android.hasPrefix(TaskShareLink.prefix + "?v=6&"))
        let decoded = try TaskShareLink.decode(android)
        XCTAssertEqual(decoded.title, draft.title)
        XCTAssertEqual(decoded.note, draft.note)
        XCTAssertNil(decoded.categoryId)
        XCTAssertNil(decoded.startAt)
        XCTAssertFalse(decoded.isStarred)
        XCTAssertTrue(decoded.subtasks.isEmpty)
        XCTAssertEqual(decoded.dueAt, TaskShareLink.parseLocal("2027-01-16T14:35"))
        XCTAssertThrowsError(try TaskShareLink.decode(android + "#fragment"))
        XCTAssertThrowsError(try TaskShareLink.decode(android.replacingOccurrences(of: "&k=1", with: "&k=bad")))
        XCTAssertThrowsError(try TaskShareLink.encode(TaskDraft(title: "no due"), format: .android)) {
            XCTAssertEqual($0 as? TaskCommandError, .noDeadline)
        }
    }

    func testClipboardIsNeverOverwrittenByStaleShareOrAfterStop() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let container = MacCoreContainer(databaseURL: folder.appendingPathComponent("share.db"), deviceId: "qa")
        defer { container.close() }
        let commands = TaskCommands(database: container.database) {}
        let store = TaskListStore(database: container.database)
        let cancelled = _Concurrency.Task { try await commands.shareLink("absent", format: .full) }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled work must not touch the database")
        } catch { XCTAssertTrue(error is CancellationError) }
        let id = try commands.save(TaskDraft(title: "link", dueAt: Date()))
        let board = NSPasteboard.withUniqueName()
        let previousCopy = TaskShareLink.lastCopied
        defer { board.releaseGlobally(); TaskShareLink.lastCopied = previousCopy }
        store.copyLink(id, commands: commands, format: .android, pasteboard: board)
        board.clearContents()
        board.setString("new clipboard", forType: .string)
        await store.shareWork?.value
        XCTAssertEqual(board.string(forType: .string), "new clipboard")
        XCTAssertNotNil(store.actionError)
        store.actionError = nil
        store.copyLink(id, commands: commands, format: .android, pasteboard: board)
        await store.shareWork?.value
        let actual = try XCTUnwrap(board.string(forType: .string))
        XCTAssertTrue(actual.hasPrefix(TaskShareLink.prefix + "?v=6&"))
        XCTAssertEqual(TaskShareLink.lastCopied, actual)
        XCTAssertNil(store.actionError)
        store.copyLink(id, commands: commands, format: .full, pasteboard: board)
        let work = store.shareWork
        store.stop()
        await work?.value
        XCTAssertEqual(board.string(forType: .string), actual)
    }

    func testAcceptsSyntheticGeneratedDDLFromWindows() throws {
        // Produced by the Kotlin/JVM client with a synthetic title, using the Android variant.
        let link = "https://www.aritxonly.top/deadliner/share?v=6&k=1&m=pass&s=TZI2q1uKziOaZsetuP348w&i=200000&d=BiMYNNgUNzeUzxcrE0geej9RpVOf5PgohHnkNM1yTVksTs7uyY9MGOjUJJGFz5TWXCj5hLjV5YnA75iUVG-Qig6imNqFuZ1pyCILHrObMd_okxvy2--WU79PvhzTrT2J"
        let draft = try TaskShareLink.decode(link)
        XCTAssertEqual(draft.title, "Windows task")
        XCTAssertEqual(draft.dueAt, TaskShareLink.parseLocal("2027-01-02T03:04"))
        XCTAssertEqual(draft.note, "Windows QA 中文")
        XCTAssertNil(draft.startAt)
        XCTAssertTrue(draft.subtasks.isEmpty)
    }

    func testInflateLimit() throws {
        let original = Data(repeating: 0x41, count: 4096)
        let compressed = try (original as NSData).compressed(using: .zlib) as Data
        XCTAssertEqual(try TaskShareLink.inflate(compressed, limit: 4096), original)
        XCTAssertThrowsError(try TaskShareLink.inflate(compressed, limit: 1024))
        XCTAssertThrowsError(try TaskShareLink.inflate(Data(), limit: 1024))
    }

    func testReceiveDecodesInBackgroundThenAsks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = MacCoreContainer(databaseURL: directory.appendingPathComponent(MacCoreContainer.databaseFileName), deviceId: "share")
        defer { container.close() }
        let model = AppModel(container: container)
        var draft = TaskDraft()
        draft.title = "示例：后台解析"
        model.receiveShareLink(try TaskShareLink.encode(draft))
        for _ in 0..<100 where model.pendingShare == nil { try await _Concurrency.Task.sleep(nanoseconds: 50_000_000) }
        guard case .success(let decoded)? = model.pendingShare?.result else { return XCTFail("应在后台解析完成后弹出确认") }
        XCTAssertEqual(decoded.title, "示例：后台解析")
    }
}
