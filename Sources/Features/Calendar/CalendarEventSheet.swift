import SwiftUI

@MainActor
protocol CalendarEventTarget {
    var hasReadAccess: Bool { get }
    var defaultCalendarId: String? { get }
    func requestAccess() async throws
    func writableCalendars() -> [CalendarBridge.Calendar_]
    func save(_ new: CalendarBridge.NewEvent) throws -> CalendarBridge.SaveResult
}

extension CalendarBridge: CalendarEventTarget {}

/// 把任务加入系统日历前的确认：选日历、改时间、设提醒。只写日历，不改任务。
struct CalendarEventSheet: View {
    let draft: TaskDraft
    /// 从编辑窗口的「保存并添加到日历」进入：任务这时已经保存，要在窗口里写明。
    let taskSaved: Bool
    var target: any CalendarEventTarget = CalendarBridge.shared
    var defaults: UserDefaults = .standard
    /// 关闭窗口；添加成功时传入日历名称，取消时为 nil。
    var onClose: (String?) -> Void

    /// 提醒的常用档（提前的分钟数），0 为事件开始时。
    static let alarmChoices = [0, 5, 10, 15, 30, 60, 1440]

    @State private var calendars: [CalendarBridge.Calendar_] = []
    @State private var event: CalendarBridge.NewEvent
    @State private var loading = true
    /// 读不到日历的原因，占满整个窗口；`message` 是表单里的提示，改动后消失。
    @State private var accessError: CalendarBridge.BridgeError?
    @State private var message: String?

    init(draft: TaskDraft, taskSaved: Bool = false, target: any CalendarEventTarget = CalendarBridge.shared, defaults: UserDefaults = .standard,
         onClose: @escaping (String?) -> Void) {
        self.draft = draft
        self.taskSaved = taskSaved
        self.target = target
        self.defaults = defaults
        self.onClose = onClose
        let times = CalendarBridge.eventTimes(start: draft.startAt, due: draft.dueAt) ?? (Date(), Date())
        _event = State(initialValue: .init(title: draft.title.trimmingCharacters(in: .whitespacesAndNewlines), notes: CalendarBridge.eventNotes(draft),
                                           start: times.start, end: times.end, calendarId: "", alarmMinutes: 10))
    }

    /// 用户在表单里的改动；改了任何一项，提示就不再适用。
    private var edited: Binding<CalendarBridge.NewEvent> {
        Binding(get: { event }, set: { event = $0; message = nil })
    }
    private var hasInvalidDates: Bool { event.end < event.start }
    private var canSave: Bool { !loading && accessError == nil && !event.calendarId.isEmpty && !hasInvalidDates }

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView("正在读取日历…")
                } else if let accessError {
                    ContentUnavailableView {
                        Label("无法添加到日历", systemImage: "calendar.badge.exclamationmark")
                    } description: {
                        if taskSaved { Text("任务已保存。") }
                        Text(accessError.localizedDescription)
                    } actions: {
                        if accessError == .denied {
                            Button("打开系统设置") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                            }
                        }
                    }
                } else {
                    form
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("添加到日历")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(taskSaved ? "关闭" : "取消") { onClose(nil) } }
                ToolbarItem(placement: .confirmationAction) { Button("添加", action: save).disabled(!canSave) }
            }
        }
        .frame(width: 440, height: 440)
        .task {
            // 被拒绝时下面的 reload 会显示原因。
            try? await target.requestAccess()
            reload()
        }
        // 在系统设置里改了权限、在「日历」里加了日历，切回来就更新。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !loading { reload() }
        }
    }

    private var form: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                    if taskSaved { Text("任务已保存。").foregroundStyle(.secondary) }
                }
                Picker("日历", selection: edited.calendarId) {
                    if event.calendarId.isEmpty { Text("请选择日历").tag("") }
                    ForEach(Dictionary(grouping: calendars, by: \.source).sorted { $0.key < $1.key }, id: \.key) { source, items in
                        Section(source) {
                            ForEach(items) { Text($0.title).tag($0.id) }
                        }
                    }
                }
            }
            Section {
                LabeledContent("开始") { DeadlinerDatePicker(selection: edited.start) }
                LabeledContent("结束") { DeadlinerDatePicker(selection: edited.end) }
                if hasInvalidDates {
                    Text("结束时间不能早于开始时间").font(.callout).foregroundStyle(.red)
                }
                Picker("提醒", selection: edited.alarmMinutes) {
                    Text("无").tag(Int?.none)
                    Divider()
                    ForEach(Self.alarmChoices, id: \.self) { Text(Self.alarmTitle($0)).tag(Optional($0)) }
                }
                if let minutes = event.alarmMinutes, event.start.addingTimeInterval(-Double(minutes) * 60) <= Date() {
                    Text("这个提醒时间已经过去，不会再提醒").font(.callout).foregroundStyle(.secondary)
                }
            } footer: {
                Text("只在日历里新建一个事件。之后修改任务，日历里的事件不会跟着变。")
            }
            if let message {
                Section { Text(message).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
    }

    static func alarmTitle(_ minutes: Int) -> String {
        switch minutes {
        case 0: String(localized: "事件开始时")
        case 60: String(localized: "提前 1 小时")
        case 1440: String(localized: "提前 1 天")
        default: String(localized: "提前 \(minutes) 分钟")
        }
    }

    private func reload() {
        loading = false
        let hadNone = calendars.isEmpty
        calendars = target.hasReadAccess ? target.writableCalendars() : []
        accessError = !target.hasReadAccess ? .denied : calendars.isEmpty ? .noCalendar : nil
        guard accessError == nil, !calendars.contains(where: { $0.id == event.calendarId }) else { return }
        if !event.calendarId.isEmpty {
            // 选好的日历已被删除或变成只读：请用户重新选，不替他换成另一个。
            event.calendarId = ""
            message = CalendarBridge.BridgeError.calendarUnavailable.localizedDescription
        } else if hadNone {
            event.calendarId = CalendarBridge.preferredCalendar(calendars, lastUsed: defaults.string(forKey: CalendarBridge.lastUsedKey),
                                                                systemDefault: target.defaultCalendarId) ?? ""
        }
    }

    private func save() {
        do {
            switch try target.save(event) {
            case .saved(let calendar):
                defaults.set(event.calendarId, forKey: CalendarBridge.lastUsedKey)
                onClose(calendar)
            case .duplicate(let calendar):
                message = String(localized: "日历「\(calendar)」中已有这个事件")
            }
        } catch {
            reload()
            message = error.localizedDescription
        }
    }
}
