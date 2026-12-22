import XCTest
import Shared
@testable import DeadlinerTestHost

@MainActor
final class ReleaseDataTests: XCTestCase {
    private var directory: URL!
    private var container: MacCoreContainer!
    private var database: DeadlinerDatabase { container.database }
    private var tasks: TaskCommands { TaskCommands(database: database, writes: container.writes) {} }
    private var habits: HabitCommands { HabitCommands(database: database, writes: container.writes) {} }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        container = MacCoreContainer(databaseURL: directory.appendingPathComponent("qa.db"), deviceId: "release-tests")
    }

    override func tearDown() async throws {
        container?.close()
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    func testOlderTaskEditorDoesNotClearNewlyPopulatedOptionalFields() throws {
        let uid = try tasks.save(TaskDraft(title: "x"))
        var stale = try XCTUnwrap(tasks.draft(for: uid))
        var concurrent = stale
        let cat = try CategoryCommands(database: database) {}.create(name: "synthetic", iconKey: "book", colorHex: "#6366F1")
        concurrent.startAt = Date(timeIntervalSince1970: 1_800_000_000)
        concurrent.dueAt = Date(timeIntervalSince1970: 1_800_003_600)
        concurrent.categoryId = cat
        try tasks.save(concurrent)
        stale.note = "local"
        try tasks.save(stale)
        let result = try XCTUnwrap(tasks.draft(for: uid))
        XCTAssertEqual(result.startAt, concurrent.startAt)
        XCTAssertEqual(result.dueAt, concurrent.dueAt)
        XCTAssertEqual(result.categoryId, cat)
        XCTAssertEqual(result.note, "local")
    }

    func testSubtaskTextAndCompletionChangesMergeIndependently() throws {
        let uid = try tasks.save(TaskDraft(title: "test", subtasks: [.init(id: "qa-child", content: "a", isCompleted: false)]))
        var left = try XCTUnwrap(tasks.draft(for: uid))
        var right = left
        left.subtasks[0].isCompleted = true
        right.subtasks[0].content = "new text"
        try tasks.save(left)
        try tasks.save(right)
        var merged = try XCTUnwrap(tasks.draft(for: uid))
        XCTAssertEqual(merged.subtasks.first?.content, "new text")
        XCTAssertEqual(merged.subtasks.first?.isCompleted, true)
        var fresh = merged
        fresh.subtasks[0].content = "remote edit"
        try tasks.save(fresh)
        merged.subtasks[0].isCompleted.toggle()
        try tasks.save(merged)
        XCTAssertEqual(tasks.draft(for: uid)?.subtasks.first?.content, "remote edit")
    }

    func testRemoteSubtaskOrderSurvivesUnrelatedEdit() throws {
        let uid = try tasks.save(TaskDraft(title: "test", subtasks: [
            .init(id: "one", content: "one", isCompleted: false),
            .init(id: "two", content: "two", isCompleted: true)
        ]))
        var left = try XCTUnwrap(tasks.draft(for: uid))
        var right = left
        left.subtasks.reverse()
        right.note = "local note"
        try tasks.save(left)
        try tasks.save(right)
        XCTAssertEqual(tasks.draft(for: uid)?.subtasks.map(\.id), ["two", "one"])
    }

    func testHabitConcurrentNameAndGoalEditDoNotEraseEachOther() throws {
        let id = try habits.save(HabitDraft(name: "initial"))
        var earlier = try XCTUnwrap(habits.draft(for: id))
        var later = earlier
        earlier.name = "updated"
        earlier.note = "new note"
        later.goalWindow = .week
        later.targetCount = 4
        try habits.save(earlier)
        try habits.save(later)
        let fresh = try XCTUnwrap(habits.draft(for: id))
        XCTAssertEqual(fresh.name, "updated")
        XCTAssertEqual(fresh.note, "new note")
        XCTAssertEqual(fresh.goalWindow, .week)
        XCTAssertEqual(fresh.targetCount, 4)
    }

    func testStaleArchiveActionMustNotDeleteRestoredHabitOrItsCheckins() throws {
        let uid = try habits.save(HabitDraft(name: "routine"))
        _ = database.habits.applyPrimaryRecordAction(habitUid: uid, occurredOn: HabitDates.string(Date()), occurredAt: CoreClock.now())
        XCTAssertFalse(database.habits.records(habitUid: uid).isEmpty)
        let archive = ArchiveStore(database: database, writes: container.writes)
        try habits.archive(uid)
        archive.refresh()
        XCTAssertTrue(archive.habits.contains(where: { $0.id == uid }))
        try archive.restoreHabit(uid)
        let before = database.changeLog.pending().count
        archive.deleteHabit(uid)
        XCTAssertEqual(database.habits.find(uid: uid)?.status, HabitStatus.active)
        XCTAssertEqual(database.habits.find(uid: uid)?.isDeleted, false)
        XCTAssertFalse(database.habits.records(habitUid: uid).isEmpty)
        XCTAssertEqual(database.changeLog.pending().count, before)
    }

    func testStaleArchiveActionMustNotDeleteRestoredTask() throws {
        let uid = try tasks.save(TaskDraft(title: "x"))
        try tasks.toggleComplete(uid)
        try tasks.archive(uid)
        try tasks.unarchive(uid)
        XCTAssertThrowsError(try tasks.deleteArchived(uid))
        XCTAssertNotNil(tasks.item(uid))
        try tasks.archive(uid)
        try tasks.deleteArchived(uid)
        XCTAssertNil(tasks.item(uid))
    }

    func testStaleCaptureMergeDoesNotLoseRemoteEdit() throws {
        let original = CaptureStore(database: database, writes: container.writes)
        let other = CaptureStore(database: database, writes: container.writes)
        let first = try XCTUnwrap(original.create("unmodified"))
        let second = try XCTUnwrap(original.create("before"))
        other.update(second, text: "newest text")
        let merged = try XCTUnwrap(original.merge([first, second]))
        XCTAssertTrue(merged.text.contains("newest text"))
        XCTAssertFalse(merged.text.contains("before"))
    }

    func testStaleCaptureSelectionCannotResurrectRemovedOrConsumedIdeas() throws {
        let original = CaptureStore(database: database, writes: container.writes)
        let other = CaptureStore(database: database, writes: container.writes)
        let keep = try XCTUnwrap(original.create("still here"))
        let gone = try XCTUnwrap(original.create("deleted"))
        let consumed = try XCTUnwrap(original.create("organized"))
        other.delete([gone])
        other.markConsumed(consumed)
        let merged = try XCTUnwrap(original.merge([keep, gone, consumed]))
        XCTAssertEqual(merged.id, keep)
        XCTAssertEqual(merged.text, "still here")
        XCTAssertEqual(database.captures.listUnconsumed().map(\.text), ["still here"])
    }

    func testUTF8BOMBackupCanBeRestoredAfterValidation() throws {
        let uid = try tasks.save(TaskDraft(title: "✓ 合成数据"))
        let bytes = Data([0xef, 0xbb, 0xbf]) + Data(database.backups.export().utf8)
        let checked = try LocalBackup.check(bytes)
        XCTAssertFalse(checked.hasPrefix("\u{feff}"))
        try tasks.delete(uid)
        try LocalBackup(database: database).restore(checked, safetyDirectory: directory)
        XCTAssertEqual(tasks.item(uid)?.title, "✓ 合成数据")
    }

    func testNumericBridgeRejectsValuesOutsideKotlinInt() {
        var habit = HabitDraft(name: "goal")
        habit.targetCount = Int(Int32.max) + 1
        XCTAssertNotNil(habit.validationError)
        habit.targetCount = 1
        habit.trackingMode = .quantity
        habit.defaultIncrement = Int.max
        XCTAssertNotNil(habit.validationError)
        XCTAssertThrowsError(try habits.save(habit))
        XCTAssertThrowsError(try tasks.postpone("x", amount: Int.max, inHours: true))
        let timer = FocusTimerStore(database: database, alarm: FocusAlarmPortCompanion.shared.NONE) {}
        timer.startTask("x", minutes: Int.max)
        XCTAssertNotNil(timer.errorMessage)
        timer.startHabit("x", minutes: Int.min)
        XCTAssertNotNil(timer.errorMessage)
    }

    func testInvalidLocalDatesAreNotSilentlyMovedToAnotherDay() {
        for text in ["2026-02-29T12:30", "2026-01-02T24:61", "2026-05-01T10:27:99", "2026-03-15T12:00:xx", "2026-05-01TT10:00"] {
            XCTAssertNil(TaskShareLink.parseLocal(text), text)
            XCTAssertNil(LifiDrafts.parseDue(text), text)
        }
        for seconds in ["inf", "-Infinity", "nan", "1e90", "9999999999999999999999"] {
            XCTAssertNil(TaskShareLink.parseLocal("2026-12-19T10:11:" + seconds))
        }
        XCTAssertEqual(LifiDrafts.parseDue("2026-05-01T10:20:30+02:00"), CoreDates.parseInstant("2026-05-01T08:20:30Z"))
        XCTAssertNil(LifiDrafts.parseDue("2026-02-30"))
        XCTAssertNil(LifiDrafts.parseDue("2026-04-22T13:34:31-and-more"))
        XCTAssertNotNil(TaskShareLink.parseLocal("2028-02-29T21:40:01.222"))
    }

    /// The current Android app generated this fixture using its production encoder in Robolectric (API 35).
    func testAcceptsAndroidV6DraftAndPreservesLegacyRichTaskRoundTrip() throws {
        let link = "https://www.aritxonly.top/deadliner/share?v=6&k=1&m=pass&s=kEcgC8aDV1avZIHulOsFYw&i=200000&d=BhmuBuGdZQP6jxHBK5qTUh4PMQYzY1wWizNEpng5LKEULfO7Up3pXSl_VFZl-Na5dmKgMOvxbVzP3CFGBV1gePfbQgSQ8nlj8A2YjEEVj4bnLa0fI-lFLvBOZf8y2uOA1CM"
        let draft = try TaskShareLink.decode(link)
        XCTAssertNil(draft.id)
        XCTAssertEqual(draft.title, "KMP task")
        XCTAssertEqual(draft.note, "shared from Lifi")
        XCTAssertEqual(draft.dueAt, Calendar.current.date(from: DateComponents(year: 2026, month: 8, day: 13, hour: 21, minute: 30)))
        XCTAssertNil(draft.startAt)
        XCTAssertFalse(draft.isStarred)
        XCTAssertTrue(draft.subtasks.isEmpty)
        XCTAssertThrowsError(try TaskShareLink.decode(link.replacingOccurrences(of: TaskShareLink.prefix, with: TaskShareLink.legacyPrefix)))
        var copy = draft
        copy.isStarred = true
        copy.subtasks = [.init(id: "one", content: "child", isCompleted: true)]
        let legacy = try TaskShareLink.encode(copy)
        XCTAssertTrue(legacy.hasPrefix(TaskShareLink.prefix + "?v=1&"))
        let back = try TaskShareLink.decode(legacy)
        XCTAssertTrue(back.isStarred)
        XCTAssertEqual(back.subtasks.first?.content, "child")
    }

    func testDoNotPublishOversizedOrAmbiguousShareLinks() throws {
        let huge = TaskDraft(title: "a", note: String(repeating: "a", count: TaskShareLink.maxPayloadBytes))
        XCTAssertThrowsError(try TaskShareLink.encode(huge))
        let long = (0..<3_000).map(String.init).joined(separator: "/")
        let longNote = Array(repeating: long, count: 2).joined() + (0..<9_000).map(String.init).joined(separator: ";")
        XCTAssertThrowsError(try TaskShareLink.encode(TaskDraft(title: "b", note: longNote)))
        let link = try TaskShareLink.encode(TaskDraft(title: "sample"))
        XCTAssertFalse(TaskShareLink.isLink(TaskShareLink.prefix + "-other?v=1"))
        XCTAssertThrowsError(try TaskShareLink.decode(link + "&v=6"))
    }
}
