import Foundation
import SQLite3
import Shared

/// 应用唯一的 Core 容器（对应 Core iOS 迁移指南中的 composition root）。
///
/// 数据库与业务规则由 DeadlinerCore 负责。宿主负责路径、设备标识、启动校验、
/// 写入事务、固定版本的快照兼容保护和生命周期结束时的关闭。
@MainActor
final class MacCoreContainer {
    /// Core 固定使用的数据库文件名，与旧版 Mac 数据完全隔离。
    static let databaseFileName = "deadliner_new_era.db"

    let database: DeadlinerDatabase
    let writes: CoreWriteScope
    let databaseURL: URL
    private var isClosed = false
    private let driver: any RuntimeSqlDriver
    private var protectedForSync = false

    init(databaseURL: URL, deviceId: String) {
        self.databaseURL = databaseURL
        let factory = MacosDatabaseDriverFactory(databasePath: databaseURL.path, deviceId: deviceId)
        let driver = factory.createDriver()
        self.driver = driver
        database = DeadlinerDatabase.companion.create(factory: ExistingDriver(driver))
        writes = CoreWriteScope(driver: driver)
        // Observe local edits that occur before the first reconnect. This installs only
        // connection-local objects. No synchronization, backfill, or network activity on open.
        writes.perform {
            // Zero freed pages too, so cleared Lifi chats do not remain in the file. Apple's SQLite only
            // overwrites pages still in use. The setting belongs to the connection, like the triggers below.
            _ = driver.executeQuery(identifier: nil, sql: "PRAGMA secure_delete = ON", mapper: { $0.next() }, parameters: 0, binders: nil)
            SnapshotWriteProtection.observeLocalEdits(on: driver, deviceId: deviceId)
        }
    }

    /// 正式运行时的容器：数据库放在本应用的 Application Support 目录下。
    static func makeDefault() throws -> MacCoreContainer {
        let directory = try AppPaths.applicationSupportDirectory()
        let url = directory.appendingPathComponent(databaseFileName)
        try validateForStartup(url)
        return MacCoreContainer(databaseURL: url, deviceId: DeviceIdentity.current())
    }

    enum StartupFailure: LocalizedError, Equatable {
        case unreadable, invalid, newer

        var errorDescription: String? {
            switch self {
            case .unreadable: String(localized: "无法访问数据库。请检查文件权限和可用空间，退出后重试。")
            case .invalid: String(localized: "数据库不完整或已损坏。原文件已保留，请先备份整个数据目录。")
            case .newer: String(localized: "数据库来自较新版本。请使用相同或更新版本的应用打开，原文件已保留。")
            }
        }
    }

    /// The nonthrowing Kotlin/Native factory cannot report malformed or newer SQLite files to Swift.
    /// Check existing files read-only before invoking Core. Schema creation and migration stay in Core.
    static func validateForStartup(_ url: URL) throws {
        let manager = FileManager.default
        // SQLite needs the parent for its journal and WAL even if the existing file is writable.
        guard manager.isWritableFile(atPath: url.deletingLastPathComponent().path) else { throw StartupFailure.unreadable }
        let info: [FileAttributeKey: Any]
        do { info = try manager.attributesOfItem(atPath: url.path) }
        catch CocoaError.fileReadNoSuchFile {
            if manager.fileExists(atPath: url.path + "-wal") || manager.fileExists(atPath: url.path + "-journal") {
                throw StartupFailure.invalid
            }
            return
        } catch { throw StartupFailure.unreadable }
        guard info[.type] as? FileAttributeType == .typeRegular, manager.isWritableFile(atPath: url.path) else {
            throw StartupFailure.unreadable
        }
        guard let size = info[.size] as? NSNumber, size.int64Value > 0 else { throw StartupFailure.invalid }
        var handle: OpaquePointer?
        let opened = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil)
        defer { sqlite3_close(handle) }
        guard opened == SQLITE_OK, let handle else { throw StartupFailure.unreadable }
        sqlite3_busy_timeout(handle, 400)
        func scalar(_ sql: String) throws -> String {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            let prepared = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
            let result = prepared == SQLITE_OK ? sqlite3_step(statement) : prepared
            guard result == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else {
                if [SQLITE_BUSY, SQLITE_LOCKED, SQLITE_CANTOPEN, SQLITE_IOERR].contains(result) {
                    throw StartupFailure.unreadable
                }
                throw StartupFailure.invalid
            }
            return String(cString: text)
        }
        let current = AppDatabaseCompanion.shared.Schema.version
        guard let version = Int64(try scalar("PRAGMA user_version")), version > 0 else { throw StartupFailure.invalid }
        guard version <= current else { throw StartupFailure.newer }
        guard try scalar("PRAGMA quick_check(1)") == "ok" else { throw StartupFailure.invalid }
        // quick_check verifies SQLite pages, not Core's projected columns. These are the fields
        // in migrations/1.db and 1.sqm…8.sqm. Require only the fields in the incoming version,
        // ignoring extra unrelated columns. Reject colliding tables before a CREATE migration.
        let tables: [(since: Int64, name: String, columns: String)] = [
            (1, "capture_item", "uid text source created_at updated_at is_consumed is_deleted"),
            (1, "category", "uid name icon_key color_hex is_preset sort_order created_at updated_at is_deleted"),
            (1, "changelog", "id table_name record_id operation changed_fields client_timestamp server_timestamp device_id synced"),
            (1, "habit_record", "uid habit_uid occurred_on count status created_at updated_at is_deleted"),
            (1, "memory_fragment", "uid content category created_at importance updated_at is_deleted"),
            (1, "task", "uid title note start_at due_at state completed_at category_uid is_starred calendar_event_id created_at updated_at is_deleted"),
            (1, "task_subtask", "uid task_uid content is_completed sort_order created_at updated_at is_deleted"),
            (1, "user_profile", "uid nickname avatar_file_name tier created_at updated_at is_deleted"),
            (2, "legacy_v2_version", "entity_kind entity_uid ts ctr dev"),
            (3, "conversation_turn", "id role content created_at"),
            (4, "memory_user_profile", "singleton_id content updated_at"),
            (5, "migration_diagnostic", "diagnostic_key diagnostic_value recorded_at"),
            (6, "server_sync_scope", "scope_id cursor updated_at"),
            (6, "server_sync_entity_state", "scope_id entity_kind entity_uid server_change_id client_version_ts client_version_ctr client_version_dev"),
            (6, "server_sync_outbox", "scope_id mutation_id entity_kind entity_uid action base_change_id client_version_ts client_version_ctr client_version_dev payload_json created_at attempt_count last_error"),
            (7, "focus_session", "uid task_uid task_title_snapshot mode planned_duration_seconds started_at ended_at duration_seconds completion_kind created_at updated_at is_deleted" + (version >= 8 ? " target_kind habit_uid habit_occurred_on habit_recorded_amount" : "")),
            (7, "active_focus_timer", "singleton_id session_uid task_uid task_title_snapshot mode planned_duration_seconds state started_at running_segment_started_at accumulated_seconds updated_at" + (version >= 8 ? " target_kind habit_uid habit_occurred_on" : "")),
            (9, "ai_session", "session_id payload"),
            (9, "ai_execution_receipt", "action_id tool_name arguments payload"),
            (1, "habit", version < 5
                ? "uid name description color icon_key category_uid period times_per_period goal_type total_target status sort_order reminder_local_time reminder_enabled created_at updated_at is_deleted"
                : "uid name description color icon_key category_uid schedule_kind schedule_start_on schedule_end_on schedule_weekdays_mask schedule_algorithm_key goal_window goal_target_count tracking_mode tracking_unit tracking_default_increment status sort_order reminder_local_time reminder_enabled created_at updated_at is_deleted"),
        ]
        for table in tables {
            if version < table.since {
                guard try scalar("SELECT count(*) FROM sqlite_master WHERE name='\(table.name)'") == "0" else {
                    throw StartupFailure.invalid
                }
                continue
            }
            let columns = try scalar("""
                SELECT group_concat(name, ' ') FROM pragma_table_info('\(table.name)')
                WHERE EXISTS (SELECT 1 FROM sqlite_master WHERE type='table' AND name='\(table.name)')
                """)
            guard Set(columns.split(separator: " ")).isSuperset(of: table.columns.split(separator: " ")) else {
                throw StartupFailure.invalid
            }
        }
        if version < 5 {
            // The v4→5 migration explicitly drops both indexes and the old schedule table.
            guard try scalar("""
                SELECT count(*) FROM sqlite_master WHERE (type='table' AND name='habit_schedule_item')
                OR (type='index' AND name IN ('idx_habit_schedule_habit', 'idx_habit_category'))
                """) == "3" else { throw StartupFailure.invalid }
        }
    }

    /// 链接进来的 Core 版本，例如 `DeadlinerCore-xxxxxx-mac/apple-bridges@…`。
    static var coreVersion: String { DeadlinerCoreVersion.shared.value }

    /// Only after backup and account approval, before admitting any sync work.
    func prepareForSync() {
        guard !isClosed, !protectedForSync else { return }
        writes.perform { [driver] in
            SnapshotWriteProtection.activate(on: driver)
        }
        protectedForSync = true
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        database.close()
    }
}

/// Compatibility with the pinned schema-9 snapshot writer. Keep the two invariants local to
/// Core's own writer connection. SQLDelight Native uses one writer for all transactions.
/// No trigger, index or table definition is persisted. Revisit when upgrading the Core package.
@MainActor
private enum SnapshotWriteProtection {
    static let resources: [(table: String, kind: String, key: String)] = [
        ("task", "task", "uid"), ("task_subtask", "task", "task_uid"),
        ("habit", "habit", "uid"), ("habit_record", "habit", "habit_uid"),
        ("category", "category", "uid"), ("focus_session", "focus_session", "uid"),
        ("capture_item", "capture_item", "uid"), ("user_profile", "user_profile", "uid"),
        ("memory_fragment", "memory_fragment", "uid"), ("memory_user_profile", "memory_user_profile", "")
    ]

    static func observeLocalEdits(on driver: any RuntimeSqlDriver, deviceId: String) {
        guard AppDatabaseCompanion.shared.Schema.version == 9 else { return }
        func run(_ sql: String) {
            _ = driver.execute(identifier: nil, sql: sql, parameters: 0, binders: nil)
        }

        // SnapshotV3Store saves the version of a local edit only on *export*. A merge reads
        // the previous version first. Maintain the same (ts, 0, device) on a strict advance,
        // including child timestamps. Never infer a new user operation from a historical log.
        run("CREATE TEMP TABLE IF NOT EXISTS dl_sync_device (id INTEGER PRIMARY KEY, dev TEXT NOT NULL, active INTEGER NOT NULL)")
        _ = driver.execute(identifier: nil, sql: "INSERT OR REPLACE INTO dl_sync_device VALUES (1, ?, 0)",
                           parameters: 1) { $0.bindString(index: 0, string: deviceId) }

        // A task changeset logs its parent after saving every child. Check-ins also occur
        // independently. Until synchronization is approved, touch already-versioned rows only.
        for (table, kind, key) in resources {
            guard table != "task_subtask", !key.isEmpty else { continue }
            let stamp = table == "task"
                ? "max(r.updated_at, coalesce((SELECT max(updated_at) FROM task_subtask WHERE task_uid = r.uid), ''))"
                : "r.updated_at"
            // Only a new local operation can advance a tied clock. Reading history, restoring a
            // backup or ingesting a peer version never increments its counter. A clock rollback
            // retains the previous timestamp. Never wrap the wire format's signed Int counter.
            run("""
                CREATE TEMP TRIGGER IF NOT EXISTS dl_\(table)_local AFTER INSERT ON main.changelog
                WHEN NEW.synced = 0 AND NEW.table_name = '\(table)'
                BEGIN
                    INSERT OR REPLACE INTO legacy_v2_version (entity_kind, entity_uid, ts, ctr, dev)
                    SELECT 'v3/\(kind)', r.\(key),
                           CASE WHEN v.ts >= \(stamp) THEN v.ts ELSE \(stamp) END,
                           CASE WHEN v.ts >= \(stamp) THEN v.ctr + 1 ELSE 0 END,
                           (SELECT dev FROM dl_sync_device WHERE id=1)
                      FROM \(table) r LEFT JOIN legacy_v2_version v
                        ON v.entity_kind = 'v3/\(kind)' AND v.entity_uid = r.\(key)
                     WHERE r.uid = NEW.record_id AND r.updated_at <> ''
                       AND (v.ts IS NOT NULL OR (SELECT active FROM dl_sync_device WHERE id=1) = 1)
                       AND (v.ts IS NULL OR v.ts < \(stamp) OR v.ctr < 2147483647);
                END
                """)
        }

        // A preset restore bypasses the changelog. A batch memory replacement also
        // retires every fragment before reactivating the ones the user kept. Update the
        // version only for an actual restore or a changed fragment, never for a replay of
        // an unchanged row. When applying an accepted peer version Core writes it last.
        func advance(_ table: String, on event: String, when predicate: String) {
            run("""
                CREATE TEMP TRIGGER IF NOT EXISTS dl_\(table)_\(event) AFTER \(event) ON main.\(table)
                WHEN \(predicate)
                BEGIN
                    UPDATE legacy_v2_version
                       SET ts = max(ts, NEW.updated_at),
                           ctr = CASE WHEN ts >= NEW.updated_at THEN ctr + 1 ELSE 0 END,
                           dev = (SELECT dev FROM dl_sync_device WHERE id=1)
                     WHERE entity_kind = 'v3/\(table)' AND entity_uid = NEW.uid
                       AND (ts < NEW.updated_at OR ctr < 2147483647);
                    INSERT INTO legacy_v2_version (entity_kind, entity_uid, ts, ctr, dev)
                    SELECT 'v3/\(table)', NEW.uid, NEW.updated_at, 0, dev FROM dl_sync_device
                     WHERE id=1 AND active=1 AND NOT EXISTS (
                         SELECT 1 FROM legacy_v2_version
                         WHERE entity_kind = 'v3/\(table)' AND entity_uid = NEW.uid);
                END
                """)
        }
        let restored = "OLD.is_deleted = 1 AND OLD.uid = NEW.uid AND NEW.is_deleted = 0"
        let preset = "NEW.is_preset = 1 AND NEW.is_deleted = 0 AND NEW.updated_at > '1970-01-01T00:00:00Z'"
        advance("category", on: "UPDATE", when: "\(restored) AND \(preset)")
        advance("category", on: "INSERT", when: preset)
        advance("memory_fragment", on: "UPDATE", when: """
            \(restored) AND NEW.updated_at <> ''
            AND (OLD.content IS NOT NEW.content OR OLD.category IS NOT NEW.category OR OLD.importance IS NOT NEW.importance)
            """)

        // The memory profile has no changelog. INSERT OR REPLACE is the only writer.
        // On accepted peer writes Core always saves the exact incoming version last.
        run("""
            CREATE TEMP TRIGGER IF NOT EXISTS dl_profile_change BEFORE INSERT ON main.memory_user_profile
            WHEN EXISTS (SELECT 1 FROM memory_user_profile p
                         WHERE p.singleton_id = NEW.singleton_id AND p.content <> NEW.content)
            BEGIN
                UPDATE legacy_v2_version SET ctr = ctr + 1, dev = (SELECT dev FROM dl_sync_device WHERE id=1)
                 WHERE entity_kind = 'v3/memory_user_profile' AND entity_uid = 'singleton'
                   AND ts >= NEW.updated_at AND ctr < 2147483647;
            END
            """)
    }

    static func activate(on driver: any RuntimeSqlDriver) {
        guard AppDatabaseCompanion.shared.Schema.version == 9 else { return }
        func run(_ sql: String) {
            _ = driver.execute(identifier: nil, sql: sql, parameters: 0, binders: nil)
        }
        run("UPDATE dl_sync_device SET active=1 WHERE id=1")
        for (table, kind, key) in resources {
            // Identifiers above are constants. Device identity is a bound parameter.
            func refresh(_ row: String, from: String = "") -> String {
                let uid = key.isEmpty ? "'singleton'" : "\(row).\(key)"
                let stamp = "\(row).updated_at"
                let eligible = table == "category" ? "\(stamp) > '1970-01-01T00:00:00Z'" : "\(stamp) <> ''"
                return """
                INSERT OR REPLACE INTO legacy_v2_version (entity_kind, entity_uid, ts, ctr, dev)
                SELECT 'v3/\(kind)', \(uid), \(stamp), 0, (SELECT dev FROM dl_sync_device WHERE id=1) \(from)
                 WHERE \(eligible) AND NOT EXISTS (
                     SELECT 1 FROM legacy_v2_version v
                     WHERE v.entity_kind = 'v3/\(kind)' AND v.entity_uid = \(uid) AND v.ts >= \(stamp))
                """
            }
            // Bring forward edits left offline by an earlier release. For children, consider the
            // latest timestamp for that parent only. Include already deleted children, as Core does.
            let rows = table == kind ? table : "(SELECT \(key), max(updated_at) AS updated_at FROM \(table) GROUP BY \(key))"
            run(refresh("r", from: "FROM \(rows) AS r"))
            // MemoryRepository.replaceSnapshot rewrites the fragments without local log
            // entries, then writes or clears the profile. Take only the final fragment set,
            // never the intermediate soft deletes of entries that the batch restores.
            if table == "memory_fragment" {
                for event in ["INSERT", "DELETE"] {
                    run("""
                        CREATE TEMP TRIGGER IF NOT EXISTS dl_memory_\(event) AFTER \(event) ON main.memory_user_profile
                        BEGIN
                            \(refresh("f", from: "FROM memory_fragment AS f"));
                        END
                        """)
                }
            } else if table == "memory_user_profile" {
                run("""
                    CREATE TEMP TRIGGER IF NOT EXISTS dl_profile_add AFTER INSERT ON main.memory_user_profile
                    BEGIN
                        \(refresh("NEW"));
                    END
                    """)
            }
        }

        // A remote tombstone has no document. Only mirror this exact transition to the active
        // children of this parent. The local delete path already retired its children, so that
        // path and repeated remote messages leave their timestamps and changelog untouched.
        for (parent, child, key) in [("task", "task_subtask", "task_uid"), ("habit", "habit_record", "habit_uid")] {
            run("""
                CREATE TEMP TRIGGER IF NOT EXISTS dl_\(parent)_children AFTER UPDATE OF is_deleted ON main.\(parent)
                WHEN OLD.is_deleted = 0 AND NEW.is_deleted = 1 AND OLD.uid = NEW.uid
                BEGIN
                    UPDATE \(child) SET updated_at = NEW.updated_at, is_deleted = 1
                     WHERE \(key) = NEW.uid AND is_deleted = 0
                       AND \(utcKey("updated_at")) <= \(utcKey("NEW.updated_at"));
                END
                """)
        }
    }

    /// Match CoreDates' legacy offsets, without dropping the nanoseconds a floating-point
    /// julianday would lose. Malformed stamps produce NULL, so deletion cannot match them.
    /// The argument is one of two constant column references. No input is interpolated.
    private static func utcKey(_ column: String) -> String {
        """
        (WITH raw(v) AS (SELECT \(column) WHERE length(\(column)) BETWEEN 20 AND 35),
        suffix AS (
            SELECT v, substr(v,1,19) AS wall,
              CASE WHEN v GLOB '*Z' THEN 1
                   WHEN v GLOB '*[+-][0-9][0-9]' THEN 3
                   WHEN v GLOB '*[+-][0-9][0-9][0-5][0-9]' THEN 5
                   WHEN v GLOB '*[+-][0-9][0-9]:[0-5][0-9]' THEN 6 END AS n
            FROM raw
        ), parts AS (
            SELECT wall, substr(v,20,length(v)-19-n) AS frac,
                CASE n WHEN 1 THEN '+0000' WHEN 3 THEN substr(v,-3)||'00'
                    ELSE replace(substr(v,-n),':','') END AS zone
            FROM suffix WHERE n IS NOT NULL AND length(v)>=19+n
        ), checked AS (
            SELECT wall, substr(substr(frac,2)||'000000000',1,9) AS ns,
                (substr(zone,2,2)*60 + substr(zone,4,2)) *
                CASE substr(zone,1,1) WHEN '+' THEN -1 ELSE 1 END AS minutes
            FROM parts
            WHERE substr(zone,2) <= '1800' AND substr(wall,1,4) <> '0000'
              AND (frac='' OR (length(frac) BETWEEN 2 AND 10 AND substr(frac,1,1)='.'
                               AND substr(frac,2) NOT GLOB '*[^0-9]*'))
              AND (strftime('%Y-%m-%dT%H:%M:%S',wall,'+0 seconds') = wall
                   OR (substr(wall,11)='T24:00:00' AND substr(frac,2) NOT GLOB '*[^0]*'
                       AND date(substr(wall,1,10),'+0 days')=substr(wall,1,10)))
        )
        SELECT strftime('%Y-%m-%dT%H:%M:%S',wall,minutes||' minutes')||ns FROM checked)
        """
    }
}

/// Use one SQLDelight driver. DeadlinerDatabase remains its only lifecycle owner.
private final class ExistingDriver: DatabaseDriverFactory {
    private let driver: any RuntimeSqlDriver
    init(_ driver: any RuntimeSqlDriver) { self.driver = driver }
    func createDriver() -> any RuntimeSqlDriver { driver }
}

/// Keep read/compare/write on the same connection as Core. Only synchronous operations belong here.
/// All mutations still go through Core repositories, so change logs and sync signals are preserved.
@MainActor
final class CoreWriteScope {
    private let queries: (any AppDatabase)?
    private var inTransaction = false
    private var notifications: [() -> Void] = []

    /// Detached command tests can also exercise the underlying repositories without an outer scope.
    init(driver: (any RuntimeSqlDriver)? = nil) {
        queries = driver.map { AppDatabaseCompanion.shared.invoke(driver: $0) }
    }

    var activeTimer: SelectActive? {
        queries?.activeFocusTimerQueries.selectActive().executeAsOneOrNull()
    }

    func perform<T>(_ action: @escaping () -> T) -> T {
        guard let queries, !inTransaction else { return action() }
        // Kotlin/Native can retain the Objective-C block until its next GC cycle. Release Swift
        // captures immediately after use. This is intentionally a real escaping closure.
        var body: (() -> T)? = action
        var value: T?
        inTransaction = true
        queries.transaction(noEnclosing: false) { _ in
            guard let run = body else { return }
            body = nil
            value = .some(run())
        }
        inTransaction = false
        let pending = notifications
        notifications.removeAll()
        pending.forEach { $0() }
        // SQLDelight calls the body before returning. T itself may be Optional.none.
        guard case let .some(result) = value else { preconditionFailure("Missing SQLDelight result") }
        value = nil
        return result
    }

    /// The caller validates first and submits a single repository command. No Swift error crosses Kotlin.
    func checked<T>(_ action: @escaping () throws -> T) throws -> T {
        try perform { Result(catching: action) }.get()
    }

    func afterWrite(_ notify: @escaping () -> Void) {
        if inTransaction { notifications.append(notify) } else { notify() }
    }
}
