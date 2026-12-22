import Foundation
import Shared

/// AI 出错时给用户看的说明。错误代码的中文由 Core 提供（与手机相同），英文在文案表里查。
/// 识别和测试时抛出的底层错误是英文技术信息，还可能带着服务返回的原文，这里只取状态码，不直接显示。
enum LifiErrorTexts {
    /// 一轮对话没有完成时 Core 给出的代码，例如 HTTP_401、RUN_TIMEOUT。
    static func describe(code: String) -> String {
        let text = AgentErrorMessages.shared.describe(code: code)
        guard text == code else { return localized(text) }
        switch code {
        case "HTTP_400", "HTTP_422": return String(localized: "AI 服务没有接受这次请求，请检查模型 ID 和服务地址。")
        case "HTTP_402": return String(localized: "AI 服务的账户余额不足，请充值后再试。")
        case "HTTP_404": return String(localized: "找不到这个 AI 服务或模型，请检查服务地址和模型 ID。")
        case _ where code.hasPrefix("HTTP_"): return String(localized: "AI 服务返回错误（HTTP \(String(code.dropFirst(5)))），请检查设置后重试。")
        case _ where code.range(of: "^[A-Z][A-Z0-9_]+$", options: .regularExpression) != nil:
            return String(localized: "这次处理没有完成，请重试。（\(code)）")
        default: return localized(code)
        }
    }

    /// 只发一次的请求（AI 识别、月度洞察）得到的状态码。Core 的说明写着「自动重试后仍未成功」，这里并没有重试过。
    static func describe(status: Int) -> String {
        switch status {
        case 429: String(localized: "请求过于频繁，请稍后再试。")
        case 500...: String(localized: "AI 服务暂时不可用，请稍后再试。")
        default: describe(code: "HTTP_\(status)")
        }
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? LifiAssistantStore.LifiError { return error.message }
        let raw = error.localizedDescription
        if raw.hasPrefix("Client request(") || raw.hasPrefix("Server error("),
           let range = raw.range(of: ": [45][0-9]{2} ", options: .regularExpression),
           let status = Int(raw[range].dropFirst(2).dropLast()) {
            return describe(status: status)
        }
        if (error as? URLError)?.code == .timedOut || raw.contains("Code=-1001 ") || raw.contains("timeout has expired") {
            return describe(code: "AI_REQUEST_TIMEOUT")
        }
        if error is URLError || raw.contains("NSURLErrorDomain") { return describe(code: "AI_REQUEST_FAILED") }
        // Core 的 AIError：返回内容为空或不是约定的格式。
        if ["AI 返回内容为空", "AI 数据解析失败"].contains(raw) { return describe(code: "EMPTY_RESPONSE") }
        return String(localized: "这次处理没有完成，请重试。")
    }

    /// Core 的说明只有中文，英文界面在文案表里查译文；没有收录的原样显示。
    private static func localized(_ message: String) -> String {
        Bundle.main.localizedString(forKey: message, value: message, table: nil)
    }
}
