import AppKit
import Compression
import CommonCrypto
import CryptoKit
import Foundation
import Shared

/// 保留旧版 Android 完整任务链接，另接收 Android v6 生成的任务草案（`DeadlinerURLScheme`，口令派生模式）：
/// `https://www.aritxonly.top/deadliner/share?v=1&k=1&m=pass&s=<salt>&i=<iters>&d=<payload>`，
/// 内容是安卓 `DDLItem` 的 JSON，经 Deflate 压缩、AES-GCM 加密（PBKDF2-HMAC-SHA256 由固定口令派生密钥）。
/// 只用于在设备之间传递一条任务，不经过同步，不改 Core。
enum TaskShareLink {
    static let prefix = "https://www.aritxonly.top/deadliner/share"
    static let legacyPrefix = "deadliner://share"
    private static let passphrase = Array("deadliner-2025".utf8)
    enum Format: Int, Sendable {
        case full = 1
        case android = 6
    }

    private struct Generated: Codable {
        let name: String
        let dueTime: String
        let note: String?
    }
    private static let defaultIterations = 200_000
    /// 链接来自他人，解析前先限制规模：链接长度、密钥计算次数（安卓与本机都用 20 万次）和解压后的大小。
    static let maxLinkLength = 16 * 1024
    static let maxIterations = 1_000_000
    static let maxPayloadBytes = 256 * 1024

    enum LinkError: LocalizedError, Equatable {
        case notALink, unsupported, corrupted, habit, tooLarge

        var errorDescription: String? {
            switch self {
            case .notALink: String(localized: "不是 Deadliner 的分享链接")
            case .unsupported: String(localized: "分享链接的版本不受支持")
            case .corrupted: String(localized: "分享链接解析错误")
            case .tooLarge: String(localized: "任务内容过长，无法生成分享链接。请缩短备注或减少子任务后重试。")
            case .habit: String(localized: "这是习惯的分享链接，Mac 暂时只能导入任务")
            }
        }
    }

    static func isLink(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.hasPrefix(prefix + "?") || text.hasPrefix(legacyPrefix + "?")
    }

    // MARK: - 安卓 DDLItem（Gson 默认字段名）

    struct Item: Codable, Equatable {
        struct SubTask: Codable, Equatable {
            var id: String
            var content: String
            var isCompleted: Int
            var sortOrder: Int
            var createdAt: String?

            enum CodingKeys: String, CodingKey {
                case id, content
                case isCompleted = "is_completed"
                case sortOrder = "sort_order"
                case createdAt = "created_at"
            }
        }

        var id: Int64 = -1
        var name: String
        var startTime: String
        var endTime: String
        var isCompleted = false
        var state = "ACTIVE"
        var completeTime = ""
        var note: String
        var isArchived = false
        var isStared = false
        var type = "TASK"
        var habitCount = 0
        var habitTotalCount = 0
        var timeStamp: String
        var subTasks: [SubTask] = []

        init(name: String, startTime: String, endTime: String, note: String, isStared: Bool, timeStamp: String, subTasks: [SubTask]) {
            self.name = name
            self.startTime = startTime
            self.endTime = endTime
            self.note = note
            self.isStared = isStared
            self.timeStamp = timeStamp
            self.subTasks = subTasks
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            startTime = try c.decodeIfPresent(String.self, forKey: .startTime) ?? ""
            endTime = try c.decodeIfPresent(String.self, forKey: .endTime) ?? ""
            note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
            isStared = try c.decodeIfPresent(Bool.self, forKey: .isStared) ?? false
            type = try c.decodeIfPresent(String.self, forKey: .type) ?? "TASK"
            timeStamp = try c.decodeIfPresent(String.self, forKey: .timeStamp) ?? ""
            subTasks = try c.decodeIfPresent([SubTask].self, forKey: .subTasks) ?? []
        }
    }

    // MARK: - 任务 ⇄ 链接

    /// 生成分享链接（只包含名称、时间、备注、星标和子任务；完成状态不带过去，对方导入后是新任务）。
    static func encode(_ draft: TaskDraft, now: Date = Date(), format: Format = .full) throws -> String {
        guard draft.isValid else { throw LinkError.corrupted }
        if format == .android {
            guard let due = draft.dueAt else { throw TaskCommandError.noDeadline }
            let local = String(localString(due).prefix(16)).replacingOccurrences(of: "T", with: " ")
            let generated = Generated(name: draft.title, dueTime: local, note: draft.note)
            return try envelope(JSONEncoder().encode(generated), format: format)
        }
        let item = Item(
            name: draft.title.trimmingCharacters(in: .whitespacesAndNewlines),
            startTime: localString(draft.startAt ?? now),
            endTime: draft.dueAt.map { localString($0) } ?? "",
            note: draft.note,
            isStared: draft.isStarred,
            timeStamp: localString(now),
            subTasks: draft.subtasks.enumerated().map { index, sub in
                .init(id: sub.id, content: sub.content, isCompleted: sub.isCompleted ? 1 : 0, sortOrder: index, createdAt: nil)
            }
        )
        return try envelope(JSONEncoder().encode(item), format: format)
    }

    private static func envelope(_ json: Data, format: Format) throws -> String {
        let version = format.rawValue
        guard json.count <= maxPayloadBytes else { throw LinkError.tooLarge }
        let salt = try randomBytes(16)
        let saltB64 = base64url(salt)
        let aad = Data("v=\(version)&k=1&m=pass&s=\(saltB64)&i=\(defaultIterations)".utf8)
        let key = try deriveKey(salt: salt, iterations: defaultIterations)
        let compressed = try (json as NSData).compressed(using: .zlib) as Data
        let sealed = try AES.GCM.seal(compressed, using: key, nonce: AES.GCM.Nonce(data: randomBytes(12)), authenticating: aad)
        var envelope = Data([UInt8(version)])
        envelope.append(contentsOf: sealed.nonce)
        envelope.append(sealed.ciphertext)
        envelope.append(sealed.tag)
        var components = URLComponents(string: prefix)!
        components.queryItems = [
            .init(name: "v", value: "\(version)"), .init(name: "k", value: "1"), .init(name: "m", value: "pass"),
            .init(name: "s", value: saltB64), .init(name: "i", value: "\(defaultIterations)"), .init(name: "d", value: base64url(envelope)),
        ]
        guard let link = components.string, link.utf8.count <= maxLinkLength else { throw LinkError.tooLarge }
        return link
    }

    /// 解析分享链接，得到可以在编辑器中打开的新任务草稿（还没有保存）。
    static func decode(_ link: String) throws -> TaskDraft {
        let item = try decodeItem(link)
        guard item.type.uppercased() != "HABIT" else { throw LinkError.habit }
        guard !item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LinkError.corrupted }
        var draft = TaskDraft()
        draft.title = item.name
        draft.note = item.note
        draft.startAt = parseLocal(item.startTime)
        draft.dueAt = parseLocal(item.endTime)
        guard item.startTime.isEmpty || draft.startAt != nil, item.endTime.isEmpty || draft.dueAt != nil else {
            throw LinkError.corrupted
        }
        // 没有开始时间的任务在分享时填的是分享的时刻；任务已逾期时它晚于截止时间，不是真的开始时间。
        if item.startTime == item.timeStamp, TaskDraft.isReversed(start: draft.startAt, due: draft.dueAt) { draft.startAt = nil }
        draft.isStarred = item.isStared
        draft.subtasks = item.subTasks.sorted { $0.sortOrder < $1.sortOrder }.map {
            // 新任务的子任务用新的 ID，避免与原设备上的子任务冲突。
            .init(id: PlatformIdentity.shared.doNewId(), content: $0.content, isCompleted: $0.isCompleted != 0)
        }
        return draft
    }

    static func decodeItem(_ link: String) throws -> Item {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isLink(text) else { throw LinkError.notALink }
        guard text.utf8.count <= maxLinkLength, let components = URLComponents(string: text), components.fragment == nil else { throw LinkError.corrupted }
        let fields = components.queryItems ?? []
        guard Set(fields.map(\.name)).count == fields.count else { throw LinkError.corrupted }
        func value(_ name: String) -> String? { fields.first { $0.name == name }?.value }
        guard let v = value("v").flatMap(Int.init), v == Format.full.rawValue || (v == Format.android.rawValue && text.hasPrefix(prefix + "?")),
              value("m") == "pass" else { throw LinkError.unsupported }
        guard let kid = Int(value("k") ?? "1"), kid == 1,
              let iterations = Int(value("i") ?? String(defaultIterations)),
              iterations >= 50_000, iterations <= maxIterations,
              let saltB64 = value("s"), let salt = data(base64url: saltB64), !salt.isEmpty,
              let token = value("d"), let envelope = data(base64url: token),
              envelope.count > 1 + 12 + 16, envelope.first == UInt8(v) else { throw LinkError.corrupted }
        let aad = Data("v=\(v)&k=\(kid)&m=pass&s=\(saltB64)&i=\(iterations)".utf8)
        do {
            let key = try deriveKey(salt: salt, iterations: iterations)
            let body = envelope.dropFirst()
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: body.prefix(12)),
                                            ciphertext: body.dropFirst(12).dropLast(16), tag: body.suffix(16))
            let compressed = try AES.GCM.open(box, using: key, authenticating: aad)
            let json = try inflate(compressed, limit: maxPayloadBytes)
            if v == Format.android.rawValue {
                // Android GeneratedDDL 的时间使用本地 yyyy-MM-dd HH:mm，草案不携带状态或子任务。
                let generated = try JSONDecoder().decode(Generated.self, from: json)
                let due = generated.dueTime.replacingOccurrences(of: " ", with: "T")
                guard generated.dueTime.utf8.count == 16, generated.dueTime.utf8.dropFirst(10).first == 32,
                      parseLocal(due) != nil else { throw LinkError.corrupted }
                return Item(name: generated.name, startTime: "", endTime: due, note: generated.note ?? "",
                            isStared: false, timeStamp: "", subTasks: [])
            }
            return try JSONDecoder().decode(Item.self, from: json)
        } catch {
            throw LinkError.corrupted
        }
    }

    /// 解压原始 Deflate 数据，超过 `limit` 字节时视为损坏（避免小链接解压出巨大内容）。
    static func inflate(_ data: Data, limit: Int) throws -> Data {
        guard !data.isEmpty, (1...maxPayloadBytes).contains(limit) else { throw LinkError.corrupted }
        // 多留 1 字节：写满即说明原文超过上限。
        var output = Data(count: limit + 1)
        let written = output.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, limit + 1,
                                          source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0, written <= limit else { throw LinkError.corrupted }
        return output.prefix(written)
    }

    // MARK: - 剪贴板

    /// 读取剪贴板中的分享链接（用户点菜单时调用，属于用户主动的粘贴）。
    static func fromPasteboard(_ pasteboard: NSPasteboard = .general) -> String? {
        guard let text = pasteboard.string(forType: .string), isLink(text) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 本机刚复制的链接：自动识别时跳过，不会把自己分享出去的任务再导入一次。
    @MainActor static var lastCopied: String?

    @discardableResult
    static func copy(_ link: String, to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(link, forType: .string)
    }

    // MARK: - 时间（安卓 LocalDateTime.toString()，无时区）

    static func localString(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        var text = String(format: "%04d-%02d-%02dT%02d:%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!)
        if let second = c.second, second != 0 { text += String(format: ":%02d", second) }
        return text
    }

    static func parseLocal(_ text: String, calendar: Calendar = .current) -> Date? {
        // 禁止 Calendar 把 2 月 30 日、24:61 等值自动进位。秒的小数部分按原规则截去。
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= 29,
              value.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2}(\.[0-9]{1,9})?)?$"#,
                          options: .regularExpression) != nil else { return nil }
        let fields = value.prefix(19).split { "-T:".contains($0) }.compactMap { Int($0) }
        guard fields.count == 5 || fields.count == 6, fields[0] > 0 else { return nil }
        let components = DateComponents(year: fields[0], month: fields[1], day: fields[2],
                                        hour: fields[3], minute: fields[4], second: fields.count == 6 ? fields[5] : 0)
        guard components.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: components)
    }

    // MARK: - 加密细节

    private static func deriveKey(salt: Data, iterations: Int) throws -> SymmetricKey {
        var key = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { saltBytes in
            passphrase.withUnsafeBufferPointer { pass in
                pass.withMemoryRebound(to: Int8.self) { password in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password.baseAddress, password.count,
                                         saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &key, key.count)
                }
            }
        }
        guard status == kCCSuccess else { throw LinkError.corrupted }
        return SymmetricKey(data: key)
    }

    private static func randomBytes(_ count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { throw LinkError.corrupted }
        return Data(bytes)
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func data(base64url text: String) -> Data? {
        var base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base += String(repeating: "=", count: (4 - base.count % 4) % 4)
        return Data(base64Encoded: base)
    }
}

/// 自动识别剪贴板中的分享链接（与安卓相同）。默认关闭：macOS 15.4 起，应用自己读取剪贴板时系统会询问是否允许。
enum ShareLinkSettings {
    static let detectClipboardKey = "share.detectClipboard"
}
