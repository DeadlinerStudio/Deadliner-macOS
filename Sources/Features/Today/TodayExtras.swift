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
            AgendaEntry(id: "event-\($0.id)", title: $0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? String(localized: "日历事件") : $0.title,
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
    @MainActor
    static func briefRequest(now: Date, load: (Date) -> TodayCalendar) -> String {
        // The user can exclude a calendar or revoke access while this view remains open.
        // Never send the event list cached for display.
        lifiPrompt(now: now, events: load(now).events)
    }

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

    /// 英文的「Multi-day」比中文「跨天」和 24 小时制的时间宽。
    static let timeWidth: CGFloat = AppLanguage.isEnglish ? 48 : 40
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
        let open: (() -> Void)?
        if case .task(let task) = entry.kind, let onOpenTask { open = { onOpenTask(task) } }
        else { open = nil }
        return HStack(alignment: .top, spacing: 10) {
            Text(timeLabel(entry))
                .font(.caption.monospacedDigit())
                .foregroundStyle(t.onSurfaceVariant)
                .lineLimit(1)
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
        .accessibilityElement(children: .combine)
        .modifier(CardActivation(title: entry.title, open: open))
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

/// 随手记一条灵感，并显示最近的几条。与任务、习惯卡片相同的大圆角卡片；用灯泡的黄色，
/// 不用「灵感」页的第三色（在「今天」页上它是「今天到期」的颜色，容易看混）。
struct TodayIdeasCard: View {
    let ideas: [CaptureStore.Idea]
    let now: Date
    /// 与灵感页共用的草稿。
    @Binding var text: String
    var onAdd: (String) -> Void
    var onOpen: (() -> Void)?
    @Environment(\.palette) private var t

    static let shown = 3
    static let tint = Color.yellow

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
            VStack(spacing: MiuixCard.gap) {
                composer
                ForEach(ideas.prefix(Self.shown)) { idea in
                    TodayIdeaRow(idea: idea, now: now, onOpen: onOpen)
                }
                if ideas.count > Self.shown {
                    Button("还有 \(ideas.count - Self.shown) 条") { onOpen?() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .foregroundStyle(t.onSurfaceVariant)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 4)
                }
            }
        }
    }

    private var composer: some View {
        HStack(spacing: 10) {
            Image(systemName: "lightbulb")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Self.tint)
            // 在别处写的草稿可能有好几行，单行输入框会显示不全。
            TextField("记下一个想法，按回车保存", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .font(.system(size: 14))
                .onSubmit(add)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("保存灵感", systemImage: "arrow.up.circle.fill", action: add)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.system(size: 20))
                    .foregroundStyle(Self.tint)
                    .help("保存灵感")
            }
        }
        .padding(.horizontal, MiuixCard.padX)
        .padding(.vertical, 12)
        .frame(minHeight: 48)
        .miuixCardBackground(Self.tint, palette: t, opacity: 0.08)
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

/// 一条灵感：粗体正文（最多两行）与记下的时间；点按打开灵感页。
private struct TodayIdeaRow: View {
    let idea: CaptureStore.Idea
    let now: Date
    var onOpen: (() -> Void)?
    @Environment(\.palette) private var t

    var body: some View {
        Button { onOpen?() } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: idea.text)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(t.onSurface)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let created = idea.createdAt {
                    Text(TodayIdeasCard.relative(created, now: now))
                        .font(.system(size: 12))
                        .foregroundStyle(t.onSurfaceVariant)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, MiuixCard.padX)
            .padding(.vertical, MiuixCard.padY)
            .miuixCardBackground(TodayIdeasCard.tint, palette: t, opacity: 0.18)
        }
        .buttonStyle(.plain)
        .cardHoverLift()
        .help("打开灵感")
    }
}

// MARK: - Lifi 今日建议

/// 「安排今天」这一轮的状态（来自 `LifiAssistantStore.brief`）。
struct TodayLifiBrief: Equatable {
    struct Approval: Equatable {
        var id: String
        var title: String
        var detail: String
        /// 读取类的请求可以记住本会话或永久开启。
        var isRead: Bool
    }

    enum Phase: Equatable {
        case running(String?)
        case approval(Approval)
        case done
        case failed(String)
    }

    var phase: Phase
    /// Lifi 的回复（逐字出现）。
    var reply: String
    /// Lifi 提出的任务、习惯条数（在对话窗口里添加）。
    var proposals: Int
    /// 用户停止了这一轮，或回答时应用退出了。
    var stopped = false
    var date: Date?
}

/// 请 Lifi 按任务、习惯和日程排一个今天的做事顺序；思考、确认和结果都直接显示在卡片里，
/// 需要追问时「在 Lifi 中继续」打开对话（这一轮也在对话里）。
struct TodayLifiCard: View {
    struct Actions {
        /// Lifi 正在回答其他问题时不能开始。
        var canStart: Bool
        var plan: () -> Void
        var stop: () -> Void
        var resolve: (String, LifiAssistantStore.Approval) -> Void
        var openLifi: (() -> Void)?
    }

    /// 今天还没有安排过时为 nil。
    let brief: TodayLifiBrief?
    let actions: Actions
    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0
    @Environment(\.palette) private var t

    /// 回复超过这么多行时折叠，点「展开」看全部（卡片不会把右栏撑得太长）。
    static let collapsedLines = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                TodaySectionTitle(title: String(localized: "Lifi 今日建议"), detail: brief?.date.map { TodayPlan.clock($0) })
                Spacer()
                if brief != nil, let openLifi = actions.openLifi {
                    Button("在 Lifi 中继续", action: openLifi)
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                if let brief {
                    if !brief.reply.isEmpty { reply(brief.reply) }
                    phase(brief)
                } else {
                    intro
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .miuixCardBackground(.purple, palette: t, opacity: 0.1)
        }
    }

    /// 回复正文；超过 `collapsedLines` 行时折叠（比较限制行数前后的高度判断是否被截断）。
    private func reply(_ text: String) -> some View {
        let attributed = LifiMarkdown.attributed(text)
        func body(_ limit: Int?) -> some View {
            Text(attributed)
                .font(.system(size: 13))
                .foregroundStyle(t.onSurface)
                .lineSpacing(3)
                .lineLimit(limit)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        return VStack(alignment: .leading, spacing: 6) {
            body(expanded ? nil : Self.collapsedLines)
                .textSelection(.enabled)
                .measuredHeight { shownHeight = $0 }
                .background(alignment: .top) {
                    body(nil).hidden().measuredHeight { fullHeight = $0 }
                }
            if expanded || fullHeight > shownHeight + 1 {
                Button(expanded ? "收起" : "展开") { withAnimation(.easeOut(duration: 0.2)) { expanded.toggle() } }
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.semibold))
            }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.purple)
                Text("让 Lifi 根据进行中的任务、今天的习惯和日程，排一个今天的做事顺序。日历中今天的安排会随请求一起发给 Lifi。")
                    .font(.callout)
                    .foregroundStyle(t.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
            }
            planButton
        }
    }

    private var planButton: some View {
        HStack(spacing: 8) {
            Button("安排今天", systemImage: "sparkles", action: actions.plan)
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .disabled(!actions.canStart)
            if !actions.canStart {
                Text("Lifi 正在回答其他问题")
                    .font(.caption)
                    .foregroundStyle(t.onSurfaceVariant)
            }
        }
    }

    @ViewBuilder
    private func phase(_ brief: TodayLifiBrief) -> some View {
        switch brief.phase {
        case .running(let status):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(status ?? String(localized: "Lifi 正在思考…"))
                    .font(.callout)
                    .foregroundStyle(t.onSurfaceVariant)
                    .lineLimit(2)
                Spacer(minLength: 4)
                Button("停止", action: actions.stop)
                    .controlSize(.small)
            }
        case .approval(let approval):
            VStack(alignment: .leading, spacing: 6) {
                Label(approval.title, systemImage: "hand.raised.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(t.onSurface)
                if !approval.detail.isEmpty {
                    Text(approval.detail)
                        .font(.caption)
                        .foregroundStyle(t.onSurfaceVariant)
                        .fixedSize(horizontal: false, vertical: true)
                }
                FlowLayout(spacing: 8) {
                    Button("允许一次") { actions.resolve(approval.id, .once) }
                        .buttonStyle(.borderedProminent)
                        .tint(.purple)
                    if approval.isRead {
                        Button("记住本会话") { actions.resolve(approval.id, .session) }
                        Button("永久开启") { actions.resolve(approval.id, .always) }
                    }
                    Button("拒绝", role: .cancel) { actions.resolve(approval.id, .deny) }
                }
                .controlSize(.small)
                .padding(.top, 2)
            }
        case .done:
            if brief.stopped || (brief.reply.isEmpty && brief.proposals == 0) {
                Text(brief.stopped ? "已停止" : "Lifi 这次没有给出建议。")
                    .font(.callout)
                    .foregroundStyle(t.onSurfaceVariant)
            }
            if brief.proposals > 0 {
                Label("Lifi 提出了 \(brief.proposals) 条任务或习惯，可以在 Lifi 中添加", systemImage: "plus.circle")
                    .font(.caption)
                    .foregroundStyle(t.onSurfaceVariant)
            }
            Button("重新安排", systemImage: "arrow.clockwise", action: actions.plan)
                .controlSize(.small)
                .disabled(!actions.canStart)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(t.error)
                .fixedSize(horizontal: false, vertical: true)
            Button("重试", systemImage: "arrow.clockwise", action: actions.plan)
                .controlSize(.small)
                .disabled(!actions.canStart)
        }
    }
}

/// Lifi 回复里常见的 Markdown：行内样式（粗体、代码、链接）照常显示，标题改成粗体，列表符号改成「•」，换行保留。
enum LifiMarkdown {
    static func attributed(_ text: String) -> AttributedString {
        let lines = text.components(separatedBy: "\n").map { line -> String in
            let indent = String(line.prefix { $0 == " " })
            let body = line.dropFirst(indent.count)
            if let range = body.range(of: "^#{1,6}\\s+", options: .regularExpression) {
                let title = body[range.upperBound...].trimmingCharacters(in: .whitespaces)
                return title.isEmpty ? "" : indent + "**" + title.replacingOccurrences(of: "**", with: "") + "**"
            }
            if body.hasPrefix("- ") || body.hasPrefix("* ") || body.hasPrefix("+ ") {
                return indent + "• " + body.dropFirst(2)
            }
            return line
        }
        let source = lines.joined(separator: "\n")
        return (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}
