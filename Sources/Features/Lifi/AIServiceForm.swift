import Foundation
import Observation

/// Chat and monthly insights share the provider address and the credential saved for that exact address.
@MainActor
@Observable
final class AIServiceForm {
    var url: String {
        didSet {
            guard oldValue != url else { return }
            if Self.address(oldValue) != Self.address(url) || Self.address(url) == nil { key = "" }
            invalidate()
        }
    }
    var model: String { didSet { if model != oldValue { invalidate() } } }
    var key = "" { didSet { if key != oldValue { credentialEdited = true; invalidate() } } }
    private var credentialEdited = true
    private var revision: String?
    private(set) var message: String?
    private(set) var success = false
    private(set) var probing = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var opened = false
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var work: _Concurrency.Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        revision = defaults.string(forKey: LifiSettings.providerRevisionKey)
        url = defaults.string(forKey: LifiSettings.urlKey) ?? ""
        model = defaults.string(forKey: LifiSettings.modelKey) ?? ""
    }

    /// Keep a path's case and percent escapes. Do not allow credentials, query tokens or fragments in defaults.
    nonisolated static func address(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpoint = SyncSettings(serverURL: value, username: "api", enabled: true)
        guard endpoint.usesHTTPS, endpoint.addressError == nil else { return nil }
        var result = endpoint.normalizedURL
        while result.hasSuffix("/") { result.removeLast() }
        return result
    }

    nonisolated static func usable(_ key: String) -> Bool {
        !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !key.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    func open(read: @MainActor (String) -> String? = LifiSettings.apiKey) {
        guard !opened else { return }
        opened = true
        guard Self.address(url) != nil, url == defaults.string(forKey: LifiSettings.urlKey) else { return }
        key = read(url) ?? ""
        credentialEdited = false
    }

    var changesProvider: Bool {
        let saved = defaults.string(forKey: LifiSettings.urlKey) ?? ""
        return credentialEdited || Self.address(saved) != Self.address(url)
            || defaults.string(forKey: LifiSettings.modelKey) != model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canProbe: Bool {
        !probing && Self.address(url) != nil && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && Self.usable(key)
    }

    func invalidate() {
        generation = UUID()
        work?.cancel()
        work = nil
        message = nil
        success = false
        probing = false
    }

    typealias Probe = @MainActor (String, String, String) async -> String

    func probe(using request: @escaping Probe = { await MonthlyInsightSettings.probe(url: $0, model: $1, key: $2) }) {
        guard canProbe, let address = Self.address(url) else { return }
        invalidate()
        let current = generation
        let model = model
        let credential = key
        probing = true
        work = _Concurrency.Task { [weak self] in
            guard !_Concurrency.Task.isCancelled else { return }
            let result = await request(address, model, credential)
            guard !_Concurrency.Task.isCancelled, let self, self.generation == current else { return }
            self.message = result
            self.success = result.hasPrefix(String(localized: "连接正常"))
            self.probing = false
            self.work = nil
        }
    }

    @discardableResult
    func save(monthlyEnabled: Bool? = nil, write: @MainActor (String, String) -> Bool = {
        MonthlyInsightSettings.keychain.setPassword($1, url: $0, username: "api")
    }) -> Bool {
        invalidate()
        // Disabling monthly analysis does not authorize changing chat credentials or its endpoint.
        if monthlyEnabled != false {
            guard revision == defaults.string(forKey: LifiSettings.providerRevisionKey) else {
                message = String(localized: "其他窗口已更改 AI 配置，请重新打开设置。")
                return false
            }
            let changed = changesProvider
            let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
            let address = Self.address(url)
            guard let address, !name.isEmpty, Self.usable(key) else {
                message = String(localized: "请填写 HTTPS 服务地址、模型和 API Key")
                return false
            }
            guard write(address, key) else {
                message = String(localized: "钥匙串保存失败")
                return false
            }
            if changed {
                // AppModel consumes the marker immediately or at startup if this is a settings-only window.
                defaults.set(true, forKey: LifiSettings.rotationPendingKey)
                defaults.set(false, forKey: LifiSettings.autoApproveReadKey)
                defaults.set(false, forKey: LifiSettings.silentAddKey)
                if monthlyEnabled == nil { defaults.set(false, forKey: "overview.ai.enabled") }
                revision = UUID().uuidString
                defaults.set(revision, forKey: LifiSettings.providerRevisionKey)
            }
            defaults.set(address, forKey: LifiSettings.urlKey)
            defaults.set(name, forKey: LifiSettings.modelKey)
            url = address
            credentialEdited = false
        }
        if let monthlyEnabled { defaults.set(monthlyEnabled, forKey: "overview.ai.enabled") }
        success = true
        message = String(localized: "已保存")
        NotificationCenter.default.post(name: LifiSettings.configurationChanged, object: defaults,
                                        userInfo: ["providerSaved": monthlyEnabled != false])
        return true
    }
}
