import SwiftUI

/// 新建的习惯今天不用打卡时，主窗口底部说明它在哪里，并能直接打开。
struct CreatedHabitHint: View {
    let model: AppModel

    var body: some View {
        ZStack {
            if let habit = model.createdHabit {
                CreatedHabitCapsule(name: habit.name, reason: HabitTexts.reason(habit) ?? "",
                                    onShow: { model.showCreatedHabit() }, onClose: { model.createdHabit = nil })
                    // 「撤销完成」也在这个位置，同时出现时放在它上面。
                    .padding(.bottom, model.undoCompletion == nil ? 76 : 124)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.createdHabit)
    }
}

struct CreatedHabitCapsule: View {
    let name: String
    let reason: String
    var onShow: () -> Void = {}
    var onClose: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            Label {
                Text(verbatim: String(localized: "已保存「\(name)」"))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: "· \(reason)")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
            } icon: {
                Image(systemName: "checkmark.circle.fill")
            }
            Button("在全部习惯中查看", action: onShow)
                .buttonStyle(.borderless)
                .fixedSize()
            Button(action: onClose) { Image(systemName: "xmark").font(.caption.weight(.semibold)) }
                .buttonStyle(.borderless)
                .help("关闭")
                .accessibilityLabel("关闭")
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .frame(height: 38)
        .deadlinerGlass(in: Capsule())
        .padding(.horizontal, 24)
    }
}
