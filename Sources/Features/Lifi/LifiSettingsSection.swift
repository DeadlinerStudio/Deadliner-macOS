import SwiftUI
import Shared

/// 设置中的「Lifi AI」：与安卓相同的 BYOK（自带服务地址、模型和 API Key）与交互偏好，以及记忆管理。
/// 服务配置与月度洞察共用（钥匙串中的同一条密钥）。
struct LifiSettingsSection: View {
    var database: DeadlinerDatabase?
    var store: LifiAssistantStore? = AppDelegate.current?.model?.lifi
    var onChange: () -> Void = {}

    @AppStorage(LifiSettings.enabledKey) private var enabled = false
    @AppStorage(LifiSettings.autoApproveReadKey) private var autoApproveRead = false
    @AppStorage(LifiSettings.silentAddKey) private var silentAdd = false
    @AppStorage(LifiSettings.hideThinkingKey) private var hideThinking = false
    @State private var api = AIServiceForm()
    @State private var managingMemory = false
    @State private var customPrompt = UserDefaults.standard.string(forKey: LifiSettings.customPromptKey) ?? ""
    @State private var promptSaved = false
    @State private var confirmClear = false

    var body: some View {
        Group { content }
            .onAppear { api.open() }
            .onDisappear { api.invalidate() }
            .onChange(of: enabled) {
                if !enabled {
                    api.invalidate()
                    NotificationCenter.default.post(name: LifiSettings.configurationChanged, object: UserDefaults.standard)
                }
            }
            .sheet(isPresented: $managingMemory) {
                if let database { LifiMemorySheet(database: database) { managingMemory = false }.deadlinerTheme() }
            }
    }

    @ViewBuilder
    private var content: some View {
        if !LifiSettings.isAvailable {
            Section {
                Text("当前构建未包含 Lifi AI（公开构建）。").foregroundStyle(.secondary)
            }
        } else {
            Section {
                Toggle("启用 Lifi AI", isOn: $enabled)
            } footer: {
                Text("启用后可以在 Lifi 对话窗口（⌘L）中让 AI 安排任务、建立习惯、回答关于任务的问题，并在快速添加中使用 AI 识别、把灵感整理成任务或习惯。只会连接下面填写的服务。")
            }
            Section {
                TextField("服务地址（含 /v1）", text: $api.url, prompt: Text("https://api.deepseek.com/v1"))
                TextField("模型 ID", text: $api.model, prompt: Text("deepseek-chat"))
                SecureField("API Key", text: $api.key)
                HStack {
                    if let message = api.message {
                        Text(message).font(.caption).textSelection(.enabled)
                            .foregroundStyle(api.success ? Color.green : Color.red)
                    }
                    Spacer()
                    Button(api.probing ? "测试中…" : "测试连接") { api.probe() }
                        .disabled(!api.canProbe)
                    AIServiceSaveButton(api: api, onSave: onChange)
                }
            } header: {
                Text("API 配置（BYOK）")
            } footer: {
                Text("使用兼容 Chat Completions 的服务；与「概览 → 月度洞察」共用这份配置。密钥保存在钥匙串。")
            }
            Section("交互偏好") {
                Toggle("自动确认读取任务列表", isOn: $autoApproveRead)
                Text("Lifi 需要读取任务或习惯时不再询问。").font(.caption).foregroundStyle(.secondary)
                Toggle("静默添加任务", isOn: $silentAdd)
                Text("AI 提出的任务和习惯直接添加（可以在对话中撤回），不再逐条确认。").font(.caption).foregroundStyle(.secondary)
                Toggle("隐藏思考过程", isOn: $hideThinking)
                Text("不显示「正在思考」「等待工具结果」等过程信息。").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                TextEditor(text: $customPrompt)
                    .font(.body)
                    .frame(minHeight: 80)
                    .onChange(of: customPrompt) {
                        promptSaved = false
                        if customPrompt.count > LifiSettings.customPromptLimit {
                            customPrompt = String(customPrompt.prefix(LifiSettings.customPromptLimit))
                        }
                    }
                HStack {
                    if promptSaved { Text("提示词已保存").font(.caption).foregroundStyle(.green) }
                    Spacer()
                    Button("保存提示词") {
                        UserDefaults.standard.set(customPrompt.trimmingCharacters(in: .whitespacesAndNewlines), forKey: LifiSettings.customPromptKey)
                        promptSaved = true
                    }
                    .disabled(customPrompt.trimmingCharacters(in: .whitespacesAndNewlines) == LifiSettings.customPrompt)
                }
            } header: {
                Text("自定义提示词")
            } footer: {
                Text("与安卓相同：从一段文字中识别任务（快速添加的「AI 识别」和灵感的「AI 整理」）时，这段话会附在原文之前，例如「默认截止时间为当天 23:59」「课程名放在标题开头」。留空则不附加。")
            }
            if database != nil {
                Section {
                    Button("记忆管理…") { managingMemory = true }
                } footer: {
                    Text("用户画像与碎片记忆，供 Lifi 了解你的偏好；随同步在设备之间保持一致。")
                }
            }
            if let store {
                Section {
                    Button("清空对话记录…", role: .destructive) { confirmClear = true }
                        .disabled(store.messages.isEmpty && store.history.isEmpty && store.draft.isEmpty)
                        .confirmationDialog("清空全部对话记录？", isPresented: $confirmClear, titleVisibility: .visible) {
                            Button("清空", role: .destructive) { store.clearAll() }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("当前对话、对话历史和没发出去的文字都会删除，不能恢复。记忆和添加过的任务、习惯不受影响。")
                        }
                } header: {
                    Text("对话记录")
                } footer: {
                    Text("当前对话和最近 \(LifiConversation.historyLimit) 段历史对话保存在这台 Mac 上，不会同步，也不包含在备份里。历史对话只能查看，不会再发给 AI 服务。")
                }
            }
        }
    }
}

/// Both settings windows write to the same provider. Confirm the change and its data use in either window.
struct AIServiceSaveButton: View {
    let api: AIServiceForm
    var monthlyEnabled: Bool?
    var onSave: () -> Void
    @State private var confirming = false

    var body: some View {
        Button("保存") {
            if monthlyEnabled != false && api.changesProvider && api.canProbe {
                confirming = true
            } else if monthlyEnabled == false || !api.probing {
                save()
            }
        }
        .disabled(monthlyEnabled != false && api.probing)
        .confirmationDialog("保存新的 AI 配置？", isPresented: $confirming, titleVisibility: .visible) {
            Button("保存并开始新对话") { save() }
            Button("取消", role: .cancel) {}
        } message: {
            let destination = AIServiceForm.address(api.url) ?? ""
            let disclosure = String(localized: "将开始新对话，关闭自动读取和静默添加。旧对话会存进本机的对话历史，只能查看，不会发给新服务。下次聊天会把已保存的用户画像和碎片记忆发送给新服务，可先到记忆管理检查。")
            let monthly = monthlyEnabled == true
                ? String(localized: "月度洞察将使用新服务。")
                : String(localized: "月度洞察将关闭，可在概览中重新启用。")
            Text(verbatim: [destination, disclosure, monthly].joined(separator: "\n\n"))
        }
    }

    private func save() {
        if api.save(monthlyEnabled: monthlyEnabled) { onSave() }
    }
}
