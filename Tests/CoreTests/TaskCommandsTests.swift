import XCTest
import Shared
@testable import DeadlinerTestHost

/// 第四步验收：任务与分类的写入全部经过 Core，并进入变更日志。
@MainActor
final class TaskCommandsTests: XCTestCase {
    private var directory: URL!
    private var container: MacCoreContainer!
    private var commands: TaskCommands!
    private var categories: CategoryCommands!
    private var changes = 0

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deadliner-commands-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        container = MacCoreContainer(
            databaseURL: directory.appendingPathComponent(MacCoreContainer.databaseFileName),
            deviceId: "macos-test-device"
        )
        changes = 0
        commands = TaskCommands(database: container.database) { [unowned self] in changes += 1 }
        categories = CategoryCommands(database: container.database) { [unowned self] in changes += 1 }
    }

    override func tearDown() async throws {
        container?.close()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func testCreateAndEditTaskWithSubtasks() throws {
        let due = Date(timeIntervalSince1970: 1_800_000_000)
        var draft = TaskDraft(title: "  写报告  ", note: "备注", dueAt: due, isStarred: true, subtasks: [
            .init(id: "s1", content: "提纲", isCompleted: true),
            .init(id: "s2", content: "初稿", isCompleted: false),
            .init(id: "s3", content: "   ", isCompleted: false),
        ])
        let uid = try commands.save(draft)
        XCTAssertEqual(changes, 1)

        let created = try XCTUnwrap(container.database.tasks.find(uid: uid))
        XCTAssertEqual(created.title, "写报告")
        XCTAssertEqual(created.state, TaskState.active)
        XCTAssertEqual(created.dueAt, CoreClock.local(due))
        XCTAssertEqual(created.subtasks.filter { !$0.isDeleted }.map(\.content), ["提纲", "初稿"])

        draft = try XCTUnwrap(commands.draft(for: uid))
        draft.subtasks.swapAt(0, 1)
        draft.subtasks.removeLast()
        draft.subtasks.append(.init(id: "s4", content: "定稿", isCompleted: false))
        draft.categoryId = categories.list().first?.id
        try commands.save(draft)

        let edited = try XCTUnwrap(container.database.tasks.find(uid: uid))
        let live = edited.subtasks.filter { !$0.isDeleted }.sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(live.map(\.content), ["初稿", "定稿"])
        XCTAssertFalse(edited.subtasks.contains { $0.uid == "s1" && !$0.isDeleted }, "移除的子任务不应再出现")
        let s1Changes = container.database.changeLog.pending().filter { $0.tableName == "task_subtask" && $0.recordId == "s1" }
        XCTAssertEqual(s1Changes.count, 2, "移除子任务应作为删除标记写入变更日志，便于同步到手机")
        XCTAssertEqual(edited.categoryUid, draft.categoryId)
        XCTAssertEqual(edited.createdAt, created.createdAt)
    }

    func testStateActionsFollowCoreStateMachine() throws {
        let uid = try commands.save(TaskDraft(title: "状态"))
        XCTAssertThrowsError(try commands.archive(uid)) { XCTAssertEqual($0 as? TaskCommandError, .invalidTransition) }

        try commands.toggleComplete(uid)
        XCTAssertEqual(container.database.tasks.find(uid: uid)?.state, TaskState.completed)
        try commands.toggleComplete(uid)
        XCTAssertEqual(container.database.tasks.find(uid: uid)?.state, TaskState.active)

        try commands.toggleGiveUp(uid)
        XCTAssertEqual(container.database.tasks.find(uid: uid)?.state, TaskState.abandoned)
        try commands.archive(uid)
        XCTAssertEqual(container.database.tasks.find(uid: uid)?.state, TaskState.abandonedArchived)
        try commands.unarchive(uid)
        XCTAssertEqual(container.database.tasks.find(uid: uid)?.state, TaskState.abandoned)

        XCTAssertTrue(TaskCommands.canApply(.markArchive, to: .completed))
        XCTAssertFalse(TaskCommands.canApply(.markArchive, to: .active))
        XCTAssertFalse(TaskCommands.canApply(.markGiveUp, to: .completed))
    }

    func testStarAndDelete() throws {
        let uid = try commands.save(TaskDraft(title: "删除我"))
        try commands.setStarred(uid, true)
        XCTAssertEqual(container.database.tasks.find(uid: uid)?.isStarred, true)

        let pending = container.database.changeLog.pending().count
        try commands.delete(uid)
        XCTAssertNil(container.database.tasks.list().first { $0.uid == uid && !$0.isDeleted })
        XCTAssertGreaterThan(container.database.changeLog.pending().count, pending, "删除应写入变更日志以便同步")
        XCTAssertThrowsError(try commands.setStarred(uid, false))
    }

    func testEmptyTitleIsRejected() {
        XCTAssertThrowsError(try commands.save(TaskDraft(title: "   "))) { XCTAssertEqual($0 as? TaskCommandError, .emptyTitle) }
        XCTAssertEqual(changes, 0)
    }

    func testDeadlineBeforeStartIsRejected() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var draft = TaskDraft(title: "排期", startAt: start, dueAt: start.addingTimeInterval(-60))
        XCTAssertTrue(draft.hasInvalidDates)
        XCTAssertThrowsError(try commands.save(draft)) { XCTAssertEqual($0 as? TaskCommandError, .dueBeforeStart) }
        XCTAssertEqual(changes, 0)
        draft.dueAt = start
        XCTAssertFalse(draft.hasInvalidDates, "与手机相同：开始和截止可以是同一时间")
        let uid = try commands.save(draft)

        // 编辑期间另一端推迟了开始时间：只改截止时间也要按合并后的结果检查。
        var mine = try XCTUnwrap(commands.draft(for: uid))
        var remote = try XCTUnwrap(commands.draft(for: uid))
        remote.startAt = start.addingTimeInterval(3600)
        remote.dueAt = start.addingTimeInterval(7200)
        try commands.save(remote)
        mine.dueAt = start.addingTimeInterval(1800)
        XCTAssertFalse(mine.hasInvalidDates)
        XCTAssertThrowsError(try commands.save(mine), "编辑器里看到的时间没有颠倒，要说明是别处改了") {
            XCTAssertEqual($0 as? TaskCommandError, .datesChangedElsewhere)
        }
        XCTAssertEqual(commands.item(uid)?.dueAt, start.addingTimeInterval(7200))
    }

    /// 其他设备同步来的任务可能本来就截止早于开始，仍然可以编辑别的内容，也可以改好时间。
    func testExistingReversedDatesStayEditable() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let uid = try commands.save(TaskDraft(title: "旧数据", startAt: start))
        let stored = try XCTUnwrap(container.database.tasks.find(uid: uid))
        let reversed = CoreClock.local(start.addingTimeInterval(-3600))
        _ = container.database.tasks.update(task: stored.doCopy(
            uid: uid, title: stored.title, note: stored.note, startAt: stored.startAt, dueAt: reversed, state: stored.state,
            completedAt: nil, categoryUid: nil, isStarred: false, calendarEventId: nil, createdAt: stored.createdAt,
            updatedAt: CoreClock.now(), isDeleted: false, subtasks: stored.subtasks))

        var draft = try XCTUnwrap(commands.draft(for: uid))
        XCTAssertFalse(draft.hasInvalidDates)
        draft.title = "改标题"
        try commands.save(draft)
        try commands.setStarred(uid, true)
        XCTAssertEqual(container.database.tasks.find(uid: uid)?.title, "改标题")
        XCTAssertEqual(container.database.tasks.find(uid: uid)?.dueAt, reversed)

        // 打开日期面板又原样确认会去掉秒，看到的时间没有变，不算改了时间。
        let withSeconds = try XCTUnwrap(container.database.tasks.find(uid: uid))
        _ = container.database.tasks.update(task: withSeconds.doCopy(
            uid: uid, title: withSeconds.title, note: withSeconds.note, startAt: CoreClock.local(start.addingTimeInterval(25)), dueAt: reversed,
            state: withSeconds.state, completedAt: nil, categoryUid: nil, isStarred: true, calendarEventId: nil, createdAt: withSeconds.createdAt,
            updatedAt: CoreClock.now(), isDeleted: false, subtasks: withSeconds.subtasks))
        draft = try XCTUnwrap(commands.draft(for: uid))
        draft.startAt = start
        XCTAssertFalse(draft.hasInvalidDates)
        draft.title = "再改标题"
        try commands.save(draft)
        XCTAssertEqual(commands.item(uid)?.title, "再改标题")

        draft = try XCTUnwrap(commands.draft(for: uid))
        draft.dueAt = start.addingTimeInterval(-1800)
        XCTAssertThrowsError(try commands.save(draft)) { XCTAssertEqual($0 as? TaskCommandError, .dueBeforeStart) }
        draft.dueAt = start.addingTimeInterval(1800)
        try commands.save(draft)
        XCTAssertEqual(commands.item(uid)?.dueAt, start.addingTimeInterval(1800))
    }

    /// iPhone 写的创建、更新、完成时间是不带时区的本地时间，其他端写 UTC。
    func testTimestampsWrittenByIPhoneAreRead() throws {
        let done = Date(timeIntervalSince1970: 1_800_000_000)
        let local = try XCTUnwrap(CoreClock.local(done))
        XCTAssertEqual(local.count, 19)
        for (uid, stamp) in [("iphone", local), ("android", CoreClock.instant(done))] {
            container.database.tasks.create(task: Task_(
                uid: uid, title: uid, note: "", startAt: nil, dueAt: nil, state: TaskState.completed, completedAt: stamp,
                categoryUid: nil, isStarred: false, calendarEventId: nil, createdAt: stamp, updatedAt: stamp, isDeleted: false, subtasks: []))
            container.database.captures.create(item: CaptureItem(uid: uid, text: uid, source: .manual, createdAt: stamp, updatedAt: stamp,
                                                                 isConsumed: uid == "iphone", isDeleted: false))
            let item = try XCTUnwrap(commands.item(uid))
            XCTAssertEqual(item.createdAt, done, uid)
            XCTAssertEqual(item.updatedAt, done, uid)
            XCTAssertEqual(item.completedAt, done, uid)
        }
        // 没有完成时间的任务不会自动归档；读得出来才会到期。
        let tasks = ["iphone", "android"].compactMap(commands.item)
        XCTAssertEqual(Set(AutoArchive.due(tasks, days: 7, now: done.addingTimeInterval(8 * 86400))), ["iphone", "android"])

        let ideas = CaptureStore(database: container.database) {}
        ideas.refresh()
        XCTAssertEqual(ideas.items.map(\.createdAt), [done])
        let organized = try XCTUnwrap(ideas.organizedIdeas().first)
        XCTAssertEqual(organized.updatedAt, done)
        XCTAssertTrue(ideas.restore(organized))
        XCTAssertEqual(ideas.items.map(\.createdAt), [done, done])
    }

    /// 分享没有开始时间的任务时，链接里填的是分享的时刻；已逾期的任务导入后不能因此无法保存。
    func testSharedOverdueTaskWithoutStartCanBeImported() throws {
        let due = Date(timeIntervalSince1970: 1_800_000_000)
        let imported = try TaskShareLink.decode(TaskShareLink.encode(TaskDraft(title: "已逾期", dueAt: due), now: due.addingTimeInterval(86400)))
        XCTAssertNil(imported.startAt)
        XCTAssertFalse(imported.hasInvalidDates)
        XCTAssertEqual(commands.item(try commands.save(imported))?.dueAt, due)
        let upcoming = try TaskShareLink.decode(TaskShareLink.encode(TaskDraft(title: "未到期", dueAt: due), now: due.addingTimeInterval(-86400)))
        XCTAssertEqual(upcoming.startAt, due.addingTimeInterval(-86400))
    }

    func testCategoryLifecycle() throws {
        let before = categories.list()
        let uid = try categories.create(name: " 健身 ", iconKey: "fitness", colorHex: "#10B981")
        var created = try XCTUnwrap(categories.list().first { $0.id == uid })
        XCTAssertEqual(created.name, "健身")
        XCTAssertEqual(created.sortOrder, (before.map(\.sortOrder).max() ?? 0) + 10)

        try categories.update(id: uid, name: "运动", iconKey: "not-a-real-icon", colorHex: "red")
        created = try XCTUnwrap(categories.list().first { $0.id == uid })
        XCTAssertEqual(created.name, "运动")
        XCTAssertTrue(CategoryCommands.iconKeys.contains(created.iconKey), "Core 应把未知图标回退为支持的图标")
        XCTAssertNotNil(Color(hexString: created.colorHex), "Core 应把非法颜色回退为合法颜色")

        try categories.delete(id: uid)
        XCTAssertFalse(categories.list().contains { $0.id == uid })
        XCTAssertThrowsError(try categories.create(name: " ", iconKey: "folder", colorHex: "#3B82F6"))
    }
}

import SwiftUI
