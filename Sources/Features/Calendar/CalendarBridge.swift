import EventKit
import Foundation

/// 保存、导入和请求授权由用户点按触发。获准后，「今天」页会按样式读取当天日程，不自动写回，
/// 不改 Core（任务里不记录日历事件 ID，重复保存时按标题和时间判断）。
@MainActor
final class CalendarBridge {
    static let shared = CalendarBridge()
    /// 导入时不显示的日历（与安卓「自定义日历导入黑名单」相同），逗号分隔的日历 ID。
    static let excludedKey = "calendar.excludedCalendars"
    /// 上次添加事件用的日历 ID。
    static let lastUsedKey = "calendar.lastUsedCalendar"

    let store = EKEventStore()

    enum BridgeError: LocalizedError, Equatable {
        case denied, noCalendar, calendarUnavailable

        var errorDescription: String? {
            switch self {
            case .denied: String(localized: "没有日历权限。请在「系统设置 → 隐私与安全性 → 日历」中允许 Deadliner for macOS。")
            case .noCalendar: String(localized: "没有可写入的日历，请先在「日历」App 中添加一个日历")
            case .calendarUnavailable: String(localized: "所选的日历已不能写入，请重新选择")
            }
        }
    }

    enum SaveResult: Equatable { case saved(calendar: String), duplicate(calendar: String) }

    var hasReadAccess: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func requestAccess() async throws {
        let granted = try await store.requestFullAccessToEvents()
        guard granted else { throw BridgeError.denied }
    }

    /// 事件的时间：开始取任务的开始时间（没有或晚于截止时为截止前 1 小时），结束取截止时间。
    nonisolated static func eventTimes(start: Date?, due: Date?) -> (start: Date, end: Date)? {
        guard let due else { return nil }
        let fallback = due.addingTimeInterval(-3600)
        guard let start, start < due else { return (fallback, due) }
        return (start, due)
    }

    nonisolated static func eventNotes(_ draft: TaskDraft) -> String {
        var lines: [String] = []
        if !draft.note.isEmpty { lines.append(draft.note) }
        if !draft.subtasks.isEmpty {
            if !lines.isEmpty { lines.append("") }
            lines += draft.subtasks.map { "\($0.isCompleted ? "☑︎" : "☐") \($0.content)" }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 添加

    /// 要写进系统日历的事件，在「添加到日历」窗口里确认。
    struct NewEvent: Equatable {
        var title: String
        var notes: String
        var start: Date
        var end: Date
        var calendarId: String
        /// 提前多少分钟提醒；0 为开始时，nil 为不提醒。
        var alarmMinutes: Int?
    }

    /// 可以写入的日历（订阅、节假日和生日等只读日历不列出）。
    func writableCalendars() -> [Calendar_] {
        store.calendars(for: .event).filter(\.allowsContentModifications)
            .map { Calendar_(id: $0.calendarIdentifier, title: $0.title, source: $0.source?.title ?? "") }
            .sorted { ($0.source, $0.title) < ($1.source, $1.title) }
    }

    var defaultCalendarId: String? { store.defaultCalendarForNewEvents?.calendarIdentifier }

    /// 预先选中的日历：上次用过的 → 系统的默认日历 → 第一个。
    nonisolated static func preferredCalendar(_ calendars: [Calendar_], lastUsed: String?, systemDefault: String?) -> String? {
        [lastUsed, systemDefault].compactMap { $0 }.first { id in calendars.contains { $0.id == id } } ?? calendars.first?.id
    }

    /// 保存到所选日历；同一日历中已有同名、同时间的事件时不再重复添加。
    func save(_ new: NewEvent) throws -> SaveResult {
        guard hasReadAccess else { throw BridgeError.denied }
        guard let calendar = store.calendar(withIdentifier: new.calendarId), calendar.allowsContentModifications else {
            throw BridgeError.calendarUnavailable
        }
        // 开始与结束相同时查询范围不能为空。
        let end = max(new.end, new.start.addingTimeInterval(60))
        let existing = store.events(matching: store.predicateForEvents(withStart: new.start, end: end, calendars: [calendar]))
        if existing.contains(where: { $0.title == new.title && $0.startDate == new.start && $0.endDate == new.end }) {
            return .duplicate(calendar: calendar.title)
        }
        let event = EKEvent(eventStore: store)
        event.calendar = calendar
        event.title = new.title
        event.startDate = new.start
        event.endDate = new.end
        event.notes = new.notes
        if let minutes = new.alarmMinutes { event.addAlarm(EKAlarm(relativeOffset: -Double(minutes) * 60)) }
        try store.save(event, span: .thisEvent, commit: true)
        return .saved(calendar: calendar.title)
    }

    // MARK: - 导入

    struct Calendar_: Identifiable, Hashable {
        let id: String
        let title: String
        let source: String
    }

    struct Event: Identifiable, Hashable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let isAllDay: Bool
        let notes: String
        let calendarId: String
        let calendarTitle: String
    }

    func calendars() -> [Calendar_] {
        store.calendars(for: .event)
            .map { Calendar_(id: $0.calendarIdentifier, title: $0.title, source: $0.source?.title ?? "") }
            .sorted { ($0.source, $0.title) < ($1.source, $1.title) }
    }

    /// 接下来 `days` 天内的事件（排除黑名单中的日历）。
    func upcomingEvents(days: Int, excluding: Set<String>, now: Date = Date()) -> [Event] {
        guard hasReadAccess, days > 0 else { return [] }
        let calendars = store.calendars(for: .event).filter { !excluding.contains($0.calendarIdentifier) }
        guard !calendars.isEmpty else { return [] }
        let start = Foundation.Calendar.current.startOfDay(for: now)
        guard let end = Foundation.Calendar.current.date(byAdding: .day, value: days, to: start) else { return [] }
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: calendars))
            .compactMap { item -> Event? in
                guard let start = item.startDate, let end = item.endDate, end >= start,
                      let calendar = item.calendar, !excluding.contains(calendar.calendarIdentifier) else { return nil }
                return Event(id: item.calendarItemIdentifier + "|" + start.timeIntervalSince1970.description,
                             title: item.title ?? "", start: start, end: end, isAllDay: item.isAllDay,
                             notes: item.notes ?? "", calendarId: calendar.calendarIdentifier, calendarTitle: calendar.title)
            }
            .sorted { $0.start < $1.start }
        // EventKit can return cached rows after authorization or exclusions have changed.
        return Self.visibleAfterQuery(events, hasReadAccess: hasReadAccess, excluded: Self.excluded())
    }

    nonisolated static func visibleAfterQuery(_ events: [Event], hasReadAccess: Bool, excluded: Set<String>) -> [Event] {
        guard hasReadAccess else { return [] }
        return events.filter { !excluded.contains($0.calendarId) }
    }

    /// 事件 → 新任务草稿：截止取事件结束时间；全天事件截止在最后一天的 23:59。
    nonisolated static func draft(from event: Event, calendar: Foundation.Calendar = .current) -> TaskDraft {
        var draft = TaskDraft()
        let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.title = title.isEmpty ? String(localized: "日历事件") : title
        draft.note = event.notes
        if event.isAllDay {
            let lastDay = calendar.date(byAdding: .second, value: -1, to: event.end) ?? event.end
            draft.startAt = calendar.startOfDay(for: event.start)
            draft.dueAt = calendar.date(bySettingHour: 23, minute: 59, second: 0, of: lastDay)
        } else {
            draft.startAt = event.start
            draft.dueAt = event.end
        }
        return draft
    }

    static func excluded(_ defaults: UserDefaults = .standard) -> Set<String> {
        Set((defaults.string(forKey: excludedKey) ?? "").split(separator: ",").map(String.init))
    }

    static func setExcluded(_ ids: Set<String>, defaults: UserDefaults = .standard) {
        defaults.set(ids.sorted().joined(separator: ","), forKey: excludedKey)
    }
}
