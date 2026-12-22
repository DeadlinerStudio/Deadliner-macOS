import SwiftUI

/// 是否跟着最新的内容滚动。回答逐字变长时跟着滚；用户往上翻看时停下，回到底部后继续。
@MainActor
@Observable
final class ScrollFollow {
    struct Position: Equatable {
        var offset: CGFloat = 0
        var content: CGFloat = 0
        var viewport: CGFloat = 0
        /// 离底部还有多远。
        var distance: CGFloat { content - viewport - offset }
    }

    /// 往下滚到离底部这么近时就算回到了底部。
    static let tolerance: CGFloat = 24
    private(set) var isFollowing = true
    @ObservationIgnored private(set) var position = Position()

    /// 返回 true 时应滚到底部。内容和窗口的大小变化不算用户在滚动。
    func update(_ now: Position) -> Bool {
        let last = position
        position = now
        let resized = now.content != last.content || now.viewport != last.viewport
        if now.offset < last.offset - 0.5, now.content >= last.content, now.viewport == last.viewport {
            set(now.distance <= 1)
        } else if now.distance <= 1 || (now.offset > last.offset && now.distance <= Self.tolerance) {
            set(true)
        }
        return isFollowing && resized && now.distance > 1
    }

    func resume() { set(true) }

    private func set(_ following: Bool) {
        if isFollowing != following { isFollowing = following }
    }
}

/// 一段对话的内容。`store` 为 nil 时是历史对话：从头开始看，没有可以点的按钮。
struct LifiTranscript<Welcome: View>: View {
    let messages: [LifiAssistantStore.Message]
    var store: LifiAssistantStore?
    @ViewBuilder var welcome: Welcome
    @State private var follow = ScrollFollow()

    private static var space: String { "lifi.transcript" }
    private static var end: String { "end" }

    var body: some View {
        let retryId = store?.retryMessageId
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if messages.isEmpty { welcome }
                    ForEach(messages) { message in
                        LifiMessageRow(message: message, store: store, canRetry: message.id == retryId)
                    }
                    if let store, store.isRunning, let status = store.status {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(status).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(Self.end)
                .onGeometryChange(for: CGRect.self) { [space = Self.space] in $0.frame(in: .named(space)) } action: { frame in
                    var next = follow.position
                    next.offset = -frame.minY
                    next.content = frame.height
                    moved(next, proxy)
                }
            }
            .coordinateSpace(.named(Self.space))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                var next = follow.position
                next.viewport = height
                moved(next, proxy)
            }
            // 自己发出新的一句时总是回到最新。
            .onChange(of: messages.last(where: \.isUser)?.id) {
                guard store != nil else { return }
                follow.resume()
                proxy.scrollTo(Self.end, anchor: .bottom)
            }
            .overlay(alignment: .bottom) {
                if store != nil {
                    LatestButton(follow: follow) {
                        follow.resume()
                        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.end, anchor: .bottom) }
                    }
                }
            }
        }
    }

    private func moved(_ position: ScrollFollow.Position, _ proxy: ScrollViewProxy) {
        if follow.update(position), store != nil { proxy.scrollTo(Self.end, anchor: .bottom) }
    }
}

/// 单独一个视图：滚动时只有它跟着变，不用重算整段对话。
private struct LatestButton: View {
    let follow: ScrollFollow
    let action: () -> Void

    var body: some View {
        if !follow.isFollowing {
            Button(action: action) {
                Label("回到最新", systemImage: "arrow.down")
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .deadlinerGlass(in: Capsule(), interactive: true)
            .help("滚到最新的内容，并继续跟随")
            .padding(.bottom, 10)
        }
    }
}

struct LifiMessageRow: View {
    let message: LifiAssistantStore.Message
    /// 历史对话为 nil，只显示内容。
    var store: LifiAssistantStore?
    var canRetry = false
    @Environment(\.palette) private var t

    var body: some View {
        switch message.kind {
        case .user(let text):
            HStack {
                Spacer(minLength: 60)
                Text(text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(t.primary.opacity(0.15), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        case .assistant(let text):
            Text(LocalizedStringKey(text))
                .textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(t.cardBase, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .leading)
        case .notice(let text):
            Label(text, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
        case .error(let text):
            failure(text)
        case .failed(let text):
            VStack(alignment: .leading, spacing: 8) {
                failure(text)
                retry("重试")
            }
        case .stopped:
            VStack(alignment: .leading, spacing: 8) {
                Label("已停止", systemImage: "stop.circle").font(.callout).foregroundStyle(.secondary)
                retry("重新处理")
            }
        case .approval(let id, let title, let detail, let resolved):
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                if !detail.isEmpty { Text(detail).font(.callout).foregroundStyle(.secondary) }
                if let resolved {
                    Text(resolved).font(.caption).foregroundStyle(.secondary)
                } else if let store {
                    // 英文四个按钮在默认窗口里一行放不下，换行显示（与「今天」页相同）。
                    FlowLayout(spacing: 8) {
                        Button("允许一次") { store.resolve(id, .once) }.buttonStyle(.borderedProminent)
                        if store.isReadApproval(id) {
                            Button("记住本会话") { store.resolve(id, .session) }
                            Button("永久开启") { store.resolve(id, .always) }
                        }
                        Button("拒绝", role: .cancel) { store.resolve(id, .deny) }
                    }
                }
            }
            .modifier(CardStyle())
        case .tasks(let proposals):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(proposals.count > 1 ? "批量任务：共 \(proposals.count) 条" : "任务").font(.headline)
                    Spacer()
                    if let store, proposals.count > 1, proposals.contains(where: { $0.addedId == nil && !$0.isClosed }) {
                        Button("全部添加") { store.addAllTasks(message: message.id) }
                    }
                }
                ForEach(proposals) { proposal in
                    card(title: proposal.draft.title, summary: Self.taskSummary(proposal.draft), note: proposal.draft.note,
                         isAdded: proposal.addedId != nil, isClosed: proposal.isClosed, add: "添加") {
                        store?.toggleTask(message: message.id, proposal: proposal.id)
                    }
                }
            }
            .modifier(CardStyle())
        case .habits(let proposals):
            VStack(alignment: .leading, spacing: 8) {
                Text(proposals.count > 1 ? "批量习惯：共 \(proposals.count) 条" : "习惯").font(.headline)
                ForEach(proposals) { proposal in
                    card(title: proposal.draft.name, summary: LifiAssistantView.habitSummary(proposal.draft), note: proposal.draft.note,
                         isAdded: proposal.addedId != nil, isClosed: proposal.isClosed, add: "建立") {
                        store?.toggleHabit(message: message.id, proposal: proposal.id)
                    }
                }
            }
            .modifier(CardStyle())
        }
    }

    private struct CardStyle: ViewModifier {
        @Environment(\.palette) private var t

        func body(content: Content) -> some View {
            content
                .padding(12)
                .background(t.fieldBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func failure(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(t.error)
    }

    @ViewBuilder
    private func retry(_ title: LocalizedStringKey) -> some View {
        if canRetry, let store {
            HStack(spacing: 8) {
                Button(title, systemImage: "arrow.clockwise") { store.retry() }
                    .controlSize(.small)
                    .help("用上一句话再发一次")
                if store.retryKeepsWrites {
                    Text("已经添加或修改的内容会保留，不会自动再添加一遍。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// 确认前要看到会保存的全部内容；长备注只显示前几行，悬停看全文。
    private func card(title: String, summary: String, note: String, isAdded: Bool, isClosed: Bool,
                      add: LocalizedStringKey, toggle: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(summary).font(.caption).foregroundStyle(.secondary)
                if !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("备注：\(note)").font(.caption).foregroundStyle(.secondary)
                        .lineLimit(3)
                        .help(note)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if isClosed || store == nil {
                Text(isAdded ? "已添加" : "已失效").font(.caption).foregroundStyle(.secondary)
                    .help(isAdded ? "" : "没有添加的草案在重新打开应用、开始新对话或重新处理后失效。需要时请再发一次。")
            } else {
                Button(isAdded ? "撤回" : add, action: toggle)
            }
        }
    }

    /// 「开始：…」「截止：…」；不是今年的写出年份，免得看不出年份错了。
    static func taskSummary(_ draft: TaskDraft) -> String {
        func time(_ date: Date) -> String {
            let format = Date.FormatStyle.dateTime.month().day().weekday(.abbreviated).hour().minute()
            return date.formatted(Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) ? format : format.year())
        }
        let due = draft.dueAt.map { String(localized: "截止：") + time($0) } ?? String(localized: "未设置截止时间")
        return draft.startAt.map { String(localized: "开始：") + time($0) + "\n" + due } ?? due
    }
}
