import Foundation
import Shared

/// 一段保存在本机的对话。只保存看得到的内容：没处理完的确认和没添加的草案都存成已失效，恢复后不能再执行。
///
/// 存在 Core 数据库的 `ai_session` 表里（与 Core 自己的对话上下文同一张表）：这张表不写入变更日志，
/// 也不在快照里，所以不会同步，也不会进入本机备份和启用同步前的远端备份。
struct LifiConversation: Codable, Equatable, Identifiable {
    typealias Message = LifiAssistantStore.Message

    static let currentKey = "macos_lifi_chat_v1"
    static let historyKey = "macos_lifi_history_v1"
    static let historyLimit = 40
    /// 单条文字（字符）、条数和整段（字节）的上限；整段超出时留下最近的。
    static let textLimit = 20_000
    static let messageLimit = 300
    static let byteLimit = 300_000

    var id = UUID()
    var updatedAt = Date()
    var messages: [Message] = []

    /// 当前对话和输入框里还没发出去的文字。
    struct Current: Codable {
        /// Core 的会话标识，模型的上下文存在它名下。对不上说明已经换过服务，这段对话只能看，不能接着发。
        var sessionId: String
        var conversation: LifiConversation
        var draft = ""
        var briefId: UUID?
        var briefDate: Date?
    }

    /// 列表里的标题：第一句话的第一行。
    var title: String {
        for case .user(let text) in messages.map(\.kind) {
            return String(text.prefix(200).split(whereSeparator: \.isNewline).first ?? "").trimmingCharacters(in: .whitespaces)
        }
        return "Lifi AI"
    }

    var hasContent: Bool { messages.contains(where: \.isUser) }

    /// 存下来的样子。还没有说过话（只有「请先启用」之类的提示）时不保存内容。
    static func sealed(_ messages: [Message]) -> [Message] {
        guard messages.contains(where: \.isUser) else { return [] }
        var kept: [Message] = []
        var bytes = 0
        for message in messages.suffix(messageLimit).reversed() {
            let sealed = message.sealed
            bytes += sealed.byteCount
            if bytes > byteLimit && !kept.isEmpty { break }
            kept.append(sealed)
        }
        return kept.reversed()
    }

    @MainActor
    static func read<Value: Decodable>(_ type: Value.Type, key: String, from database: DeadlinerDatabase) -> Value? {
        database.memory.readSession(sessionId: key).flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
    }

    @MainActor
    static func write(_ value: some Encodable, key: String, to database: DeadlinerDatabase) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        database.memory.saveSession(sessionId: key, payload: String(decoding: data, as: UTF8.self))
    }

    /// 读不出来的单条内容跳过，不影响其余的。
    struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) { value = try? Value(from: decoder) }
    }
}

extension LifiConversation {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        messages = try c.decode([Lossy<Message>].self, forKey: .messages).compactMap(\.value)
    }
}

extension LifiAssistantStore.Message {
    var isUser: Bool { if case .user = kind { true } else { false } }

    /// 这一轮没有完成（出错、停止或应用退出），可以重新处理。
    var isUnfinished: Bool {
        switch kind {
        case .failed, .stopped: true
        default: false
        }
    }

    fileprivate var sealed: Self {
        func cut(_ text: String) -> String {
            guard text.utf8.count > LifiConversation.textLimit else { return text }
            let head = text.prefix(LifiConversation.textLimit)
            return head.endIndex == text.endIndex ? text : head + "…"
        }
        var copy = self
        switch kind {
        case .user(let text): copy.kind = .user(cut(text))
        case .assistant(let text): copy.kind = .assistant(cut(text))
        case .notice(let text): copy.kind = .notice(cut(text))
        case .error, .failed, .stopped: break
        case .approval(let id, let title, let detail, let resolved):
            copy.kind = .approval(id: id, title: title, detail: cut(detail), resolved: resolved ?? String(localized: "已失效"))
        case .tasks(var items):
            for index in items.indices {
                items[index].close(added: items[index].addedId)
                items[index].draft.note = cut(items[index].draft.note)
            }
            copy.kind = .tasks(items)
        case .habits(var items):
            for index in items.indices { items[index].close(added: items[index].addedId) }
            copy.kind = .habits(items)
        }
        return copy
    }

    fileprivate var byteCount: Int {
        switch kind {
        case .user(let text), .assistant(let text), .notice(let text), .error(let text), .failed(let text): text.utf8.count
        case .stopped: 0
        case .approval(_, let title, let detail, _): title.utf8.count + detail.utf8.count
        case .tasks(let items): items.reduce(0) { $0 + $1.draft.title.utf8.count + $1.draft.note.utf8.count }
        case .habits(let items): items.reduce(0) { $0 + $1.draft.name.utf8.count + $1.draft.note.utf8.count }
        }
    }
}
