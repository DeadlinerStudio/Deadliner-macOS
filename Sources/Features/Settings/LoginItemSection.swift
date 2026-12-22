import SwiftUI

/// 设置「通用」中的「登录时打开」。
struct LoginItemSection: View {
    @State var store: LoginItemStore
    @Environment(\.palette) private var t

    var body: some View {
        Section {
            Toggle("登录时打开 Deadliner", isOn: Binding(get: { store.isOn }, set: { store.set($0) }))
            if store.needsApproval {
                HStack {
                    Text("系统还没有允许 Deadliner 在登录时打开。请到「系统设置 → 通用 → 登录项」中打开它。")
                        .font(.caption).foregroundStyle(t.error)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("打开系统设置") { store.openSystemSettings() }
                }
            }
            if let message = store.errorMessage {
                Text("设置失败：\(message)")
                    .font(.caption).foregroundStyle(t.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("启动")
        } footer: {
            Text("登录这台 Mac 后自动打开 Deadliner，重启后同步和提醒会自己恢复。自动打开时不弹出主窗口，可以从菜单栏或程序坞打开。")
        }
        // 可能刚在系统设置里改过。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in store.refresh() }
        .onAppear { store.refresh() }
    }
}
