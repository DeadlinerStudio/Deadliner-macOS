import XCTest
import SQLite3
import Shared
@testable import DeadlinerTestHost

/// 第二步验收：建库 → 写一条任务 → 读出来，并确认写入进入了变更日志（同步的基础）。
@MainActor
final class CoreSmokeTests: XCTestCase {
    private var directory: URL!
    private var container: MacCoreContainer!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deadliner-mac-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        container = MacCoreContainer(
            databaseURL: directory.appendingPathComponent(MacCoreContainer.databaseFileName),
            deviceId: "macos-test-device"
        )
    }

    override func tearDown() async throws {
        container?.close()
        container = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func fixture(_ path: URL, sql: String) throws {
        XCTAssertEqual(path.deletingLastPathComponent().standardizedFileURL, directory.standardizedFileURL)
        var handle: OpaquePointer?
        let opened = sqlite3_open_v2(path.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        defer { sqlite3_close(handle) }
        guard opened == SQLITE_OK, sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    private func fixtureRows(_ url: URL, _ sql: String) throws -> [String] {
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL, directory.standardizedFileURL)
        var handle: OpaquePointer?
        let opened = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(opened, SQLITE_OK)
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_prepare_v2(handle, sql, -1, &stmt, nil), SQLITE_OK)
        var output = [String]()
        var code = sqlite3_step(stmt)
        while code == SQLITE_ROW {
            output.append(String(cString: try XCTUnwrap(sqlite3_column_text(stmt, 0))))
            code = sqlite3_step(stmt)
        }
        XCTAssertEqual(code, SQLITE_DONE)
        return output
    }

    func testSyncPreparationPreservesOfflineChangesWithoutChangingSchemaOrOldVersions() throws {
        let path = container.databaseURL
        let definition = "SELECT sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY name"
        let schema = try fixtureRows(path, definition)
        let t1 = "2026-10-25T02:30:01.000Z"
        let t2 = "2026-10-25T02:30:02.000Z"
        let t3 = "2026-10-25T02:30:03.000Z"
        let t4 = "2026-10-25T02:30:04.000Z"
        container.close()
        // Previous-release database. Its local child and check-in were never exported.
        try fixture(path, sql: """
            INSERT INTO task VALUES ('t','QA','',NULL,NULL,'active',NULL,NULL,0,NULL,'\(t1)','\(t2)',0);
            INSERT INTO task_subtask VALUES ('child','t','checked',1,0,'\(t1)','\(t3)',0);
            INSERT INTO task_subtask VALUES ('old','t','deleted',0,1,'\(t1)','\(t4)',1);
            INSERT INTO habit VALUES ('h','QA',NULL,NULL,NULL,NULL,'WEEKLY_DAYS','2026-10-25',NULL,127,NULL,
                'SCHEDULED_DAY',1,'CHECK_OFF',NULL,1,'ACTIVE',0,NULL,0,'\(t1)','\(t2)',0);
            INSERT INTO habit_record VALUES ('row','h','2026-10-25',1,'COMPLETED','\(t1)','\(t3)',0);
            INSERT INTO category VALUES ('c','QA','flag','#EF4444',0,10,'\(t1)','\(t3)',0);
            INSERT INTO capture_item VALUES ('idea','QA','MANUAL','\(t1)','\(t3)',0,0);
            INSERT INTO user_profile VALUES ('p','user',NULL,'FREE','\(t1)','\(t3)',0);
            INSERT INTO memory_fragment VALUES ('m','QA','QA','\(t1)',1,'\(t3)',0);
            INSERT INTO memory_user_profile VALUES (1,'QA','\(t3)');
            INSERT INTO focus_session VALUES ('s','t','QA','STOPWATCH',NULL,'2026-10-24T10:00:00Z',
                '2026-10-24T10:01:00Z',60,'FOCUS_ONLY','\(t1)','\(t3)',0,'TASK',NULL,NULL,NULL);
            INSERT INTO legacy_v2_version VALUES ('v3/task','t','\(t1)',3,'peer');
            INSERT INTO legacy_v2_version VALUES ('v3/habit','h','\(t1)',5,'peer');
            INSERT INTO legacy_v2_version VALUES ('v3/capture_item','idea','\(t3)',8,'peer');
            INSERT INTO legacy_v2_version VALUES ('v3/user_profile','p','\(t4)',9,'peer');
            INSERT INTO legacy_v2_version VALUES ('task','t','\(t4)',7,'legacy');
            """)
        let identity = "QA München's device"
        container = MacCoreContainer(databaseURL: path, deviceId: identity)
        let query = "SELECT entity_kind || '/' || entity_uid || '/' || ts || '/' || ctr || '/' || dev FROM legacy_v2_version"
        XCTAssertEqual(try fixtureRows(path, query).count, 5, "no synchronization on local launch")
        container.prepareForSync()
        container.prepareForSync()
        let expected = [
            "task/t/\(t4)/7/legacy", "v3/user_profile/p/\(t4)/9/peer", "v3/capture_item/idea/\(t3)/8/peer",
            "v3/task/t/\(t4)/0/\(identity)", "v3/habit/h/\(t3)/0/\(identity)",
            "v3/focus_session/s/\(t3)/0/\(identity)", "v3/memory_user_profile/singleton/\(t3)/0/\(identity)",
            "v3/category/c/\(t3)/0/\(identity)", "v3/memory_fragment/m/\(t3)/0/\(identity)"
        ]
        XCTAssertEqual(try fixtureRows(path, query).sorted(), expected.sorted())
        XCTAssertEqual(try fixtureRows(path, "SELECT count(*) FROM changelog"), ["0"])
        XCTAssertEqual(try fixtureRows(path, definition), schema)
        container.close()
        XCTAssertEqual(try fixtureRows(path, definition), schema)
        XCTAssertEqual(try fixtureRows(path, "PRAGMA integrity_check"), ["ok"])
        XCTAssertTrue(try fixtureRows(path, "PRAGMA foreign_key_check").isEmpty)
        container = MacCoreContainer(databaseURL: path, deviceId: "second-device")
        container.prepareForSync()
        XCTAssertEqual(try fixtureRows(path, query).sorted(), expected.sorted())
    }

    func testRestoreMissingPresetAfterBackupBeforeAndAfterSyncStarts() throws {
        let path = container.databaseURL
        let definition = "SELECT sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY name"
        let schema = try fixtureRows(path, definition)
        let query = """
            SELECT entity_uid || '/' || ts || '/' || ctr || '/' || dev FROM legacy_v2_version
             WHERE entity_kind = 'v3/category' ORDER BY entity_uid
            """
        let ids = container.database.categories.list().filter(\.isPreset).map(\.uid).sorted()
        XCTAssertGreaterThan(ids.count, 2)
        // Simulate a backup that has lost two rows but still knows the first remote version.
        let first = try XCTUnwrap(ids.first)
        let second = try XCTUnwrap(ids.dropFirst().first)
        let stamp = "2099-12-30T12:15:00.123Z"
        container.close()
        try fixture(path, sql: """
            DELETE FROM category WHERE uid IN ('\(first)','\(second)');
            INSERT INTO legacy_v2_version VALUES ('v3/category','\(first)','\(stamp)',4,'peer');
            """)
        container = MacCoreContainer(databaseURL: path, deviceId: "local")
        let commands = CategoryCommands(database: container.database) {}
        commands.restorePresets()
        let existing = "\(first)/\(stamp)/5/local"
        XCTAssertEqual(try fixtureRows(path, query), [existing])
        let secondTime = try XCTUnwrap(container.database.categories.find(uid: second)).updatedAt
        container.prepareForSync()
        let both = [existing, "\(second)/\(secondTime)/0/local"]
        XCTAssertEqual(try fixtureRows(path, query), both)
        commands.restorePresets()
        XCTAssertEqual(try fixtureRows(path, query), both)
        XCTAssertEqual(try fixtureRows(path, definition), schema)
        XCTAssertEqual(try fixtureRows(path, "PRAGMA integrity_check"), ["ok"])
        XCTAssertTrue(try fixtureRows(path, "PRAGMA foreign_key_check").isEmpty)
    }

    func testVersionCounterCannotOverflowAndResetsOnNextClockTick() throws {
        let path = container.databaseURL
        let first = "2026-10-25T02:30:01.000Z"
        let next = "2026-10-25T02:30:01.001Z"
        func idea(_ body: String, _ stamp: String) -> CaptureItem {
            CaptureItem(uid: "qa", text: body, source: .manual, createdAt: first, updatedAt: stamp,
                        isConsumed: false, isDeleted: false)
        }
        container.database.captures.create(item: idea("old", first))
        container.close()
        try fixture(path, sql: "INSERT INTO legacy_v2_version VALUES ('v3/capture_item','qa','\(first)',2147483647,'peer')")
        container = MacCoreContainer(databaseURL: path, deviceId: "local")
        container.prepareForSync()
        let query = """
            SELECT ts || '/' || ctr || '/' || dev FROM legacy_v2_version
            WHERE entity_kind='v3/capture_item' AND entity_uid='qa'
            """
        container.database.captures.update(item: idea("same", first))
        XCTAssertEqual(try fixtureRows(path, query), ["\(first)/2147483647/peer"])
        container.database.captures.update(item: idea("next", next))
        XCTAssertEqual(try fixtureRows(path, query), ["\(next)/0/local"])
        XCTAssertTrue(try fixtureRows(path, "PRAGMA foreign_key_check").isEmpty)
    }

    func testStartupAcceptsFirstLaunchAndExistingLiveWAL() throws {
        let path = directory.appendingPathComponent("first.db")
        try MacCoreContainer.validateForStartup(path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
        _ = try TaskCommands(database: container.database, writes: container.writes) {}.save(TaskDraft(title: "live"))
        try MacCoreContainer.validateForStartup(container.databaseURL)
        XCTAssertEqual(container.database.tasks.list().map(\.title), ["live"])
    }

    func testStartupPreservesInaccessibleCorruptUnrelatedAndNewerFiles() throws {
        for (index, bytes) in [Data(), Data("not a database".utf8), Data(repeating: 0x7f, count: 512)].enumerated() {
            let path = directory.appendingPathComponent("broken-\(index).db")
            try bytes.write(to: path)
            XCTAssertThrowsError(try MacCoreContainer.validateForStartup(path))
            XCTAssertEqual(try Data(contentsOf: path), bytes)
        }
        let missing = directory.appendingPathComponent("orphan.db")
        try Data("staged".utf8).write(to: directory.appendingPathComponent("orphan.db-wal"))
        XCTAssertThrowsError(try MacCoreContainer.validateForStartup(missing))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
        XCTAssertThrowsError(try MacCoreContainer.validateForStartup(directory))
        for (version, expected) in [(9, MacCoreContainer.StartupFailure.invalid), (10_000, .newer)] {
            let path = directory.appendingPathComponent("unknown-\(version).db")
            try fixture(path, sql: "CREATE TABLE unrelated (id INTEGER); PRAGMA user_version=\(version);")
            let bytes = try Data(contentsOf: path)
            XCTAssertThrowsError(try MacCoreContainer.validateForStartup(path)) {
                XCTAssertEqual($0 as? MacCoreContainer.StartupFailure, expected)
            }
            XCTAssertEqual(try Data(contentsOf: path), bytes)
        }
    }

    func testStartupRejectsReadOnlyParentForWritableFile() throws {
        let path = container.databaseURL
        container.close()
        try fixture(path, sql: "PRAGMA journal_mode=DELETE;")
        let bytes = try Data(contentsOf: path)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        XCTAssertTrue(fm.isWritableFile(atPath: path.path))
        XCTAssertFalse(fm.isWritableFile(atPath: directory.path))
        XCTAssertThrowsError(try MacCoreContainer.validateForStartup(path)) {
            XCTAssertEqual($0 as? MacCoreContainer.StartupFailure, .unreadable)
        }
        XCTAssertEqual(try Data(contentsOf: path), bytes)
    }

    func testStartupDetectsMissingColumnsWithoutMutatingCurrentOrOlderFiles() throws {
        let path = container.databaseURL
        container.close()
        try fixture(path, sql: "PRAGMA journal_mode=DELETE;")
        for (index, sql) in [
            "ALTER TABLE task RENAME COLUMN title TO qa_missing_title;",
            "ALTER TABLE habit_record RENAME COLUMN count TO qa_missing_count;",
            "ALTER TABLE ai_session RENAME COLUMN payload TO qa_missing_payload;",
            "ALTER TABLE task RENAME COLUMN note TO qa_missing_note; DROP TABLE ai_session; DROP TABLE ai_execution_receipt; PRAGMA user_version=8;",
            "PRAGMA user_version=8;"
        ].enumerated() {
            let copy = directory.appendingPathComponent("invalid-\(index).db")
            try FileManager.default.copyItem(at: path, to: copy)
            try fixture(copy, sql: sql)
            let bytes = try Data(contentsOf: copy)
            XCTAssertThrowsError(try MacCoreContainer.validateForStartup(copy), sql) {
                XCTAssertEqual($0 as? MacCoreContainer.StartupFailure, .invalid)
            }
            XCTAssertEqual(try Data(contentsOf: copy), bytes)
        }
        try MacCoreContainer.validateForStartup(path)
    }

    func testUpgradeFromV8PreservesTaskAndCanReopen() throws {
        let path = container.databaseURL
        let uid = try TaskCommands(database: container.database, writes: container.writes) {}.save(TaskDraft(title: "pre-upgrade", note: "seed"))
        container.close()
        // The entire 8→9 Core migration adds these two empty tables. Recreate its input in this test's fresh database.
        try fixture(path, sql: "DROP TABLE ai_session; DROP TABLE ai_execution_receipt; PRAGMA user_version=8;")
        try MacCoreContainer.validateForStartup(path)
        container = MacCoreContainer(databaseURL: path, deviceId: "macos-test-device")
        XCTAssertEqual(container.database.tasks.find(uid: uid)?.note, "seed")
        container.database.memory.saveSession(sessionId: "qa", payload: "migrated")
        container.close()
        try MacCoreContainer.validateForStartup(path)
        container = MacCoreContainer(databaseURL: path, deviceId: "macos-test-device")
        XCTAssertEqual(container.database.tasks.find(uid: uid)?.title, "pre-upgrade")
        XCTAssertEqual(container.database.memory.readSession(sessionId: "qa"), "migrated")
    }

    func testCreateAndReadTask() throws {
        let now = Self.timestamp()
        let uid = UUID().uuidString.lowercased()
        let task = Task_(
            uid: uid, title: "冒烟测试任务", note: "备注", startAt: nil, dueAt: nil,
            state: TaskState.active, completedAt: nil, categoryUid: nil, isStarred: true,
            calendarEventId: nil, createdAt: now, updatedAt: now, isDeleted: false, subtasks: []
        )
        let tasks = container.database.tasks
        let pendingBefore = container.database.changeLog.pending().count

        tasks.create(task: task)

        let loaded = try XCTUnwrap(tasks.find(uid: uid))
        XCTAssertEqual(loaded.title, "冒烟测试任务")
        XCTAssertEqual(loaded.note, "备注")
        XCTAssertTrue(loaded.isStarred)
        XCTAssertEqual(loaded.state, TaskState.active)
        XCTAssertTrue(tasks.list().contains { $0.uid == uid })
        XCTAssertGreaterThan(container.database.changeLog.pending().count, pendingBefore)
    }

    func testDataSurvivesReopen() throws {
        let now = Self.timestamp()
        let uid = UUID().uuidString.lowercased()
        container.database.tasks.create(task: Task_(
            uid: uid, title: "重新打开", note: "", startAt: nil, dueAt: nil,
            state: TaskState.active, completedAt: nil, categoryUid: nil, isStarred: false,
            calendarEventId: nil, createdAt: now, updatedAt: now, isDeleted: false, subtasks: []
        ))
        let url = container.databaseURL
        container.close()

        container = MacCoreContainer(databaseURL: url, deviceId: "macos-test-device")
        XCTAssertEqual(container.database.tasks.find(uid: uid)?.title, "重新打开")
    }

    func testCoreVersionIsEmbedded() {
        XCTAssertTrue(MacCoreContainer.coreVersion.hasPrefix("DeadlinerCore-"))
    }

    /// 与 Core 的 `Clock.System.now().toString()` 相同的 ISO-8601 UTC 格式。
    private static func timestamp() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date())
    }
}
