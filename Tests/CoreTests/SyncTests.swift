import XCTest
import Shared
@testable import DeadlinerTestHost

/// 内存中的「云端」，实现 Core 的 SyncBlobTransport；用于在测试中模拟两台设备经同一份同步文件互通。
final class InMemoryBlobTransport: NSObject, SyncBlobTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: (data: Data, version: Int)] = [:]
    private var collections: Set<String> = []
    private var counter = 0

    func data(at path: String) -> Data? { lock.withLock { files[path]?.data } }

    func close() {}

    func read(path: String, completionHandler: @escaping (SyncBlob?, (any Error)?) -> Void) {
        let file = lock.withLock { files[path] }
        completionHandler(file.map { SyncBlob(bytes: Self.kotlinBytes($0.data), version: "v\($0.version)") }, nil)
    }

    func write(path: String, bytes: KotlinByteArray, condition: any SyncWriteCondition, completionHandler: @escaping ((any Error)?) -> Void) {
        let data = Self.data(bytes)
        let rejected: Bool = lock.withLock {
            let current = files[path]
            if condition is SyncWriteConditionCreateOnly, current != nil { return true }
            if let match = condition as? SyncWriteConditionMatchVersion, "v\(current?.version ?? -1)" != match.value { return true }
            counter += 1
            files[path] = (data, counter)
            return false
        }
        completionHandler(rejected ? NSError(domain: "InMemoryBlobTransport", code: 412) : nil)
    }

    func ensureCollection(path: String, completionHandler: @escaping (KotlinBoolean?, (any Error)?) -> Void) {
        // 返回值表示「目录可用」（已存在或刚创建）。
        lock.withLock { _ = collections.insert(path) }
        completionHandler(KotlinBoolean(bool: true), nil)
    }

    static func kotlinBytes(_ data: Data) -> KotlinByteArray {
        let array = KotlinByteArray(size: Int32(data.count))
        for (index, byte) in data.enumerated() { array.set(index: Int32(index), value: Int8(bitPattern: byte)) }
        return array
    }

    static func data(_ bytes: KotlinByteArray) -> Data {
        Data((0..<bytes.size).map { UInt8(bitPattern: bytes.get(index: $0)) })
    }
}

/// 第六步验收：两台设备经 Core 的同步引擎互通（新建、修改、删除都能传过去），同步文件格式与手机一致。
@MainActor
final class SyncTests: XCTestCase {
    private var directory: URL!
    private var deviceA: MacCoreContainer!
    private var deviceB: MacCoreContainer!
    private var syncA: SyncController!
    private var syncB: SyncController!
    private let cloud = InMemoryBlobTransport()
    private var defaults: UserDefaults!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        deviceA = MacCoreContainer(databaseURL: directory.appendingPathComponent("a.db"), deviceId: "device-a")
        deviceB = MacCoreContainer(databaseURL: directory.appendingPathComponent("b.db"), deviceId: "device-b")
        defaults = UserDefaults(suiteName: "deadliner-sync-tests-\(UUID().uuidString)")
        syncA = SyncController(database: deviceA.database, defaults: defaults, prepareForSync: deviceA.prepareForSync) {}
        syncB = SyncController(database: deviceB.database, defaults: defaults, prepareForSync: deviceB.prepareForSync) {}
        syncA.configureForTesting(transport: cloud)
        syncB.configureForTesting(transport: cloud)
    }

    override func tearDown() async throws {
        syncA?.stop()
        syncB?.stop()
        deviceA?.close()
        deviceB?.close()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func testTwoDevicesExchangeCreateEditAndDelete() async throws {
        let commandsA = TaskCommands(database: deviceA.database) {}
        let commandsB = TaskCommands(database: deviceB.database) {}
        let uid = try commandsA.save(TaskDraft(title: "从 A 新建", subtasks: [.init(id: "sub-1", content: "子任务", isCompleted: false)]))

        try await sync(syncA)
        try await sync(syncB)
        let received = try XCTUnwrap(deviceB.database.tasks.find(uid: uid), "B 应收到 A 新建的任务")
        XCTAssertEqual(received.title, "从 A 新建")
        XCTAssertEqual(received.subtasks.filter { !$0.isDeleted }.map(\.content), ["子任务"])

        try commandsB.toggleComplete(uid)
        try await sync(syncB)
        try await sync(syncA)
        XCTAssertEqual(deviceA.database.tasks.find(uid: uid)?.state, TaskState.completed, "A 应收到 B 的修改")

        try commandsA.delete(uid)
        try await sync(syncA)
        try await sync(syncB)
        XCTAssertTrue(deviceB.database.tasks.list().filter { $0.uid == uid && !$0.isDeleted }.isEmpty, "删除应同步到 B")
        XCTAssertEqual(deviceB.database.tasks.find(uid: uid)?.subtasks, [])
    }

    func testHabitRecordsAndCategoriesSync() async throws {
        let categoryUid = try CategoryCommands(database: deviceA.database) {}.create(name: "同步分类", iconKey: "flag", colorHex: "#EF4444")
        var draft = HabitDraft()
        draft.name = "同步习惯"
        draft.categoryId = categoryUid
        let habitUid = try HabitCommands(database: deviceA.database) {}.save(draft)
        let today = HabitDates.string(Date())
        _ = deviceA.database.habits.applyPrimaryRecordAction(habitUid: habitUid, occurredOn: today, occurredAt: CoreClock.now())

        try await sync(syncA)
        try await sync(syncB)
        XCTAssertEqual(deviceB.database.categories.find(uid: categoryUid)?.name, "同步分类")
        XCTAssertEqual(deviceB.database.habits.find(uid: habitUid)?.categoryUid, categoryUid)
        XCTAssertFalse(deviceB.database.habits.records(habitUid: habitUid).isEmpty, "打卡记录应同步到 B")
    }

    // Inspect the children, since both lists already filter deleted parents.
    func testRemoteTaskTombstoneMatchesLocalDeleteThroughReplayAndReopen() throws {
        syncA.stop()
        syncB.stop()
        let source = deviceA.database
        let target = deviceB.database
        let commands = TaskCommands(database: source, writes: deviceA.writes) {}
        let kept = try commands.save(TaskDraft(title: "unrelated", subtasks: [
            .init(id: "keep", content: "unchanged", isCompleted: false)
        ]))
        let uid = try commands.save(TaskDraft(title: "parent", subtasks: [
            .init(id: "x", content: "open", isCompleted: false),
            .init(id: "y", content: "done", isCompleted: true)
        ]))
        let original = try transfer(from: source, to: target)
        XCTAssertEqual(target.tasks.find(uid: uid)?.subtasks.count, 2)
        let updatedAt = CoreClock.instant(Date().addingTimeInterval(60))
        _ = source.tasks.delete(uid: uid, updatedAt: updatedAt)
        let removed = try transfer(from: source, to: target)
        XCTAssertEqual(target.tasks.find(uid: uid)?.isDeleted, true)
        XCTAssertEqual(target.tasks.find(uid: uid)?.subtasks, [])
        XCTAssertEqual(target.tasks.find(uid: kept), source.tasks.find(uid: kept))
        let before = target.changeLog.pending()
        for replay in [removed, original] {
            let result = target.sync.mergeRemotePayload(remotePayload: replay)
            XCTAssertNil(result.failureMessage)
            XCTAssertEqual(result.remoteApplied, 0)
        }
        XCTAssertEqual(target.changeLog.pending(), before)
        let url = deviceB.databaseURL
        deviceB.close()
        let reopened = MacCoreContainer(databaseURL: url, deviceId: "device-b")
        defer { reopened.close() }
        XCTAssertEqual(reopened.database.tasks.find(uid: uid), source.tasks.find(uid: uid))
        XCTAssertEqual(reopened.database.tasks.find(uid: kept), source.tasks.find(uid: kept))
        XCTAssertEqual(reopened.database.changeLog.pending(), before)
    }

    func testRemoteHabitTombstoneRetiresLiveCheckInsOnly() throws {
        syncA.stop()
        syncB.stop()
        let source = deviceA.database
        let target = deviceB.database
        let commands = HabitCommands(database: source, writes: deviceA.writes) {}
        let uid = try commands.save(HabitDraft(name: "one"))
        let kept = try commands.save(HabitDraft(name: "two"))
        let today = HabitDates.string(Date())
        let stamp = CoreClock.now()
        let first = CoreClock.instant(Date().addingTimeInterval(60))
        let second = CoreClock.instant(Date().addingTimeInterval(120))
        func record(_ id: String, _ parent: String, deleted: Bool = false) -> HabitRecord {
            HabitRecord(uid: id, habitUid: parent, occurredOn: today, count: 1, status: .completed,
                        createdAt: stamp, updatedAt: deleted ? first : stamp, isDeleted: deleted)
        }
        source.habits.saveRecord(record: record("earlier", uid), operation: .insert)
        source.habits.saveRecord(record: record("live", uid), operation: .insert)
        source.habits.saveRecord(record: record("other", kept), operation: .insert)
        let original = try transfer(from: source, to: target)
        XCTAssertEqual(target.habits.allRecords().count, 3)
        source.habits.saveRecord(record: record("earlier", uid, deleted: true), operation: .delete_)
        _ = try transfer(from: source, to: target)
        XCTAssertEqual(target.habits.records(habitUid: uid).count, 1)
        let previous = try XCTUnwrap(target.habits.recordsIncludingDeleted(habitUid: uid).first { $0.isDeleted })
        source.habits.delete(uid: uid, updatedAt: second)
        let pending = target.changeLog.pending()
        let removed = try transfer(from: source, to: target)
        for replay in [removed, original] {
            let result = target.sync.mergeRemotePayload(remotePayload: replay)
            XCTAssertNil(result.failureMessage)
            XCTAssertEqual(result.remoteApplied, 0)
            XCTAssertTrue(target.habits.records(habitUid: uid).isEmpty)
            XCTAssertEqual(target.habits.allRecords(), source.habits.allRecords())
            XCTAssertEqual(target.habits.records(habitUid: kept), [record("other", kept)])
            let history = target.habits.recordsIncludingDeleted(habitUid: uid)
            XCTAssertEqual(history.first { $0.uid == previous.uid }, previous)
            XCTAssertEqual(history.first { $0.uid == "live" }?.updatedAt, second)
            XCTAssertEqual(history.filter(\.isDeleted).count, 2)
        }
        XCTAssertEqual(target.changeLog.pending(), pending)
    }

    func testFreshLocalEditMustNotBeReplacedByOlderRemoteEditOrDeletion() throws {
        syncA.stop()
        syncB.stop()
        let source = deviceA.database
        let target = deviceB.database
        let t1 = "2026-10-25T02:30:01.000Z"
        let t2 = "2026-10-25T02:30:02.000Z"
        let t3 = "2026-10-25T02:30:03.000Z"
        let t4 = "2026-10-25T02:30:04.000Z"
        func task(_ id: String, _ stamp: String) -> Task_ {
            Task_(uid: id, title: "title \(stamp)", note: "note \(stamp)", startAt: nil, dueAt: nil,
                  state: .active, completedAt: nil, categoryUid: nil, isStarred: false, calendarEventId: nil,
                  createdAt: t1, updatedAt: stamp, isDeleted: false, subtasks: [])
        }
        let ids = ["offline-edit", "offline-delete", "offline-newer"]
        for id in ids { source.tasks.create(task: task(id, t1)) }
        _ = try transfer(from: source, to: target)
        source.tasks.update(task: task(ids[0], t2))
        _ = source.tasks.delete(uid: ids[1], updatedAt: t2)
        source.tasks.update(task: task(ids[2], t4))
        for id in ids { target.tasks.update(task: task(id, t3)) }
        let pending = target.changeLog.pending()
        _ = try transfer(from: source, to: target)
        XCTAssertEqual(target.tasks.find(uid: ids[0]), task(ids[0], t3))
        XCTAssertEqual(target.tasks.find(uid: ids[1]), task(ids[1], t3))
        XCTAssertEqual(target.tasks.find(uid: ids[2]), task(ids[2], t4))
        XCTAssertEqual(target.changeLog.pending(), pending)
        _ = try transfer(from: target, to: source)
        for id in ids { XCTAssertEqual(target.tasks.find(uid: id), source.tasks.find(uid: id)) }
    }

    func testSameMillisecondChangesAndDeletionPropagateWithoutReplayInflation() throws {
        syncA.stop()
        syncB.stop()
        let source = deviceA.database
        let target = deviceB.database
        let t = "2026-10-25T02:30:02.123Z"
        func task(_ id: String, _ title: String, child: String = "child") -> Task_ {
            let item = TaskSubtask(uid: id + "-sub", taskUid: id, content: child, isCompleted: false,
                                   sortOrder: 0, createdAt: t, updatedAt: t, isDeleted: false)
            return Task_(uid: id, title: title, note: "", startAt: nil, dueAt: nil, state: .active, completedAt: nil,
                         categoryUid: nil, isStarred: false, calendarEventId: nil, createdAt: t, updatedAt: t,
                         isDeleted: false, subtasks: [item])
        }
        let ids = ["title", "subtask", "delete"]
        for id in ids { source.tasks.create(task: task(id, "old")) }
        let old = try transfer(from: source, to: target)
        source.tasks.update(task: task(ids[0], "edited"))
        source.tasks.update(task: task(ids[1], "old", child: "edited"))
        _ = source.tasks.delete(uid: ids[2], updatedAt: t)
        let latest = try transfer(from: source, to: target)
        for replay in [old, latest, old, latest] {
            let result = target.sync.mergeRemotePayload(remotePayload: replay)
            XCTAssertNil(result.failureMessage)
            XCTAssertEqual(result.remoteApplied, 0)
            XCTAssertEqual(source.sync.mergeRemotePayload(remotePayload: result.payload).remoteApplied, 0)
        }
        XCTAssertEqual(target.tasks.find(uid: ids[0])?.title, "edited")
        XCTAssertEqual(target.tasks.find(uid: ids[1])?.subtasks.first?.content, "edited")
        XCTAssertEqual(target.tasks.find(uid: ids[2])?.isDeleted, true)
        XCTAssertEqual(target.tasks.find(uid: ids[2])?.subtasks.count, 0)
        target.tasks.update(task: task(ids[0], "edit on receiver"))
        _ = try transfer(from: target, to: source)
        XCTAssertEqual(source.tasks.find(uid: ids[0])?.title, "edit on receiver")
    }

    func testFreshLocalWritesAfterClockRollbackAcrossRepositories() throws {
        syncA.stop()
        syncB.stop()
        let a = deviceA.database
        let b = deviceB.database
        let t1 = "2026-10-25T02:30:01.000Z"
        let t2 = "2026-10-25T02:30:03.000Z"
        let t3 = "2026-10-25T02:30:02.500Z" // The device clock stepped backwards.
        func fragment(_ body: String, _ stamp: String) -> MemoryFragment {
            MemoryFragment(uid: "fragment", content: body, category: "QA", createdAt: t1, importance: 1,
                           updatedAt: stamp, isDeleted: false)
        }
        func idea(_ body: String, _ stamp: String) -> CaptureItem {
            CaptureItem(uid: "idea", text: body, source: .manual, createdAt: t1, updatedAt: stamp, isConsumed: false, isDeleted: false)
        }
        func profile(_ body: String, _ stamp: String) -> UserProfile {
            UserProfile(uid: "profile", nickname: body, avatarFileName: nil, tier: .free, createdAt: t1, updatedAt: stamp, isDeleted: false)
        }
        func category(_ body: String, _ stamp: String) -> Category_ {
            Category_(uid: "category", name: body, iconKey: "flag", colorHex: "#33CC00", isPreset: false,
                      sortOrder: 20, createdAt: t1, updatedAt: stamp, isDeleted: false)
        }
        a.captures.create(item: idea("first", t2))
        a.profiles.create(profile: profile("first", t2))
        a.categories.create(category: category("first", t2))
        a.memory.create(fragment: fragment("first", t2))
        let original = try transfer(from: a, to: b)
        b.captures.update(item: idea("second", t3))
        b.profiles.update(profile: profile("second", t3))
        b.categories.update(category: category("second", t3))
        b.memory.update(fragment: fragment("second", t3))
        let latest = try transfer(from: b, to: a)
        for db in [a, b] {
            for snapshot in [original, latest] {
                XCTAssertEqual(db.sync.mergeRemotePayload(remotePayload: snapshot).remoteApplied, 0)
            }
            XCTAssertEqual(db.captures.find(uid: "idea"), idea("second", t3))
            XCTAssertEqual(db.profiles.find(uid: "profile"), profile("second", t3))
            XCTAssertEqual(db.categories.find(uid: "category")?.name, "second")
            XCTAssertEqual(db.memory.find(uid: "fragment"), fragment("second", t3))
        }
    }

    func testPreviouslySyncedStoreProtectsOfflineEditsBeforeReconnect() throws {
        syncA.stop()
        syncB.stop()
        let t1 = "2026-10-25T02:30:01.000Z"
        let t2 = "2026-10-25T02:30:02.000Z"
        func idea(_ id: String, _ text: String, _ stamp: String) -> CaptureItem {
            CaptureItem(uid: id, text: text, source: .manual, createdAt: t1, updatedAt: stamp,
                        isConsumed: false, isDeleted: false)
        }
        let source = deviceA.database
        let ids = ["rewind", "equal"]
        for id in ids { source.captures.create(item: idea(id, "old", t2)) }
        let baseline = try transfer(from: source, to: deviceB.database)
        let path = deviceB.databaseURL
        deviceB.close()
        let offline = MacCoreContainer(databaseURL: path, deviceId: "device-b")
        offline.database.captures.update(item: idea(ids[0], "offline", t1))
        offline.database.captures.update(item: idea(ids[1], "offline", t2))
        offline.close()
        let next = MacCoreContainer(databaseURL: path, deviceId: "device-b")
        defer { next.close() }
        next.prepareForSync()
        let first = next.database.sync.mergeRemotePayload(remotePayload: baseline)
        XCTAssertEqual(first.remoteApplied, 0)
        _ = try transfer(from: next.database, to: source)
        for id in ids {
            XCTAssertEqual(source.captures.find(uid: id)?.text, "offline")
            XCTAssertEqual(source.captures.find(uid: id), next.database.captures.find(uid: id))
        }
    }

    func testRemoteDeletionValidatesSubsecondAndLegacyOffsetInstants() throws {
        syncA.stop()
        syncB.stop()
        let db = deviceA.database
        let examples: [(String, Bool)] = [
            ("2026-12-19T13:14:00+0100", true), ("2026-12-19T13:14:00+01", true),
            ("2026-12-19T13:14:00+01:00", true), ("2026-12-19T13:14:00+00:00", false),
            ("2026-12-18T18:14:00-18", true), ("2026-12-20T06:14:00+1800", true),
            ("2026-12-19T12:14:00Z", true), ("2026-12-19T12:14:00.012001Z", true),
            ("2026-12-19T12:14:00.012001001Z", false), ("2026-12-19T12:14:00.0121Z", false),
            ("2026-12-18T24:00:00.000Z", true), ("2026-12-18T24:00:00.001Z", false),
            ("2026-12-18T23:59:60Z", false), ("2026-02-30T00:00:00Z", false),
            ("2026-12-18T01:00:00+18:01", false), ("2026-12-18T01:00:00.1.1Z", false),
            ("2026-12-18T01:00:00+12:60", false), ("2026-12-18T01:00:00.0000000000Z", false),
            ("invalid", false)
        ]
        let t1 = "2026-02-10T09:00:00Z", t2 = "2026-12-19T12:14:00.012001Z"
        let children = examples.enumerated().map { index, pair in
            TaskSubtask(uid: "edge-\(index)", taskUid: "parent", content: "fixture", isCompleted: false,
                        sortOrder: Int32(index), createdAt: t1, updatedAt: pair.0, isDeleted: false)
        }
        func entity(deleted: Bool) -> Task_ {
            Task_(uid: "parent", title: "QA", note: "", startAt: nil, dueAt: nil, state: .active, completedAt: nil,
                  categoryUid: nil, isStarred: false, calendarEventId: nil, createdAt: t1,
                  updatedAt: deleted ? t2 : t1, isDeleted: deleted, subtasks: deleted ? [] : children)
        }
        db.tasks.create(task: entity(deleted: false))
        // Apply just a parent transition, as the remote writer does. Repository.delete would
        // also explicitly retire every child and conceal any failure in the compatibility hook.
        _ = db.tasks.update(task: entity(deleted: true))
        let after = try XCTUnwrap(db.tasks.find(uid: "parent"))
        XCTAssertTrue(after.isDeleted)
        for (index, pair) in examples.enumerated() {
            XCTAssertEqual(!after.subtasks.contains { $0.uid == "edge-\(index)" }, pair.1, pair.0)
        }
    }

    func testRestoringAPresetBeatsAnOlderPendingDeleteAndIsIdempotent() throws {
        syncA.stop()
        syncB.stop()
        let a = deviceA.database
        let b = deviceB.database
        let uid = try XCTUnwrap(a.categories.list().first { $0.isPreset && !$0.isDeleted }).uid
        a.categories.softDelete(uid: uid, updatedAt: "2001-01-01T00:00:00.000Z")
        let first = try transfer(from: a, to: b)
        // B has only a remote tombstone. A has a second deletion still in transit.
        a.categories.softDelete(uid: uid, updatedAt: "2001-01-02T00:00:00.000Z")
        let pending = a.sync.mergeRemotePayload(remotePayload: nil)
        XCTAssertNil(pending.failureMessage)
        let commands = CategoryCommands(database: b) {}
        commands.restorePresets()
        let restored = try XCTUnwrap(b.categories.find(uid: uid))
        XCTAssertFalse(restored.isDeleted)
        XCTAssertEqual(b.sync.mergeRemotePayload(remotePayload: pending.payload).remoteApplied, 0)
        XCTAssertEqual(b.categories.find(uid: uid), restored)
        _ = try transfer(from: b, to: a)
        XCTAssertEqual(a.categories.find(uid: uid), restored)
        commands.restorePresets()
        for old in [first, pending.payload, b.sync.mergeRemotePayload(remotePayload: nil).payload] {
            XCTAssertEqual(a.sync.mergeRemotePayload(remotePayload: old).remoteApplied, 0)
            XCTAssertEqual(a.categories.find(uid: uid), restored)
        }
    }

    func testPresetRestoredAfterClockRollbackAdvancesACounterOnlyOnce() throws {
        syncA.stop()
        syncB.stop()
        let a = deviceA.database
        let b = deviceB.database
        let uid = try XCTUnwrap(a.categories.list().first { $0.isPreset && !$0.isDeleted }).uid
        a.categories.softDelete(uid: uid, updatedAt: "2099-01-02T00:00:00.000Z")
        let old = try transfer(from: a, to: b)
        let commands = CategoryCommands(database: b) {}
        commands.restorePresets()
        _ = try transfer(from: b, to: a)
        XCTAssertEqual(a.categories.find(uid: uid)?.isDeleted, false)
        XCTAssertEqual(b.sync.mergeRemotePayload(remotePayload: old).remoteApplied, 0)
        commands.restorePresets()
        let replay = b.sync.mergeRemotePayload(remotePayload: nil)
        XCTAssertNil(replay.failureMessage)
        XCTAssertEqual(a.sync.mergeRemotePayload(remotePayload: replay.payload).remoteApplied, 0)
        XCTAssertEqual(a.categories.find(uid: uid), b.categories.find(uid: uid))
    }

    func testMemoryReplacementAdvancesOnlyChangedFragmentsAndAllowsReplay() throws {
        syncA.stop()
        syncB.stop()
        let a = deviceA.database
        let b = deviceB.database
        let t1 = "2026-10-25T02:30:01.000Z"
        let t2 = "2026-10-25T02:30:02.000Z"
        func fragment(_ id: String, _ body: String, _ time: String) -> MemoryFragment {
            MemoryFragment(uid: id, content: body, category: "QA", createdAt: t1, importance: 1,
                           updatedAt: time, isDeleted: false)
        }
        let unchanged = fragment("keep", "keep", t2)
        for id in ["same", "rewind", "drop"] { a.memory.create(fragment: fragment(id, "old", t2)) }
        a.memory.create(fragment: unchanged)
        a.memory.updateUserProfile(profile: "first")
        let initial = try transfer(from: a, to: b)
        let updated = [fragment("same", "changed", t2), fragment("rewind", "new", t1), unchanged]
        b.memory.replaceSnapshot(fragments: updated, userProfile: "second")
        let result = try transfer(from: b, to: a)
        for item in updated { XCTAssertEqual(a.memory.find(uid: item.uid), item) }
        XCTAssertEqual(a.memory.find(uid: "drop")?.isDeleted, true)
        XCTAssertEqual(a.memory.getUserProfile(), "second")
        func keepVersion(_ payload: String) throws -> NSDictionary {
            let outer = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
            let snapshot = try XCTUnwrap(outer["snapshot"] as? [String: Any])
            let rows = try XCTUnwrap(snapshot["memory_fragments"] as? [[String: Any]])
            return try XCTUnwrap(rows.first { ($0["uid"] as? String) == "keep" }?["ver"] as? NSDictionary)
        }
        XCTAssertEqual(try keepVersion(initial), try keepVersion(result))
        XCTAssertEqual(a.sync.mergeRemotePayload(remotePayload: initial).remoteApplied, 0)
        XCTAssertEqual(b.sync.mergeRemotePayload(remotePayload: result).remoteApplied, 0)
    }

    private func transfer(from source: DeadlinerDatabase, to target: DeadlinerDatabase) throws -> String {
        let outgoing = source.sync.mergeRemotePayload(remotePayload: nil)
        XCTAssertNil(outgoing.failureMessage)
        let incoming = target.sync.mergeRemotePayload(remotePayload: outgoing.payload)
        XCTAssertNil(incoming.failureMessage)
        XCTAssertGreaterThan(incoming.remoteApplied, 0)
        return outgoing.payload
    }

    func testRemoteFileUsesPhoneFormat() async throws {
        _ = try TaskCommands(database: deviceA.database) {}.save(TaskDraft(title: "格式"))
        try await sync(syncA)
        let data = try XCTUnwrap(cloud.data(at: "Deadliner/kmp-changelog-v1.json"), "同步文件路径应与手机相同")
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["formatVersion"] as? Int, 6)
        let snapshot = try XCTUnwrap(json["snapshot"] as? [String: Any])
        XCTAssertEqual(snapshot["format_version"] as? Int, 6)
        // 手机 6.0.0-Beta 的严格解析会拒绝未知字段；以下字段表取自手机 APK（protocol-reference）。
        XCTAssertTrue(Set(json.keys).isSubset(of: ["formatVersion", "snapshot", "changes"]), "\(json.keys)")
        let phoneSnapshotKeys: Set<String> = ["format_version", "version", "categories", "tasks", "focus_sessions", "habits",
                                              "captures", "memory_fragments", "memory_user_profile", "user_profiles"]
        XCTAssertTrue(Set(snapshot.keys).isSubset(of: phoneSnapshotKeys), "\(snapshot.keys)")
        let tasks = try XCTUnwrap(snapshot["tasks"] as? [[String: Any]])
        XCTAssertTrue(tasks.contains { ($0["doc"] as? [String: Any])?["title"] as? String == "格式" })
        XCTAssertEqual(syncA.log.first?.succeeded, true)
    }

    // MARK: - Helpers

    private func sync(_ controller: SyncController) async throws {
        let before = controller.log.count
        controller.syncNow()
        let deadline = Date().addingTimeInterval(10)
        while controller.log.count == before {
            if Date() > deadline { return XCTFail("同步超时") }
            try await _Concurrency.Task.sleep(nanoseconds: 20_000_000)
        }
        // 自动同步可能与手动同步合并；等调度稳定后再检查结果。
        try await _Concurrency.Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(controller.log.first?.succeeded, true, controller.log.first?.message ?? "")
    }
}

/// 设置校验、钥匙串与「检测服务器」。
@MainActor
final class SyncSettingsTests: XCTestCase {
    func testValidation() {
        XCTAssertEqual(SyncSettings(serverURL: "", username: "a", enabled: true).validationError, localizedExpectation("请填写服务器地址", "Enter the server address"))
        XCTAssertEqual(SyncSettings(serverURL: "dav.example.com", username: "a", enabled: true).validationError, localizedExpectation("服务器地址需要以 https:// 开头", "The server address must start with https://"))
        XCTAssertEqual(SyncSettings(serverURL: "https://dav.example.com/dav", username: " ", enabled: true).validationError, localizedExpectation("请填写用户名", "Enter the user name"))
        XCTAssertNil(SyncSettings(serverURL: "https://dav.example.com/dav", username: "me", enabled: true).validationError)
        XCTAssertEqual(SyncSettings(serverURL: " https://dav.example.com/dav ", username: "me", enabled: true).normalizedURL, "https://dav.example.com/dav/")
    }

    func testKeychainRoundTrip() {
        let store = KeychainPasswordStore(service: "com.deadliner.macos.tests.\(UUID().uuidString)")
        defer { store.deletePassword(url: "https://example.test/", username: "me") }
        XCTAssertNil(store.password(url: "https://example.test/", username: "me"))
        XCTAssertTrue(store.setPassword("test-only-1", url: "https://example.test/", username: "me"))
        XCTAssertTrue(store.setPassword("test-only-2", url: "https://example.test/", username: "me"))
        XCTAssertEqual(store.password(url: "https://example.test/", username: "me"), "test-only-2")
    }

    func testInvalidSettingsAreRejectedBeforeReachingCore() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-sync-settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = MacCoreContainer(databaseURL: directory.appendingPathComponent("db"), deviceId: "t")
        defer { container.close() }
        let defaults = UserDefaults(suiteName: "deadliner-sync-settings-\(UUID().uuidString)")!
        let keychain = KeychainPasswordStore(service: "com.deadliner.macos.tests.\(UUID().uuidString)")
        let controller = SyncController(database: container.database, keychain: keychain, defaults: defaults) {}
        XCTAssertThrowsError(try controller.save(SyncSettings(serverURL: "ftp://x", username: "me", enabled: true), password: "p"))
        XCTAssertThrowsError(try controller.save(SyncSettings(serverURL: "https://example.test/", username: "me", enabled: true), password: nil))
        XCTAssertEqual(controller.status, .disabled)
    }

    func testEnablingSyncBacksUpCloudFileFirst() async throws {
        MockDavServer.reset(ignoresIfNoneMatch: true, etagOnHead: false)
        MockDavServer.seed(path: "/dav/Deadliner/kmp-changelog-v1.json", data: Data("{\"formatVersion\":6}".utf8))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockDavServer.self]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-backup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = MacCoreContainer(databaseURL: directory.appendingPathComponent("db"), deviceId: "t")
        defer { container.close() }
        let keychain = KeychainPasswordStore(service: "com.deadliner.macos.tests.\(UUID().uuidString)")
        defer { keychain.deletePassword(url: "https://dav.example.test/dav/", username: "me") }
        let controller = SyncController(
            database: container.database, keychain: keychain,
            defaults: UserDefaults(suiteName: "deadliner-backup-\(UUID().uuidString)")!,
            backupSession: URLSession(configuration: configuration),
            backupDirectory: { directory.appendingPathComponent("backups") }
        ) {}
        defer { controller.stop() }
        try controller.save(SyncSettings(serverURL: "https://dav.example.test/dav/", username: "me", enabled: true), password: "test-only")
        let deadline = Date().addingTimeInterval(5)
        while controller.lastBackup == nil && Date() < deadline { try await _Concurrency.Task.sleep(nanoseconds: 20_000_000) }
        let backup = try XCTUnwrap(controller.lastBackup, "启用同步前应先备份云端文件")
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "{\"formatVersion\":6}")
    }

    func testMissingCloudFileAsksBeforeCreating() async throws {
        MockDavServer.reset(ignoresIfNoneMatch: true, etagOnHead: false)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockDavServer.self]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-confirm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = MacCoreContainer(databaseURL: directory.appendingPathComponent("db"), deviceId: "t")
        defer { container.close() }
        let keychain = KeychainPasswordStore(service: "com.deadliner.macos.tests.\(UUID().uuidString)")
        defer { keychain.deletePassword(url: "https://dav.example.test/dav/", username: "me") }
        let defaults = UserDefaults(suiteName: "deadliner-confirm-\(UUID().uuidString)")!
        let controller = SyncController(database: container.database, keychain: keychain, defaults: defaults,
                                        backupSession: URLSession(configuration: configuration),
                                        backupDirectory: { directory.appendingPathComponent("backups") }) {}
        defer { controller.stop() }

        try controller.save(SyncSettings(serverURL: "https://dav.example.test/dav/", username: "me", enabled: true), password: "test-only")
        let deadline = Date().addingTimeInterval(5)
        while controller.status != .awaitingConfirmation && Date() < deadline { try await _Concurrency.Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(controller.status, .awaitingConfirmation, "云端没有同步文件时不应直接开始同步")
        XCTAssertEqual(controller.remoteFileURL, "https://dav.example.test/dav/Deadliner/kmp-changelog-v1.json")

        XCTAssertTrue(controller.cancelPendingSync(try XCTUnwrap(controller.pendingCreation)))
        XCTAssertEqual(controller.status, .disabled)
        XCTAssertFalse(SyncSettings.load(from: defaults).enabled, "选择先检查地址后应关闭同步")
        XCTAssertFalse(MockDavServer.wroteSyncFile)
    }

    func testProbeAgainstNutstoreLikeServer() async {
        MockDavServer.reset(ignoresIfNoneMatch: true, etagOnHead: false)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockDavServer.self]
        let probe = WebDavProbe(
            settings: SyncSettings(serverURL: "https://dav.example.test/dav/", username: "me", enabled: true),
            password: "test-only", session: URLSession(configuration: configuration)
        )
        let checks = await probe.run()
        let states = Dictionary(uniqueKeysWithValues: checks.map { ($0.id, $0.state) })
        let details = checks.map { "\($0.id): \($0.detail)" }.joined(separator: "; ")
        XCTAssertEqual(states["auth"], .ok, details)
        XCTAssertEqual(states["dir"], .ok)
        XCTAssertEqual(states["write"], .ok)
        XCTAssertEqual(states["createOnly"], .warning)
        XCTAssertEqual(states["etag"], .ok)
        XCTAssertEqual(states["ifMatch"], .ok)
        XCTAssertEqual(states["matchWrite"], .ok)
        XCTAssertEqual(states["syncFile"], .warning, "云端没有同步文件时应提示检查地址")
        XCTAssertFalse(MockDavServer.wroteSyncFile, "检测不应写入同步文件")
    }

    func testProbeReportsWrongPassword() async {
        MockDavServer.reset(ignoresIfNoneMatch: false, etagOnHead: true, rejectAuth: true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockDavServer.self]
        let checks = await WebDavProbe(
            settings: SyncSettings(serverURL: "https://dav.example.test/dav/", username: "me", enabled: true),
            password: "wrong", session: URLSession(configuration: configuration)
        ).run()
        XCTAssertEqual(checks.last?.id, "auth")
        XCTAssertEqual(checks.last?.state, .failed)
    }
}

/// 模拟 WebDAV 服务器（URLProtocol），可以模仿坚果云：HEAD 不返回 ETag、忽略 If-None-Match。
final class MockDavServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) private static var files: [String: (Data, Int)] = [:]
    nonisolated(unsafe) private static var directories: Set<String> = ["/dav"]
    nonisolated(unsafe) private static var ignoresIfNoneMatch = false
    nonisolated(unsafe) private static var etagOnHead = true
    nonisolated(unsafe) private static var rejectAuth = false
    nonisolated(unsafe) private static var version = 0
    nonisolated(unsafe) static var wroteSyncFile = false

    static func seed(path: String, data: Data) {
        version += 1
        files[path] = (data, version)
    }

    static func reset(ignoresIfNoneMatch: Bool, etagOnHead: Bool, rejectAuth: Bool = false) {
        files = [:]
        directories = ["/dav"]
        self.ignoresIfNoneMatch = ignoresIfNoneMatch
        self.etagOnHead = etagOnHead
        self.rejectAuth = rejectAuth
        version = 0
        wroteSyncFile = false
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var path = request.url!.path(percentEncoded: false)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        if path.contains("kmp-changelog"), !["HEAD", "GET", "PROPFIND"].contains(request.httpMethod ?? "GET") { Self.wroteSyncFile = true }
        let (status, headers) = handle(method: request.httpMethod ?? "GET", path: path, body: bodyData())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = (request.httpMethod ?? "GET") == "GET" && (200..<300).contains(status) ? Self.files[path]?.0 ?? Data() : Data()
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func bodyData() -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }

    private func handle(method: String, path: String, body: Data?) -> (Int, [String: String]) {
        if Self.rejectAuth { return (401, [:]) }
        switch method {
        case "PROPFIND":
            return Self.directories.contains(path) || Self.files[path] != nil ? (207, [:]) : (404, [:])
        case "MKCOL":
            Self.directories.insert(path)
            return (201, [:])
        case "PUT":
            let current = Self.files[path]
            if request.value(forHTTPHeaderField: "If-None-Match") == "*", current != nil, !Self.ignoresIfNoneMatch { return (412, [:]) }
            if let match = request.value(forHTTPHeaderField: "If-Match"), match != "\"v\(current?.1 ?? -1)\"" { return (412, [:]) }
            Self.version += 1
            Self.files[path] = (body ?? Data(), Self.version)
            return (current == nil ? 201 : 204, [:])
        case "GET":
            guard let file = Self.files[path] else { return (404, [:]) }
            return (200, ["ETag": "\"v\(file.1)\""])
        case "HEAD":
            guard let file = Self.files[path] else { return (404, [:]) }
            return (200, Self.etagOnHead ? ["ETag": "\"v\(file.1)\""] : [:])
        case "DELETE":
            Self.files[path] = nil
            return (204, [:])
        default:
            return (405, [:])
        }
    }
}
