import Observation
import SwiftUI
import UserNotifications
import XCTest
import Shared
@testable import DeadlinerTestHost

/// Hold the notification center replies so the tests can deliver them out of order.
private final class DelayedCenter: PendingNotificationCenter, @unchecked Sendable {
    private let lock = NSLock()
    private var callbacks: [@Sendable ([UNNotificationRequest]) -> Void] = []
    private(set) var added: [UNNotificationRequest] = []
    private(set) var removed: [String] = []
    func pendingRequests(_ completion: @escaping @Sendable ([UNNotificationRequest]) -> Void) {
        lock.withLock { callbacks.append(completion) }
    }
    func reply(at index: Int, pending: [UNNotificationRequest] = []) {
        lock.withLock { callbacks.remove(at: index) }(pending)
    }
    func remove(_ identifiers: [String]) { lock.withLock { removed += identifiers } }
    func add(_ request: UNNotificationRequest) { lock.withLock { added.append(request) } }
    func deliveredRequests(_ completion: @escaping @Sendable ([UNNotificationRequest]) -> Void) { completion([]) }
    func removeDelivered(_ identifiers: [String]) {}
}

@MainActor
final class LifecycleSafetyTests: XCTestCase {
    private let suite = "deadliner-lifecycle-\(UUID().uuidString)"
    private var defaults: UserDefaults!
    private var root: URL!
    private var container: MacCoreContainer!
    private var berlin: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }
    private func local(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        berlin.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)!
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        container = MacCoreContainer(databaseURL: root.appendingPathComponent("qa.db"), deviceId: "lifecycle")
    }

    override func tearDown() async throws {
        defaults?.removePersistentDomain(forName: suite)
        container?.close()
        if let root { try FileManager.default.removeItem(at: root) }
    }

    func testCardKeysActivateOrSelectWithoutSwallowingShortcuts() {
        var opens = 0, selections = 0
        let card = CardActivation(title: "QA", open: { opens += 1 }, select: { selections += 1 })
        XCTAssertEqual(card.handle(key: .return, modifiers: []), .handled)
        XCTAssertEqual(card.handle(key: .space, modifiers: []), .handled)
        XCTAssertEqual(card.handle(key: .escape, modifiers: []), .ignored)
        for modifiers: EventModifiers in [.shift, .control, .option, .command] {
            XCTAssertEqual(card.handle(key: .return, modifiers: modifiers), .ignored)
        }
        card.activate(command: true)
        let selecting = CardActivation(title: "QA", selected: false, open: { opens += 1 }, select: { selections += 1 })
        XCTAssertEqual(selecting.handle(key: .space, modifiers: []), .handled)
        let inert = CardActivation(title: "read only", open: nil)
        XCTAssertEqual(inert.handle(key: .return, modifiers: []), .ignored)
        XCTAssertEqual(opens, 2)
        XCTAssertEqual(selections, 2)
    }

    func testRenderedActionSymbolsExistInThisSystem() {
        for name in ["link.badge.plus", "calendar.badge.plus", "checklist", "clock.arrow.circlepath",
                     "rectangle.expand.vertical", "wand.and.stars", "arrow.uturn.backward", "text.badge.star"] {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
    }

    func testVisibleTaskObservationIsInvalidatedWhenCoreRefreshes() async throws {
        let store = TaskListStore(database: container.database)
        store.start()
        defer { store.stop() }
        for _ in 0..<150 where store.isLoading { try await _Concurrency.Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(store.isLoading)
        let signal = expectation(description: "visibleTasks invalidated")
        let visible = withObservationTracking { store.visibleTasks } onChange: { signal.fulfill() }
        XCTAssertTrue(visible.isEmpty)
        try TaskCommands(database: container.database) {}.save(TaskDraft(title: "remote"))
        store.refresh()
        await fulfillment(of: [signal], timeout: 2)
        for _ in 0..<150 where store.tasks.isEmpty { try await _Concurrency.Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(store.visibleTasks.map(\.title), ["remote"])
    }

    func testDeletedCategoryDoesNotLeaveAFilterWithAnInvisibleSelection() throws {
        let commands = CategoryCommands(database: container.database) {}
        let store = TaskListStore(database: container.database)
        let id = try commands.create(name: "gone", iconKey: "book", colorHex: "#6366F1")
        store.refresh()
        store.categoryFilter = CategoryFilter(selected: [id])
        try commands.delete(id: id)
        store.refresh()
        XCTAssertFalse(store.categoryFilter.isActive)
        store.categoryFilter = CategoryFilter(selected: [CategoryFilter.uncategorized])
        store.refresh()
        XCTAssertEqual(store.categoryFilter.selected, [CategoryFilter.uncategorized])
    }

    func testLateShareDecodeCannotReopenAPromptAfterShutdown() async throws {
        let model = AppModel(container: container)
        model.receiveShareLink("not a link")
        model.stop()
        container = nil
        try await _Concurrency.Task.sleep(for: .milliseconds(200))
        XCTAssertNil(model.pendingShare)
    }

    func testLateSnoozeReadDoesNothingAfterShutdown() async throws {
        let controller = NotificationController(database: container.database) { _ in }
        let center = DelayedCenter()
        controller.pruneSnoozes(center: center)
        controller.stop()
        let stale = UNNotificationRequest(identifier: TaskNotificationActions.snoozeId("gone"),
                                          content: UNMutableNotificationContent(), trigger: nil)
        center.reply(at: 0, pending: [stale])
        try await _Concurrency.Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(center.removed.isEmpty)
    }

    func testOlderDailySummaryCannotReenableADisabledNotification() {
        let center = DelayedCenter()
        defaults.set(true, forKey: NotificationSettings.enabledKey)
        defaults.set(true, forKey: DailySummary.enabledKey)
        DailySummary.schedule(tasks: [], defaults: defaults, center: center)
        defaults.set(false, forKey: DailySummary.enabledKey)
        DailySummary.schedule(tasks: [], defaults: defaults, center: center)
        center.reply(at: 1)
        center.reply(at: 0)
        XCTAssertTrue(center.added.isEmpty)
    }

    func testOlderDailySummaryCannotReplaceNewTime() {
        let center = DelayedCenter()
        defaults.set(true, forKey: NotificationSettings.enabledKey)
        defaults.set(true, forKey: DailySummary.enabledKey)
        for hour in [8, 11] {
            defaults.set(hour * 60, forKey: DailySummary.minutesKey)
            DailySummary.schedule(tasks: [], defaults: defaults, center: center)
        }
        center.reply(at: 1)
        center.reply(at: 0)
        XCTAssertEqual(center.added.count, 1)
        XCTAssertEqual((center.added.last?.trigger as? UNCalendarNotificationTrigger)?.dateComponents.hour, 11)
    }

    func testBadPersistedReminderValuesFallBackToNineAndOneDay() {
        for value in [-1, 1440, Int.max, Int.min] {
            defaults.set(value, forKey: DailySummary.minutesKey)
            defaults.set(value, forKey: NotificationSettings.daytimeMinutesKey)
            defaults.set(value, forKey: NotificationSettings.nearbyHoursKey)
            XCTAssertEqual(DailySummary.settings(defaults).minutes, 540)
            XCTAssertEqual(NotificationSettings.shaping(defaults).daytimeMinutes, 540)
            XCTAssertEqual(NotificationSettings.taskReminders(defaults).nearbyHours, 24)
        }
    }

    func testFirstMorningAfterDSTUsesWallTimeInBothDirections() {
        defaults.set(true, forKey: DailyBriefSettings.enabledKey)
        defaults.set(false, forKey: DailyBriefSettings.onFirstOpenKey)
        defaults.set(true, forKey: DailyBriefSettings.fixedTimeKey)
        for (month, day) in [(3, 29), (10, 25)] {
            let atNine = local(month, day, 9)
            XCTAssertNil(DailyBriefController.due(defaults: defaults, now: local(month, day, 8, 59), calendar: berlin))
            XCTAssertEqual(DailyBriefController.due(defaults: defaults, now: atNine, calendar: berlin), DailyBriefSettings.lastFixedKey)
            let due = local(month, day, 23, 59)
            let planned = PlannedNotification(id: "deadliner.dst", ownerUid: "dst", kind: "TASK_DUE",
                                                title: "dst", body: "", fireAt: due, dueAt: due)
            XCTAssertEqual(NotificationShaping.apply([planned], options: .init(), now: local(month, day, 6), calendar: berlin).first?.fireAt, atNine)
            XCTAssertEqual(DailySummary.nextFire(minutes: 540, now: local(month, day, 6), calendar: berlin), atNine)
        }
    }

    func testCLIOnlyAcceptsUnsignedDecimalPorts() throws {
        let token = String(repeating: "a", count: 64)
        for port in ["+123", "-1", "0", "000001", "65536", "127.0.0.1:99"] {
            XCTAssertNil(CLISession(code: "\(port).\(token)"))
        }
        let session = try XCTUnwrap(CLISession(code: "65535.\(token)"))
        XCTAssertEqual(session.endpoint.absoluteString, "http://127.0.0.1:65535/v1/tasks")
        XCTAssertEqual(session.request(revision: "42").value(forHTTPHeaderField: "If-None-Match"), "42")
    }

    func testStopIsIdempotentAndMainWindowCanAppearTwice() async throws {
        let model = AppModel(container: container)
        model.start()
        model.start()
        try model.taskCommands.save(TaskDraft(title: "visible"))
        for _ in 0..<150 where model.taskList.tasks.isEmpty { try await _Concurrency.Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.taskList.visibleTasks.map(\.title), ["visible"])
        model.stop()
        model.stop()
        model.refreshAll()
        model.start()
        NotificationCenter.default.post(name: AutoArchive.settingsChanged, object: nil)
        model.receiveShareLink("invalid")
        try await _Concurrency.Task.sleep(for: .milliseconds(100))
        XCTAssertNil(model.pendingShare)
        container.close()
    }

    func testGroupedRemindersDoNotOfferActionsForAnEmptyOwner() throws {
        let now = Date()
        let plan = ["", "single"].enumerated().map { index, owner in
            PlannedNotification(id: "deadliner.\(index)", ownerUid: owner, kind: "TASK_DUE",
                                title: "test", body: "", fireAt: now.addingTimeInterval(Double(index + 1) * 60))
        }
        let requests = UserNotificationSink.requests(for: plan, now: now)
        XCTAssertEqual(requests.map(\.content.categoryIdentifier), ["", TaskNotificationActions.categoryId])
    }

    func testEndOfDayReminderFollowsCalendarDaysAcrossAutumnClockChange() throws {
        let due = local(10, 25, 23, 59)
        let now = local(10, 20, 12)
        let day = PlannedNotification(id: "deadliner.1", ownerUid: "1", kind: "TASK_DUE",
                                      title: "day", body: "", fireAt: due, dueAt: due)
        for days in 1...3 {
            let options = TaskReminderOptions(nearby: true, due: false, nearbyHours: days * 24)
            let plan = MacNotificationGateway.derivingNearby([day], options: options, now: now, calendar: berlin)
            let morning = NotificationShaping.apply(plan, options: .init(), now: now, calendar: berlin)
            XCTAssertEqual(morning.first?.fireAt, local(10, 25 - days, 9))
            let precise = MacNotificationGateway.derivingNearby([day], options: options, now: now, daytime: false, calendar: berlin)
            XCTAssertEqual(precise.first?.fireAt, due.addingTimeInterval(TimeInterval(-86400 * days)))
        }
        XCTAssertEqual(DateRange.presets(now: local(4, 1, 0), calendar: berlin)[1].range.start, local(3, 3, 0))
    }

    func testMissingHourResumesTheConfiguredTimeTheNextDay() {
        let minutes = 150
        XCTAssertEqual(DailySummary.nextFire(minutes: minutes, now: local(3, 29, 1), calendar: berlin), local(3, 29, 3))
        XCTAssertEqual(DailySummary.nextFire(minutes: minutes, now: local(3, 29, 4), calendar: berlin), local(3, 30, 2, 30))
    }

    func testDisabledNotificationsRemoveSnoozesEvenForActiveTasks() async throws {
        let id = try TaskCommands(database: container.database) {}.save(TaskDraft(title: "snoozed"))
        let center = DelayedCenter()
        let controller = NotificationController(database: container.database) { _ in }
        let key = TaskNotificationActions.snoozeId(id)
        let request = UNNotificationRequest(identifier: key, content: UNMutableNotificationContent(), trigger: nil)
        controller.pruneSnoozes(center: center, enabled: false)
        center.reply(at: 0, pending: [request])
        try await _Concurrency.Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(center.removed, [key])
    }
}
