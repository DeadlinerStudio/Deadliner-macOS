import SwiftUI

/// 旧版「整理成任务」可能只标记了已整理。允许逐条取回原文，不推断历史任务的归属。
struct OrganizedIdeasSheet: View {
    let store: CaptureStore
    @Environment(\.dismiss) private var dismiss
    @State private var items: [CaptureStore.Idea] = []
    @State private var search = ""
    @State private var pending: CaptureStore.Idea?
    @State private var changed = false

    private var results: [CaptureStore.Idea] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? items : items.filter { $0.text.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("已整理的灵感", systemImage: "clock.arrow.circlepath")
                .font(.title2.bold())
            Text("如果整理后找不到任务或习惯，可以在这里找回原文。恢复前请先检查是否已创建。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("搜索灵感", text: $search)
                .textFieldStyle(.roundedBorder)
            let visible = results
            if visible.isEmpty {
                ContentUnavailableView(items.isEmpty ? "暂无已整理的灵感" : "没有匹配的灵感",
                                       systemImage: items.isEmpty ? "tray" : "magnifyingglass")
            } else {
                List(visible) { idea in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: idea.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            if let date = idea.updatedAt {
                                Text(date, format: .dateTime.year().month().day().hour().minute())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("恢复到未整理") { pending = idea }
                                .accessibilityValue(Text(verbatim: String(idea.text.prefix(60))))
                        }
                    }
                    .padding(.vertical, 6)
                }
                .listStyle(.bordered)
            }
            HStack {
                Spacer()
                Button("关闭", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 520, height: 480)
        .onAppear { items = store.organizedIdeas() }
        .confirmationDialog("恢复这条灵感？", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { idea in
            Button("恢复到未整理") {
                if store.restore(idea) {
                    store.searchText = ""
                    dismiss()
                } else {
                    items = store.organizedIdeas()
                    changed = true
                }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("已创建的任务和习惯会保留。启用同步后，恢复也会同步到其他设备。")
        }
        .alert("灵感已更新", isPresented: $changed) {
            Button("好") {}
        } message: {
            Text("列表已刷新，请重新确认要恢复的内容。")
        }
    }
}
