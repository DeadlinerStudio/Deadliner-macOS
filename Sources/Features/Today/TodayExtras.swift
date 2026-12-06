import AppKit
import EventKit
import SwiftUI

/// 「今天」页的样式（「设置 → 今天」）。简洁是原来的样子，标准与完整在它上面逐步加内容。
enum TodayStyle: String, CaseIterable, Identifiable {
    case classic, standard, full

    static let storageKey = "today.style"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: String(localized: "简洁")
        case .standard: String(localized: "标准")
        case .full: String(localized: "完整")
        }
    }

    @MainActor
    var detail: String {
        switch self {
        case .classic:
            String(localized: "只显示进行中的任务和今天要打卡的习惯。")
        case .standard:
            String(localized: "在简洁的基础上，加上今天已完成的任务、日历中今天的日程和今天的专注。")
        case .full:
            LifiSettings.isAvailable
                ? String(localized: "在标准的基础上，加上接下来 7 天的到期分布、「明天到期」分组、把日程和任务排在一起的时间轴、灵感和 Lifi 今日建议。")
                : String(localized: "在标准的基础上，加上接下来 7 天的到期分布、「明天到期」分组、把日程和任务排在一起的时间轴和灵感。")
        }
    }

    /// 标准：今天已完成、今天的日程、专注。
    var showsCompleted: Bool { self != .classic }
    var showsAgenda: Bool { self != .classic }
    var showsFocus: Bool { self != .classic }
    /// 完整：接下来 7 天、明天到期、时间轴、灵感、Lifi 今日建议。
    var showsWeek: Bool { self == .full }
    var splitsTomorrow: Bool { self == .full }
    var showsTimeline: Bool { self == .full }
    var showsIdeas: Bool { self == .full }
    var showsLifi: Bool { self == .full }
}

/// 日历中今天的日程。只在已经允许读取日历时读取；还没问过时显示按钮，点了才请求权限。
enum TodayCalendar: Equatable {
    case needsAccess
    /// 拒绝、受限或只允许写入：读不到日程。
    case denied
    case events([CalendarBridge.Event])

    var events: [CalendarBridge.Event] {
        if case .events(let events) = self { return events }
        return []
    }

    @MainActor
    static func load(now: Date = Date()) -> TodayCalendar {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            .events(CalendarBridge.shared.upcomingEvents(days: 1, excluding: CalendarBridge.excluded(), now: now))
        case .notDetermined:
            .needsAccess
        default:
            .denied
        }
    }
}

extension TodayPlan {
    /// 今天勾掉的任务，最近完成的在前。
    static func completedToday(_ tasks: [TaskItem], now: Date, calendar: Calendar = .current) -> [TaskItem] {
        tasks
            .filter { task in
                guard task.isCompleted, let done = task.completedAt else { return false }
                return calendar.isDate(done, inSameDayAs: now)
            }
            .sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
    }

    /// 某一天到期的进行中任务数。
    struct DayLoad: Identifiable, Equatable {
        /// 当天 0 点。
        let day: Date
        let count: Int
        var id: Date { day }
    }

    /// 从今天起 `days` 天，每天到期的进行中任务数（今天包括今天早些时候已经逾期的）。
    static func week(_ tasks: [TaskItem], now: Date, days: Int = 7, calendar: Calendar = .current) -> [DayLoad] {
        let today = calendar.startOfDay(for: now)
        let starts = (0...days).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        let dues = tasks.filter { $0.state == .active }.compactMap(\.dueAt)
        return (0..<days).map { index in
            DayLoad(day: starts[index], count: dues.filter { starts[index] <= $0 && $0 < starts[index + 1] }.count)
        }
    }

    /// 日程或时间轴中的一项：日历事件，或今天到期的任务（排在截止时刻）。
    struct AgendaEntry: Identifiable, Equatable {
        enum Kind: Equatable {
            case event(calendar: String)
            case task(TaskItem)
        }

        enum Phase { case past, ongoing, upcoming }

        let id: String
        let title: String
        let start: Date
        /// 事件的结束时间；任务为 nil。
        let end: Date?
        let isAllDay: Bool
        let kind: Kind

        func phase(at now: Date) -> Phase {
            if isAllDay { return .ongoing }
            guard let end else { return start <= now ? .past : .upcoming }
            if end <= now { return .past }
            return start <= now ? .ongoing : .upcoming
        }
    }

    /// 今天的日程：全天的在前，其余按开始时间。`tasks` 中今天到期的进行中任务也按截止时刻排进去（时间轴）。
    static func agenda(events: [CalendarBridge.Event], tasks: [TaskItem] = [], now: Date,
                       calendar: Calendar = .current) -> [AgendaEntry] {
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? now
        var entries = events.map {
            AgendaEntry(id: "event-\($0.id)", title: $0.title.isEmpty ? String(localized: "日历事件") : $0.title,
                        start: $0.start, end: $0.end, isAllDay: $0.isAllDay, kind: .event(calendar: $0.calendarTitle))
        }
        entries += tasks.compactMap { task in
            guard task.state == .active, let due = task.dueAt, start <= due, due < end else { return nil }
            return AgendaEntry(id: "task-\(task.id)", title: task.title, start: due, end: nil, isAllDay: false, kind: .task(task))
        }
        return entries.sorted { a, b in
            if a.isAllDay != b.isAllDay { return a.isAllDay }
            if a.start != b.start { return a.start < b.start }
            return a.id < b.id
        }
    }

    /// 时间轴里「现在」那条线的位置：第一项还没开始的定时项之前。
    static func nowIndex(_ entries: [AgendaEntry], now: Date) -> Int {
        entries.firstIndex { !$0.isAllDay && $0.start > now } ?? entries.count
    }

    /// 24 小时制的「09:05」。
    static func clock(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// 「安排今天」发给 Lifi 的话。Lifi 能自己读取任务和习惯，但读不到日历，所以把今天的安排写进去。
    static func lifiPrompt(now: Date, events: [CalendarBridge.Event], calendar: Calendar = .current) -> String {
        let date = now.formatted(.dateTime.month().day().weekday(.wide))
        var text = String(localized: "请帮我安排今天（\(date)）：先查看我进行中的任务和今天要打卡的习惯，再按轻重缓急给出一个做事顺序，并简单说明理由。已经逾期和今天到期的任务请优先考虑。")
        let lines = agenda(events: events, now: now, calendar: calendar).map { entry in
            let time = entry.isAllDay ? String(localized: "全天")
                : "\(clock(entry.start, calendar: calendar))–\(clock(entry.end ?? entry.start, calendar: calendar))"
            return "- \(time) \(entry.title)"
        }
        if !lines.isEmpty {
            text += "\n\n" + String(localized: "今天日历上的安排：") + "\n" + lines.joined(separator: "\n")
        }
        return text
    }
}

// MARK: - 共用

/// 「今天」页上分区的小标题。
struct TodaySectionTitle: View {
    let title: String
    var count: Int?
    var detail: String?
    @Environment(\.palette) private var t

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
            if let count {
                Text("\(count)")
                    .monospacedDigit()
                    .foregroundStyle(t.onSurfaceVariant.opacity(0.8))
            }
            if let detail {
                Text(detail)
                    .font(.caption)
                    .fontWeight(.regular)
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(t.onSurfaceVariant)
        .padding(.leading, 4)
    }
}

extension View {
    /// 「今天」页上的浅色底板（与概要的格子相同）。
    func todayPanel(_ t: DeadlinerPalette, padding: CGFloat = 14) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(t.onSurface.opacity(t.isDark ? 0.06 : 0.035),
                        in: RoundedRectangle(cornerRadius: MiuixRadius.group, style: .continuous))
    }
}

// MARK: - 专注

/// 正在专注时显示的计时条（与菜单栏面板相同，可以暂停 / 继续 / 结束，点按打开计时窗）。
/// 单独成一个视图：计时每秒更新时只重画这一条。
struct TodayFocusBar: View {
    @Environment(\.focusTimer) private var timer
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let timer, let running = timer.running {
            FocusPanelTimerRow(timer: timer, running: running) { openWindow(id: FocusTimerWindow.id) }
        }
    }
}

// MARK: - 日程与时间轴

/// 今天的日程（标准）或时间轴（完整：日程与今天到期的任务排在一起，并标出「现在」）。
struct TodayAgendaView: View {
    let calendar: TodayCalendar
    let entries: [TodayPlan.AgendaEntry]
    let now: Date
    let timeline: Bool
    var onAllowCalendar: (() -> Void)?
    var onOpenTask: ((TaskItem) -> Void)?
    @Environment(\.palette) private var t

    private static let timeWidth: CGFloat = 40
    private static let markerSize: CGFloat = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TodaySectionTitle(title: timeline ? String(localized: "时间轴") : String(localized: "今天的日程"),
                              count: entries.isEmpty ? nil : entries.count)
            VStack(alignment: .leading, spacing: 10) {
                accessRow
                if entries.isEmpty {
                    if case .events = calendar {
                        Text(timeline ? "今天没有日程，也没有到期的任务" : "今天日历上没有安排")
                            .font(.callout)
                            .foregroundStyle(t.onSurfaceVariant)
                    }
                } else {
                    rows
                }
            }
            .todayPanel(t)
        }
    }

    @ViewBuilder
    private var accessRow: some View {
        switch calendar {
        case .needsAccess:
            HStack {
                Text("显示日历中今天的安排").font(.callout).foregroundStyle(t.onSurfaceVariant)
                Spacer(minLength: 8)
                if let onAllowCalendar {
                    Button("允许读取日历", action: onAllowCalendar)
                }
            }
        case .denied:
            HStack {
                Text("没有日历权限，无法显示日程").font(.callout).foregroundStyle(t.onSurfaceVariant)
                Spacer(minLength: 8)
                Button("打开系统设置") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                }
            }
        case .events:
            EmptyView()
        }
    }

    private var rows: some View {
        let nowIndex = TodayPlan.nowIndex(entries, now: now)
        let next = entries.first { !$0.isAllDay && $0.phase(at: now) == .upcoming }?.id
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                if timeline && index == nowIndex { nowLine }
                row(entry, isNext: entry.id == next)
            }
            if timeline && nowIndex == entries.count { nowLine }
        }
        .background(alignment: .leading) {
            if timeline {
                Rectangle()
                    .fill(t.onSurfaceVariant.opacity(0.25))
                    .frame(width: 1.5)
                    .padding(.leading, Self.timeWidth + 10 + (Self.markerSize - 1.5) / 2)
                    .padding(.vertical, 10)
            }
        }
    }

    private func row(_ entry: TodayPlan.AgendaEntry, isNext: Bool) -> some View {
        let phase = entry.phase(at: now)
        return HStack(alignment: .top, spacing: 10) {
            Text(timeLabel(entry))
                .font(.caption.monospacedDigit())
                .foregroundStyle(t.onSurfaceVariant)
                .frame(width: Self.timeWidth, alignment: .trailing)
                .padding(.top, 2)
            marker(entry, phase: phase)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title)
                    .font(.callout.weight(phase == .ongoing && !entry.isAllDay ? .semibold : .regular))
                    .foregroundStyle(t.onSurface)
                    .lineLimit(2)
                Text(subtitle(entry, phase: phase))
                    .font(.caption)
                    .foregroundStyle(isOverdue(entry, phase) ? t.error : t.onSurfaceVariant)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if phase == .ongoing && !entry.isAllDay {
                badge(String(localized: "进行中"), t.primary)
            } else if isNext {
                badge(String(localized: "下一个"), t.tertiary)
            }
        }
        .opacity(phase == .past && !isOverdue(entry, phase) ? 0.5 : 1)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            if case .task(let task) = entry.kind { onOpenTask?(task) }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func marker(_ entry: TodayPlan.AgendaEntry, phase: TodayPlan.AgendaEntry.Phase) -> some View {
        switch entry.kind {
        case .event:
            Circle()
                .fill(phase == .upcoming ? t.pageBg : t.primary)
                .overlay(Circle().strokeBorder(t.primary, lineWidth: 1.5))
                .frame(width: Self.markerSize, height: Self.markerSize)
        case .task:
            RoundedRectangle(cornerRadius: 2)
                .fill(isOverdue(entry, phase) ? t.error : t.tertiary)
                .frame(width: Self.markerSize, height: Self.markerSize)
        }
    }

    private func isOverdue(_ entry: TodayPlan.AgendaEntry, _ phase: TodayPlan.AgendaEntry.Phase) -> Bool {
        if case .task = entry.kind { return phase == .past }
        return false
    }

    private func timeLabel(_ entry: TodayPlan.AgendaEntry) -> String {
        if entry.isAllDay { return String(localized: "全天") }
        if !Calendar.current.isDate(entry.start, inSameDayAs: now) { return String(localized: "跨天") }
        return TodayPlan.clock(entry.start)
    }

    private func subtitle(_ entry: TodayPlan.AgendaEntry, phase: TodayPlan.AgendaEntry.Phase) -> String {
        switch entry.kind {
        case .event(let calendar):
            if entry.isAllDay { return calendar }
            let range = "\(TodayPlan.clock(entry.start))–\(TodayPlan.clock(entry.end ?? entry.start))"
            return calendar.isEmpty ? range : "\(range) · \(calendar)"
        case .task:
            return phase == .past ? String(localized: "已逾期") : String(localized: "任务截止")
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }

    private var nowLine: some View {
        HStack(spacing: 10) {
            Text(TodayPlan.clock(now))
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(t.error)
                .frame(width: Self.timeWidth, alignment: .trailing)
            Circle()
                .fill(t.error)
                .frame(width: Self.markerSize, height: Self.markerSize)
            Rectangle()
                .fill(t.error)
                .frame(height: 1.5)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("现在 \(TodayPlan.clock(now))"))
    }
}

// MARK: - 接下来 7 天

/// 从今天起 7 天，每天到期的进行中任务数。
struct TodayWeekStrip: View {
    let days: [TodayPlan.DayLoad]
    @Environment(\.palette) private var t

    var body: some View {
        let peak = max(1, days.map(\.count).max() ?? 0)
        VStack(alignment: .leading, spacing: 8) {
            TodaySectionTitle(title: String(localized: "接下来 7 天"), detail: String(localized: "每天到期的任务"))
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                    column(day, index: index, peak: peak)
                }
            }
            .todayPanel(t)
        }
    }

    private func column(_ day: TodayPlan.DayLoad, index: Int, peak: Int) -> some View {
        let label = Self.label(day.day, index: index)
        return VStack(spacing: 5) {
            Text(verbatim: day.count > 0 ? "\(day.count)" : " ")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(t.onSurface)
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(day.count > 0 ? (index == 0 ? t.tertiary : t.primary) : t.onSurfaceVariant.opacity(0.15))
                .frame(height: 6 + 40 * CGFloat(day.count) / CGFloat(peak))
            Text(label)
                .font(.caption)
                .foregroundStyle(index == 0 ? t.onSurface : t.onSurfaceVariant)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(label) \(day.count) 个任务到期"))
    }

    static func label(_ day: Date, index: Int) -> String {
        switch index {
        case 0: String(localized: "今天")
        case 1: String(localized: "明天")
        default: day.formatted(.dateTime.weekday(.abbreviated))
        }
    }
}

// MARK: - 灵感

/// 随手记一条灵感，并显示最近的几条。
struct TodayIdeasCard: View {
    let ideas: [CaptureStore.Idea]
    let now: Date
    var onAdd: (String) -> Void
    var onOpen: (() -> Void)?
    @State private var text = ""
    @Environment(\.palette) private var t

    static let shown = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                TodaySectionTitle(title: String(localized: "灵感"), count: ideas.isEmpty ? nil : ideas.count)
                Spacer()
                if let onOpen {
                    Button("全部灵感", action: onOpen)
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                TextField("记下一个想法，按回车保存", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                ForEach(ideas.prefix(Self.shown)) { idea in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(idea.text)
                            .font(.callout)
                            .foregroundStyle(t.onSurface)
                            .lineLimit(2)
                        if let created = idea.createdAt {
                            Text(Self.relative(created, now: now))
                                .font(.caption)
                                .foregroundStyle(t.onSurfaceVariant)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { onOpen?() }
                }
                if ideas.count > Self.shown {
                    Text("还有 \(ideas.count - Self.shown) 条")
                        .font(.caption)
                        .foregroundStyle(t.onSurfaceVariant)
                }
            }
            .todayPanel(t)
        }
    }

    /// 「2小时前」。
    static func relative(_ date: Date, now: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        return formatter.localizedString(for: min(date, now), relativeTo: now)
    }

    private func add() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onAdd(trimmed)
        text = ""
    }
}

// MARK: - Lifi 今日建议

/// 打开 Lifi 对话，请它按任务、习惯和日程排一个今天的做事顺序。
struct TodayLifiCard: View {
    var onPlan: () -> Void
    @Environment(\.palette) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TodaySectionTitle(title: String(localized: "Lifi 今日建议"))
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.purple)
                VStack(alignment: .leading, spacing: 8) {
                    Text("让 Lifi 根据进行中的任务、今天的习惯和日程，排一个今天的做事顺序。日历中今天的安排会随请求一起发给 Lifi。")
                        .font(.callout)
                        .foregroundStyle(t.onSurfaceVariant)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("安排今天", systemImage: "sparkles", action: onPlan)
                        .buttonStyle(.borderedProminent)
                        .tint(.purple)
                }
            }
            .todayPanel(t)
        }
    }
}
