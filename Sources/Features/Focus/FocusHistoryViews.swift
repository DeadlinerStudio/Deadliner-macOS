import SwiftUI

/// 从专注记录打开的内容。专注页、目标历史和任务、习惯窗口共用，都由 `focusSheets` 弹出。
enum FocusRoute: Equatable {
    case session(FocusStore.Session, adjusting: Bool = false)
    case history(FocusStore.Target, title: String)
    case delete(FocusStore.Session)
}

/// 记录要重新读取的条件：数据变了，或要显示更多条。
struct FocusHistoryRequest: Equatable {
    let version: Int
    let limit: Int
}

extension View {
    /// 弹出记录详情、目标历史和删除确认。弹窗里再打开的弹窗叠在上面，Esc 只关闭最上面的一个。
    func focusSheets(_ route: Binding<FocusRoute?>) -> some View { modifier(FocusSheets(route: route)) }

    /// 删除一条记录前的确认；`completion` 收到失败原因，成功时为 nil。
    func focusDeletion(_ session: Binding<FocusStore.Session?>, store: FocusStore?, completion: @escaping (String?) -> Void) -> some View {
        confirmationDialog("删除这条专注记录？", isPresented: Binding(get: { session.wrappedValue != nil }, set: { if !$0 { session.wrappedValue = nil } }),
                           presenting: session.wrappedValue) { target in
            Button("删除", role: .destructive) { store?.delete(target, completion: completion) }
        } message: { target in
            Text("「\(target.displayTitle)」\(FocusTexts.exact(target.durationSeconds))。删除会同步到其他设备；已经完成的任务和习惯打卡不会撤销。")
        }
    }
}

private struct FocusSheets: ViewModifier {
    @Binding var route: FocusRoute?
    @State private var errorMessage: String?
    @Environment(\.focusStore) private var store

    private enum Sheet: Identifiable {
        case session(FocusStore.Session, adjusting: Bool)
        case history(FocusStore.Target, title: String)

        var id: String {
            switch self {
            case .session(let session, _): "session-\(session.id)"
            case .history(let target, _): "history-\(target.isHabit)-\(target.id)"
            }
        }
    }

    private var sheet: Sheet? {
        switch route {
        case .session(let session, let adjusting): .session(session, adjusting: adjusting)
        case .history(let target, let title): .history(target, title: title)
        case .delete, nil: nil
        }
    }

    private var pendingDelete: FocusStore.Session? {
        if case .delete(let session) = route { session } else { nil }
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { sheet }, set: { if $0 == nil { route = nil } })) { sheet in
                if let store {
                    Group {
                        switch sheet {
                        case .session(let session, let adjusting):
                            FocusSessionSheet(store: store, session: session, adjusting: adjusting) { route = nil }
                        case .history(let target, let title):
                            FocusHistorySheet(store: store, target: target, title: title) { route = nil }
                        }
                    }
                    .deadlinerTheme()
                }
            }
            .focusDeletion(Binding(get: { pendingDelete }, set: { if $0 == nil, pendingDelete != nil { route = nil } }), store: store) { errorMessage = $0 }
            .alert("操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
    }
}

/// 按日期分组的专注记录，放在惰性列表（`LazyVStack(spacing: 0)`）里；滚动到底时继续加载更早的。
/// 日期标题和每条记录都是列表的直接子视图：只建看得见的行，高度也接近，拖动滚动条跳到很远的地方时不会出现空白。
struct FocusHistoryList: View {
    let history: FocusStore.History?
    var loadError: String?
    /// 只列一个目标的记录时，每行以时间开头，不重复名称。
    var singleTarget = false
    var onRetry: () -> Void = {}
    /// 参数是接下来总共要显示的条数。
    var onLoadMore: (Int) -> Void = { _ in }
    var onOpen: (FocusRoute) -> Void = { _ in }
    @Environment(\.palette) private var t

    /// 列表里的一行：日期标题（`session` 为 nil）或一条记录。
    private struct Entry: Identifiable {
        let id: String
        let day: FocusStore.Day
        var session: FocusStore.Session?
        var isFirst = false
        var isLast = false
    }

    var body: some View {
        if let loadError {
            FocusBlock {
                HStack(spacing: 12) {
                    Label(history == nil ? "专注记录读取失败" : "专注记录更新失败，显示的是上次的内容", systemImage: "exclamationmark.triangle")
                        .help(loadError)
                    Spacer(minLength: 0)
                    Button("重试", action: onRetry)
                }
                .padding(12)
            }
            .padding(.bottom, FocusBlockLayout.spacing)
        }
        if let history {
            if history.count == 0 {
                FocusBlock {
                    Label("还没有专注记录", systemImage: "timer")
                        .foregroundStyle(t.onSurfaceVariant)
                        .padding(.vertical, 32)
                }
            } else {
                Text("全部记录 · \(history.count) 条")
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal, FocusBlockLayout.inset)
                    .accessibilityAddTraits(.isHeader)
                ForEach(entries(history)) { entry in
                    if let session = entry.session { row(session, entry) } else { header(entry.day) }
                }
                if history.hasMore {
                    // 每次加载后换一个标识：窗口很高、它仍然看得见时也会继续加载。
                    ProgressView("正在加载更早的记录…")
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.top, FocusBlockLayout.spacing)
                        .id(history.shownCount)
                        .onAppear { onLoadMore(history.shownCount + FocusStore.pageSize) }
                }
            }
        } else if loadError == nil {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 32)
        }
    }

    private func entries(_ history: FocusStore.History) -> [Entry] {
        history.days.flatMap { day in
            [Entry(id: day.date, day: day)] + day.sessions.map {
                Entry(id: $0.id, day: day, session: $0, isFirst: $0.id == day.sessions.first?.id, isLast: $0.id == day.sessions.last?.id)
            }
        }
    }

    private func header(_ day: FocusStore.Day) -> some View {
        HStack(spacing: 12) {
            Text(FocusTexts.dayTitle(day.date)).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Text(FocusTexts.counted(FocusTexts.duration(day.seconds), day.count))
                .font(.callout).monospacedDigit().foregroundStyle(t.onSurfaceVariant)
        }
        .padding(.horizontal, FocusBlockLayout.inset)
        .padding(.top, 18)
        .padding(.bottom, 8)
    }

    private func row(_ session: FocusStore.Session, _ entry: Entry) -> some View {
        Button { onOpen(.session(session)) } label: {
            FocusSessionRow(session: session, heading: singleTarget ? FocusTexts.timeRange(session) : nil)
        }
        .buttonStyle(FocusRowButtonStyle())
        .overlay(alignment: .top) { if !entry.isFirst { Divider().padding(.horizontal, FocusBlockLayout.inset) } }
        .focusBlockBackground(top: entry.isFirst, bottom: entry.isLast)
        .focusSessionMenu(session, onOpen: onOpen)
    }
}

private extension View {
    func focusSessionMenu(_ session: FocusStore.Session, onOpen: @escaping (FocusRoute) -> Void) -> some View {
        contextMenu {
            Button("查看详情", systemImage: "info.circle") { onOpen(.session(session)) }
            Button("调整时长…", systemImage: "timer") { onOpen(.session(session, adjusting: true)) }.disabled(session.maximumSeconds <= 1)
            Divider()
            Button("删除…", systemImage: "trash", role: .destructive) { onOpen(.delete(session)) }
        }
    }
}

/// 一条记录。`heading` 不为 nil 时代替目标名称（所在界面已经写明是哪个任务或习惯）。
struct FocusSessionRow: View {
    let session: FocusStore.Session
    var heading: String?
    @Environment(\.palette) private var t

    var body: some View {
        HStack(spacing: 10) {
            if heading == nil { FocusTargetIcon(isHabit: session.target.isHabit) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: heading ?? session.displayTitle).lineLimit(1).monospacedDigit()
                    // 超前、提前完成的任务加一个与卡片同色的标签。
                    if heading == nil, let timing = session.timing, timing == .ahead || timing == .early {
                        let color = timing.status.solid(t)
                        Text(timing.title)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(color.opacity(0.15), in: Capsule())
                            .fixedSize()
                    }
                }
                Text([heading == nil ? FocusTexts.timeRange(session) : nil,
                      session.isCountdown ? String(localized: "倒计时") : String(localized: "正计时"),
                      FocusTexts.completion(session.completionKind)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(t.onSurfaceVariant)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(FocusTexts.duration(session.durationSeconds)).font(.callout.weight(.semibold)).monospacedDigit().fixedSize()
            FocusChevron()
        }
        .contentShape(Rectangle())
    }
}

/// 一个任务或习惯自己的全部专注记录。
struct FocusHistorySheet: View {
    let store: FocusStore
    let target: FocusStore.Target
    let title: String
    var onClose: () -> Void
    @State private var history: FocusStore.History?
    @State private var limit = FocusStore.pageSize
    @State private var route: FocusRoute?
    @Environment(\.palette) private var t

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        FocusTargetIcon(isHabit: target.isHabit)
                        Text(verbatim: history?.days.first?.sessions.first?.displayTitle ?? title)
                            .font(.title3.weight(.bold)).lineLimit(2).textSelection(.enabled)
                        Spacer(minLength: 12)
                        if let history {
                            Text("累计 \(FocusTexts.duration(history.seconds))").monospacedDigit().foregroundStyle(t.onSurfaceVariant).fixedSize()
                        }
                    }
                    .padding(.horizontal, FocusBlockLayout.inset)
                    .padding(.bottom, FocusBlockLayout.spacing)
                    FocusHistoryList(history: history, loadError: store.loadError, singleTarget: true, onRetry: store.retry,
                                     onLoadMore: { limit = $0 }, onOpen: { route = $0 })
                }
                .padding(20)
            }
            .navigationTitle(target.isHabit ? "习惯的专注记录" : "任务的专注记录")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭", action: onClose) } }
        }
        .frame(width: 480, height: 560)
        .task(id: FocusHistoryRequest(version: store.version, limit: limit)) {
            if let latest = await store.history(limit: limit, target: target), !_Concurrency.Task.isCancelled { history = latest }
        }
        .focusSheets($route)
    }
}

/// 任务、习惯窗口「专注」一栏里的统计：今天、累计；`route` 不为 nil 时再列最近几条记录，点开看详情。
struct FocusTargetRows: View {
    let target: FocusStore.Target
    var route: Binding<FocusRoute?>?
    @State private var history: FocusStore.History?
    @Environment(\.focusStore) private var store
    private static let recentCount = 5

    var body: some View {
        if let store {
            LabeledContent("今天专注", value: value(history?.todaySeconds, store))
                .task(id: store.version) {
                    if let latest = await store.history(limit: Self.recentCount, target: target), !_Concurrency.Task.isCancelled { history = latest }
                }
            LabeledContent("累计专注", value: value(history?.seconds, store))
            if let route, let history {
                ForEach(history.days.flatMap(\.sessions)) { session in
                    Button { route.wrappedValue = .session(session) } label: {
                        FocusSessionRow(session: session, heading: heading(session))
                    }
                    .buttonStyle(.plain)
                    .focusSessionMenu(session) { route.wrappedValue = $0 }
                }
                if history.hasMore {
                    Button("查看全部 \(history.count) 条记录…") {
                        route.wrappedValue = .history(target, title: history.days.first?.sessions.first?.title ?? "")
                    }
                }
            }
        }
    }

    private func value(_ seconds: Int?, _ store: FocusStore) -> String {
        seconds.map(FocusTexts.duration) ?? (store.loadError == nil ? "—" : String(localized: "读取失败"))
    }

    private func heading(_ session: FocusStore.Session) -> String {
        [session.startedAt.map(FocusTexts.dayTitle), FocusTexts.timeRange(session)].compactMap { $0 }.joined(separator: " ")
    }
}
