import SwiftUI
import XCTest
@testable import DeadlinerTestHost

/// 「添加到日历」窗口：选日历、改时间、提醒。用替身代替系统日历。
@MainActor
final class CalendarEventTests: XCTestCase {
    private final class Fixture: CalendarEventTarget {
        var hasReadAccess = true
        var defaultCalendarId: String? = "work"
        var calendars: [CalendarBridge.Calendar_] = [
            .init(id: "home", title: "个人 Home", source: "iCloud"), .init(id: "work", title: "工作 Work", source: "iCloud"),
            .init(id: "local", title: "本机 On My Mac", source: "On My Mac"),
        ]
        func requestAccess() async throws { if !hasReadAccess { throw CalendarBridge.BridgeError.denied } }
        func writableCalendars() -> [CalendarBridge.Calendar_] { calendars }
        /// 点「添加」时这个日历刚被删除。
        var removedOnSave: String?
        private(set) var attempts: [String] = []
        func save(_ new: CalendarBridge.NewEvent) throws -> CalendarBridge.SaveResult {
            attempts.append(new.calendarId)
            calendars.removeAll { $0.id == removedOnSave }
            guard calendars.contains(where: { $0.id == new.calendarId }) else { throw CalendarBridge.BridgeError.calendarUnavailable }
            return .saved(calendar: new.calendarId)
        }
    }

    private var draft: TaskDraft {
        TaskDraft(title: "示例任务 · Prepare the quarterly review", note: "备注", startAt: nil,
                  dueAt: Calendar.current.date(bySettingHour: 18, minute: 0, second: 0, of: Date().addingTimeInterval(2 * 86400)))
    }

    func testPrefersTheLastUsedCalendarThatStillExists() {
        let calendars = Fixture().calendars
        XCTAssertEqual(CalendarBridge.preferredCalendar(calendars, lastUsed: "local", systemDefault: "work"), "local")
        XCTAssertEqual(CalendarBridge.preferredCalendar(calendars, lastUsed: "removed", systemDefault: "work"), "work")
        XCTAssertEqual(CalendarBridge.preferredCalendar(calendars, lastUsed: nil, systemDefault: "readonly"), "home")
        XCTAssertNil(CalendarBridge.preferredCalendar([], lastUsed: "local", systemDefault: "work"))
    }

    /// 选好的日历不在了就要重新选，不能悄悄换成另一个再添加进去。
    func testRemovedCalendarMustBeChosenAgain() throws {
        let suite = "deadliner-calendar-removed-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func open(_ target: Fixture, _ check: (_ pressAdd: () -> Void) -> Void) throws {
            let window = NSWindow.offscreen(Color.clear.sheet(isPresented: .constant(true)) {
                CalendarEventSheet(draft: self.draft, target: target, defaults: defaults) { _ in }
            })
            defer { window.closeOffscreen() }
            func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.4)) }
            for _ in 0..<100 where window.attachedSheet == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            let sheet = try XCTUnwrap(window.attachedSheet)
            let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber,
                                                       context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            settle()
            check { _ = sheet.performKeyEquivalent(with: enter); settle() }
        }

        let normal = Fixture()
        try open(normal) { pressAdd in
            pressAdd()
            XCTAssertEqual(normal.attempts, ["work"])
        }
        let removed = Fixture()
        removed.removedOnSave = "work"
        try open(removed) { pressAdd in
            pressAdd()
            pressAdd()
            XCTAssertEqual(removed.attempts, ["work"], "没有重新选日历之前不能添加")
        }
        // 切到「日历」删掉它再切回来，也一样。
        let elsewhere = Fixture()
        try open(elsewhere) { pressAdd in
            elsewhere.calendars.removeAll { $0.id == "work" }
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            pressAdd()
            XCTAssertEqual(elsewhere.attempts, [])
        }
    }

    func testAlarmTitles() {
        XCTAssertEqual(CalendarEventSheet.alarmChoices.map(CalendarEventSheet.alarmTitle), localizedExpectation(
            ["事件开始时", "提前 5 分钟", "提前 10 分钟", "提前 15 分钟", "提前 30 分钟", "提前 1 小时", "提前 1 天"],
            ["At time of event", "5 minutes before", "10 minutes before", "15 minutes before", "30 minutes before", "1 hour before", "1 day before"]))
    }

    func testRenderCalendarEventSheet() throws {
        let suite = "deadliner-calendar-event-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let denied = Fixture()
        denied.hasReadAccess = false
        let empty = Fixture()
        empty.calendars = []
        var past = draft
        past.dueAt = Date().addingTimeInterval(-86400)
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .dark ? "dark" : "light"
            for (name, target, draft, saved) in [("calendar-event", Fixture(), draft, false), ("calendar-event-past", Fixture(), past, false),
                                                 ("calendar-event-denied", denied, draft, false), ("calendar-event-none", empty, draft, false),
                                                 ("calendar-event-saved", Fixture(), draft, true), ("calendar-event-saved-denied", denied, draft, true)] {
                try Snapshot.captureSheet(CalendarEventSheet(draft: draft, taskSaved: saved, target: target, defaults: defaults) { _ in }, scheme: scheme,
                                          name: "\(name)-\(suffix)")
            }
            let removed = Fixture()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                removed.calendars.removeAll { $0.id == "work" }
                NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            }
            try Snapshot.captureSheet(CalendarEventSheet(draft: draft, target: removed, defaults: defaults) { _ in }, scheme: scheme,
                                      name: "calendar-event-removed-\(suffix)")
        }
    }
}
