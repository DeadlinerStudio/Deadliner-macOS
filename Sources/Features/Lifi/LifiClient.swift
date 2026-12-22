import Foundation
import Shared

/// Chat and quick-add share the live Core session. Tests can deliver the same typed events without contacting an AI provider.
@MainActor
protocol LifiClient: AnyObject {
    func start(listener: IosLifiEventListener)
    func processInput(text: String) async throws
    func submitToolResult(toolCallId: String, tool: String, payload: String) async throws
    func extract(_ text: String, kind: String) async throws -> String
    func cancelRun() async throws
    func close()
}

@MainActor
struct LifiProvider {
    let identity: String
    let connect: () -> any LifiClient

    static func configured(_ database: DeadlinerDatabase) throws -> LifiProvider {
        guard LifiSettings.isAvailable else {
            throw LifiAssistantStore.LifiError(message: String(localized: "当前构建未包含 Lifi AI"))
        }
        guard let config = LifiSettings.configuration() else {
            throw LifiAssistantStore.LifiError(message: String(localized: "请先在「设置 → Lifi AI」中启用并填写服务地址、模型和 API Key"))
        }
        return LifiProvider(identity: LifiSettings.fingerprint()) {
            CoreLifiClient(core: IosLifiCore.companion.createWithDatabase(config: config, database: database, ownsDatabase: false))
        }
    }
}

@MainActor
private final class CoreLifiClient: LifiClient {
    let core: IosLifiCore
    init(core: IosLifiCore) { self.core = core }
    func start(listener: IosLifiEventListener) { core.start(listener: listener) }
    func processInput(text: String) async throws { try await core.processInput(text: text) }
    func submitToolResult(toolCallId: String, tool: String, payload: String) async throws {
        try await core.submitToolResult(toolCallId: toolCallId, tool: tool, payload: payload)
    }
    func extract(_ text: String, kind: String) async throws -> String {
        try await IosQuickAddBridge().extractJson(core: core, text: text, kind: kind)
    }
    func cancelRun() async throws { try await core.cancelRun() }
    func close() { core.close() }
}
