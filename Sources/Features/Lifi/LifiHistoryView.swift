import SwiftUI

/// 工具栏「对话历史」弹出的列表。删除前的确认由窗口负责：弹出框会先关掉。
struct LifiHistoryList: View {
    let history: [LifiConversation]
    let open: (LifiConversation) -> Void
    let delete: (LifiConversation) -> Void
    let clear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(history.isEmpty ? "对话历史" : "对话历史 · \(history.count)").font(.headline)
                Spacer()
                if !history.isEmpty { Button("全部清空…", action: clear).controlSize(.small) }
            }
            .padding(.horizontal, 8)
            if history.isEmpty {
                Text("还没有历史对话。开始新对话时，上一段会留在这里。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
            } else {
                Text("保留最近 \(LifiConversation.historyLimit) 段，只能查看。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(history) { conversation in
                            Row(conversation: conversation, open: { open(conversation) }, delete: { delete(conversation) })
                        }
                    }
                }
                .frame(maxHeight: 360)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(width: 320)
    }

    private struct Row: View {
        let conversation: LifiConversation
        let open: () -> Void
        let delete: () -> Void
        @State private var hovering = false

        var body: some View {
            HStack(spacing: 4) {
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(conversation.title).lineLimit(1)
                        Text(conversation.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(conversation.title)
                Button("删除这段对话", systemImage: "trash", action: delete)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("删除这段对话")
                    .opacity(hovering ? 1 : 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(hovering ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .onHover { hovering = $0 }
            .contextMenu {
                Button("打开", action: open)
                Button("删除…", role: .destructive, action: delete)
            }
        }
    }
}

extension LifiConversation {
    /// 「12月22日 15:04 · 6 条」
    var subtitle: String {
        updatedAt.formatted(date: .abbreviated, time: .shortened) + " · " + String(localized: "\(messages.count) 条消息")
    }
}

/// 只读查看一段历史对话，代替窗口里的当前对话。
struct LifiHistoryDetail: View {
    let conversation: LifiConversation
    let delete: () -> Void
    let close: () -> Void
    @Environment(\.palette) private var t

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(conversation.title).font(.headline).lineLimit(1)
                    Text("历史对话 · 只读").font(.caption).foregroundStyle(.secondary)
                    + Text(verbatim: " · " + conversation.subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("删除…", role: .destructive, action: delete)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            LifiTranscript(messages: conversation.messages) { EmptyView() }
                .id(conversation.id)
            Divider()
            Button("返回当前对话", action: close)
                .keyboardShortcut(.cancelAction)
                .controlSize(.large)
                .padding(12)
        }
    }
}
