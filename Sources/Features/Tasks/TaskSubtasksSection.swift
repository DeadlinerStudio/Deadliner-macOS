import SwiftUI

/// 任务详情里的子任务：进度条、未完成的（点文字直接改，可删除）、添加，以及收起来的已完成项。每次改动立即保存。
struct TaskSubtasksSection: View {
    let subtasks: [TaskDraft.Subtask]
    /// 正在专注计时的任务只能查看。
    let isLocked: Bool
    /// 正在改的子任务和输入中的文字；由详情持有，关闭或编辑前先保存。
    @Binding var editing: SubtaskEdit?
    @Binding var newSubtask: String
    @Binding var showsCompleted: Bool
    var onToggle: (TaskDraft.Subtask) -> Void
    /// 保存 `editing`。
    var onCommit: () -> Void
    var onAdd: () -> Void
    var onDelete: (TaskDraft.Subtask) -> Void

    @State private var pendingDelete: TaskDraft.Subtask?
    @FocusState private var focused: String?
    @Environment(\.palette) private var t

    var body: some View {
        let completed = subtasks.filter(\.isCompleted)
        Section {
            if subtasks.isEmpty {
                Text("还没有子任务").foregroundStyle(.secondary)
            } else {
                ProgressView(value: Double(completed.count), total: Double(subtasks.count))
                    .tint(t.primary)
                    .accessibilityLabel("子任务进度")
            }
            ForEach(subtasks.filter { !$0.isCompleted }) { row($0) }
            TextField("添加子任务", text: $newSubtask, prompt: Text("添加子任务，回车确认"))
                .labelsHidden()
                .onSubmit(onAdd)
                .disabled(isLocked)
            if !completed.isEmpty {
                Button { withAnimation(.easeOut(duration: 0.15)) { showsCompleted.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(showsCompleted ? 90 : 0))
                        Text("已完成 \(completed.count) 项")
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(showsCompleted ? "已展开" : "已收起")
                if showsCompleted { ForEach(completed) { row($0) } }
            }
        } header: {
            Text(subtasks.isEmpty ? "子任务" : "子任务（已完成 \(completed.count) / \(subtasks.count)）")
        }
        .confirmationDialog("确定要删除子任务「\(pendingDelete?.content ?? "")」吗？", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { subtask in
            Button("删除", role: .destructive) { onDelete(subtask) }
        } message: { _ in
            Text("启用同步后，删除也会同步到手机。")
        }
    }

    private func row(_ subtask: TaskDraft.Subtask) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle(subtask.content, isOn: Binding(get: { subtask.isCompleted }, set: { _ in onToggle(subtask) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
            if editing?.id == subtask.id {
                TextField("子任务", text: Binding(get: { editing?.content ?? "" }, set: { editing?.content = $0 }), axis: .vertical)
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .focused($focused, equals: subtask.id)
                    .onAppear { focused = subtask.id }
                    .onSubmit(onCommit)
                    .onExitCommand { editing = nil }
                    // 点到别的输入框也算改完。
                    .onChange(of: focused) { old, new in if old == subtask.id, new != subtask.id { onCommit() } }
            } else {
                Button {
                    onCommit()
                    editing = .init(subtask)
                } label: {
                    Text(subtask.content)
                        .strikethrough(subtask.isCompleted)
                        .foregroundStyle(subtask.isCompleted ? .secondary : .primary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("点按修改")
                .accessibilityHint("点按修改")
            }
            Button("删除子任务", systemImage: "xmark") { pendingDelete = subtask }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("删除子任务")
        }
        .disabled(isLocked)
        .contextMenu {
            if !isLocked { Button("删除子任务", systemImage: "trash", role: .destructive) { pendingDelete = subtask } }
        }
    }
}

/// 正在改的子任务。
struct SubtaskEdit: Equatable {
    let id: String
    let original: String
    var content: String

    init(_ subtask: TaskDraft.Subtask) {
        id = subtask.id
        original = subtask.content
        content = subtask.content
    }
}
