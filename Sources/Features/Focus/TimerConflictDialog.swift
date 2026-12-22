import SwiftUI

/// 对正在专注计时的任务或习惯执行完成、放弃、归档、删除时的确认：先结束专注再继续。
/// 主窗口和会引出冲突的弹窗（任务详情、分类详情）各挂一份；弹窗打开时挂在主窗口上的确认框弹不出来，
/// 所以只有最上面的那一份 `active`。
struct TimerConflictDialog: ViewModifier {
    let active: Bool
    @State private var errorMessage: String?
    @Environment(\.appModel) private var model

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                model?.timerConflict.map { "「\($0.title)」正在专注计时" } ?? "",
                isPresented: Binding(get: { active && model?.timerConflict != nil }, set: { if !$0 { model?.timerConflict = nil } }),
                presenting: model?.timerConflict
            ) { conflict in
                Button("结束专注并继续") {
                    model?.resolveTimerConflict(conflict) { message in
                        errorMessage = message
                        if let model, message == nil { model.taskList.closeDetail(of: conflict.targetId, commands: model.taskCommands) }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text("会先结束并保存这次专注，再执行刚才的操作。")
            }
            .alert("无法完成操作", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("好") {}
            } message: {
                Text(errorMessage ?? "")
            }
    }
}

extension EnvironmentValues {
    /// 应用状态，供弹窗里的共用组件使用（计时冲突的确认、分类详情）；截图测试中可以没有。
    @Entry var appModel: AppModel?
}
