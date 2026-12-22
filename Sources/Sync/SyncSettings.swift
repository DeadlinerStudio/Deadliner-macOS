import Foundation
import Security

/// WebDAV 同步设置。地址、用户名、开关存 UserDefaults；应用密码只存钥匙串，不写数据库、不打印到日志。
struct SyncSettings: Equatable {
    var serverURL: String
    var username: String
    var enabled: Bool
    /// 应用不在前台时的同步间隔（分钟），0 为只在前台和手动同步。与手机的同步间隔选项相同。
    var backgroundInterval = 15

    static let intervalOptions: [(minutes: Int, title: String)] = [
        (0, String(localized: "仅手动")), (15, String(localized: "每 15 分钟")), (30, String(localized: "每 30 分钟")), (60, String(localized: "每 1 小时")), (180, String(localized: "每 3 小时")),
        (360, String(localized: "每 6 小时")), (720, String(localized: "每 12 小时")), (1440, String(localized: "每 24 小时")),
    ]

    private static let urlKey = "sync.webdav.url"
    private static let userKey = "sync.webdav.username"
    private static let enabledKey = "sync.webdav.enabled"
    private static let intervalKey = "sync.backgroundInterval"

    // 设为 true 后，即使退出或睡眠也必须重新预检；已有已启用的旧版配置继续沿用。
    static let preflightKey = "sync.webdav.requiresPreflight"

    static func validatedInterval(_ minutes: Int) -> Int {
        intervalOptions.contains { $0.minutes == minutes } ? minutes : 15
    }

    static func load(from defaults: UserDefaults = .standard) -> SyncSettings {
        SyncSettings(
            serverURL: defaults.string(forKey: urlKey) ?? "",
            username: defaults.string(forKey: userKey) ?? "",
            enabled: defaults.bool(forKey: enabledKey),
            backgroundInterval: validatedInterval(defaults.object(forKey: intervalKey) as? Int ?? 15)
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(serverURL, forKey: Self.urlKey)
        defaults.set(username, forKey: Self.userKey)
        defaults.set(enabled, forKey: Self.enabledKey)
        defaults.set(backgroundInterval, forKey: Self.intervalKey)
    }

    /// 老版本的钥匙串键保留了原始协议名大小写。
    var legacyCredentialURL: String {
        let trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasSuffix("/") ? trimmed : trimmed + "/"
    }

    /// Core 区分协议名大小写。路径可能区分大小写，且不能二次转义。
    var normalizedURL: String {
        let url = legacyCredentialURL
        guard let colon = url.firstIndex(of: ":") else { return url }
        return url[..<colon].lowercased() + url[colon...]
    }

    func sameAccount(as other: SyncSettings) -> Bool {
        normalizedURL == other.normalizedURL && username == other.username
    }

    var addressError: String? {
        let value = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return String(localized: "请填写服务器地址") }
        guard usesHTTPS || normalizedURL.hasPrefix("http://") else {
            return String(localized: "服务器地址需要以 https:// 开头")
        }
        guard !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !value.contains("\\"),
              let components = URLComponents(string: value),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.port.map({ (1...65535).contains($0) }) ?? true,
              components.url != nil else {
            return String(localized: "服务器地址格式不正确")
        }
        return nil
    }

    var validationError: String? {
        if let addressError { return addressError }
        if username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(localized: "请填写用户名") }
        return nil
    }

    var usesHTTPS: Bool { normalizedURL.hasPrefix("https://") }
}

/// 钥匙串中的 WebDAV 应用密码（通用密码项，按服务器地址 + 用户名区分）。
struct KeychainPasswordStore {
    var service = Bundle.main.bundleIdentifier == "com.deadliner.macos.testhost"
        ? "com.deadliner.macos.testhost.webdav" : "com.deadliner.macos.webdav"

    func password(for settings: SyncSettings) -> String? {
        guard settings.validationError == nil else { return nil }
        if let password = password(url: settings.normalizedURL, username: settings.username) { return password }
        guard settings.legacyCredentialURL != settings.normalizedURL else { return nil }
        return password(url: settings.legacyCredentialURL, username: settings.username)
    }

    func password(url: String, username: String) -> String? {
        var query = baseQuery(url: url, username: username)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func setPassword(_ password: String, url: String, username: String) -> Bool {
        let query = baseQuery(url: url, username: username)
        let data = Data(password.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    func deletePassword(url: String, username: String) {
        SecItemDelete(baseQuery(url: url, username: username) as CFDictionary)
    }

    private func baseQuery(url: String, username: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "\(username)@\(url)",
        ]
    }
}
