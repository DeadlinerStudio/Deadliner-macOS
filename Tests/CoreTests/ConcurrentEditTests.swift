import XCTest
import Shared
@testable import DeadlinerTestHost

/// 编辑窗口打开期间，任务经同步（或其他窗口）被修改：保存时只写入用户改过的部分，不覆盖别处的修改。
@MainActor
final class ConcurrentEditTests: XCTestCase {
    private var directory: URL!
    private var container: MacCoreContainer!
    private var commands: TaskCommands!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("concurrent-edit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        container = MacCoreContainer(databaseURL: directory.appendingPathComponent(MacCoreContainer.databaseFileName), deviceId: "edit-test")
        commands = TaskCommands(database: container.database) {}
    }

    override func tearDown() async throws {
        container?.close()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    /// 模拟另一台设备经同步写入：直接改数据库里的任务。
    private func remoteEdit(_ uid: String, _ change: (Task_) -> Task_) {
        let task = container.database.tasks.find(uid: uid)!
        _ = container.database.tasks.update(task: change(task))
    }

    private func subtask(_ uid: String, task: String, _ content: String, order: Int32, done: Bool = false, deleted: Bool = false) -> TaskSubtask {
        TaskSubtask(uid: uid, taskUid: task, content: content, isCompleted: done, sortOrder: order,
                    createdAt: CoreClock.now(), updatedAt: CoreClock.now(), isDeleted: deleted)
    }

    private func makeTask() throws -> String {
        var draft = TaskDraft()
        draft.title = "示例：原标题"
        draft.note = "原备注"
        draft.subtasks = [.init(id: "a", content: "子任务一", isCompleted: false), .init(id: "b", content: "子任务二", isCompleted: false)]
        return try commands.save(draft)
    }

    func testRemoteChangesSurviveAnEditOfOtherFields() throws {
        let uid = try makeTask()
        var draft = try XCTUnwrap(commands.draft(for: uid))           // 打开编辑窗口

        // 编辑期间，手机改了标题、勾选了子任务一、加了子任务三。
        remoteEdit(uid) { task in
            let subs = task.subtasks.map { $0.uid == "a" ? self.subtask("a", task: uid, "子任务一", order: 0, done: true) : $0 }
                + [subtask("c", task: uid, "手机上加的子任务", order: 2)]
            return task.doCopy(uid: task.uid, title: "示例：手机改的标题", note: task.note, startAt: task.startAt, dueAt: task.dueAt,
                               state: task.state, completedAt: task.completedAt, categoryUid: task.categoryUid, isStarred: task.isStarred,
                               calendarEventId: task.calendarEventId, createdAt: task.createdAt, updatedAt: CoreClock.now(),
                               isDeleted: false, subtasks: subs)
        }

        // 用户在 Mac 上只改了备注，然后保存。
        draft.note = "Mac 上改的备注"
        try commands.save(draft)

        let saved = try XCTUnwrap(commands.draft(for: uid))
        XCTAssertEqual(saved.title, "示例：手机改的标题", "用户没改标题，应保留手机上的修改")
        XCTAssertEqual(saved.note, "Mac 上改的备注")
        XCTAssertEqual(saved.subtasks.map(\.id), ["a", "b", "c"], "手机上新增的子任务不能被删掉")
        XCTAssertEqual(saved.subtasks.first { $0.id == "a" }?.isCompleted, true, "手机上的勾选应保留")
    }

    func testUserDeletionsAndEditsStillApply() throws {
        let uid = try makeTask()
        var draft = try XCTUnwrap(commands.draft(for: uid))
        remoteEdit(uid) { task in
            task.doCopy(uid: task.uid, title: "示例：手机改的标题", note: task.note, startAt: task.startAt, dueAt: task.dueAt,
                        state: task.state, completedAt: task.completedAt, categoryUid: task.categoryUid, isStarred: task.isStarred,
                        calendarEventId: task.calendarEventId, createdAt: task.createdAt, updatedAt: CoreClock.now(),
                        isDeleted: false, subtasks: task.subtasks)
        }
        // 用户改了同一个字段（标题）并删掉子任务二：以用户为准（与原来的「后写为准」一致）。
        draft.title = "示例：Mac 改的标题"
        draft.subtasks.removeAll { $0.id == "b" }
        draft.subtasks.append(.init(id: "d", content: "Mac 上加的子任务", isCompleted: false))
        try commands.save(draft)

        let saved = try XCTUnwrap(commands.draft(for: uid))
        XCTAssertEqual(saved.title, "示例：Mac 改的标题")
        XCTAssertEqual(saved.subtasks.map(\.id), ["a", "d"])
    }

    func testSubtaskDeletedElsewhereStaysDeletedUnlessEdited() throws {
        let uid = try makeTask()
        let draft = try XCTUnwrap(commands.draft(for: uid))
        remoteEdit(uid) { task in
            let subs = task.subtasks.map { $0.uid == "b" ? self.subtask("b", task: uid, "子任务二", order: 1, deleted: true) : $0 }
            return task.doCopy(uid: task.uid, title: task.title, note: task.note, startAt: task.startAt, dueAt: task.dueAt,
                               state: task.state, completedAt: task.completedAt, categoryUid: task.categoryUid, isStarred: task.isStarred,
                               calendarEventId: task.calendarEventId, createdAt: task.createdAt, updatedAt: CoreClock.now(),
                               isDeleted: false, subtasks: subs)
        }
        try commands.save(draft)                                         // 用户没动子任务就保存
        XCTAssertEqual(try XCTUnwrap(commands.draft(for: uid)).subtasks.map(\.id), ["a"], "别处删掉的子任务不应被复活")
    }
}
