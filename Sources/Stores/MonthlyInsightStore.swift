import Foundation
import Observation
import Shared

struct MonthlyInsight: Codable, Equatable {
    let month: String
    let summary: String
    let keywords: [String]
}

/// App-lifetime ownership prevents tab/window disappearance from cancelling analysis.
@MainActor
@Observable
final class MonthlyInsightStore {
    static let shared = MonthlyInsightStore()
    private(set) var result: MonthlyInsight?
    private(set) var loading = false
    private(set) var error: String?
    /// 所选月份还没有洞察，等用户点「生成洞察」（`generate: false` 时不自动发起请求）。
    private(set) var awaitingRequest = false
    /// 所选月份还没结束，暂不生成洞察。
    private(set) var monthInProgress = false
    @ObservationIgnored private var activeMonth: String?
    @ObservationIgnored private var pending: [String: AppleMonthlyInsightBridge] = [:]
    @ObservationIgnored private let directory: URL?
    private struct Record: Codable { var attempted: Bool; var result: MonthlyInsight? }

    init(directory: URL? = nil) {
        self.directory = directory ?? (try? AppPaths.applicationSupportDirectory().appendingPathComponent("MonthlyReviews"))
    }

    /// 配置撤销后，即使旧 Core 请求随后返回，也不再写缓存或替换当前视图。
    func invalidatePending() {
        let wasLoading = loading
        pending.removeAll()
        loading = false
        if wasLoading { error = String(localized: "上次分析未完成，请点击重试") }
    }

    /// 读取某月的洞察；没有保存过时，`generate` 为 true 才向 AI 服务发起生成（`retry` 表示用户主动要求）。
    func resolve(review: OverviewStore.MonthReview, retry: Bool = false, generate: Bool = true) {
        guard let month = review.monthStart,
              month.range(of: #"^[0-9]{4}-(0[1-9]|1[0-2])-01$"#, options: .regularExpression) != nil,
              month.utf8.count == 10 else {
            activeMonth = nil
            result = nil
            error = nil
            awaitingRequest = false
            monthInProgress = false
            loading = false
            return
        }
        activeMonth = month
        result = nil
        error = nil
        awaitingRequest = false
        monthInProgress = month >= OverviewPeriod.key(OverviewPeriod.month())
        guard !monthInProgress else { loading = false; return }
        loading = pending[month] != nil
        guard let directory else { error = String(localized: "无法打开复盘存储目录"); return }
        let url = directory.appendingPathComponent(month + ".json")
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                let bytes = try Data(contentsOf: url)
                let record = try? JSONDecoder().decode(Record.self, from: bytes)
                if record == nil && !retry { throw CocoaError(.fileReadCorruptFile) }
                if let result = record?.result, result.month == month, !result.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.result = result; loading = false; return
                }
                if record?.attempted == true && !retry && pending[month] == nil { error = String(localized: "上次分析未完成，请点击重试"); return }
            }
            if pending[month] != nil { return }
            if !generate && !retry { awaitingRequest = true; return }
            guard LifiAvailability.shared.isAvailable else { error = String(localized: "当前构建未包含 AI 服务"); return }
            guard let config = MonthlyInsightSettings.configuration() else { error = String(localized: "配置 AI 服务后可生成月度洞察"); return }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if retry, FileManager.default.fileExists(atPath: url.path) {
                let prior = try Data(contentsOf: url)
                if (try? JSONDecoder().decode(Record.self, from: prior)) == nil {
                    _ = try BackupFile.saveNew(prior, in: directory, name: month + "-unreadable.json")
                }
            }
            try JSONEncoder().encode(Record(attempted: true)).write(to: url, options: .atomic)
            let bridge = AppleMonthlyInsightBridge()
            pending[month] = bridge
            loading = true
            let metrics = "任务总数：\(review.totalTasks)\n已完成：\(review.completedTasks)\n完成率：\(review.completionRate)%\n逾期（含放弃）：\(review.overdueTasks)\n平均完成用时：\(review.averageCompletionMinutes.map { "\($0) 分钟" } ?? "无数据")"
            bridge.generate(config: config, month: String(month.prefix(7)), metrics: metrics, titles: review.completedTitles, onSuccess: { [self] summary, keywords in
                MainActor.assumeIsolated {
                    guard pending[month] === bridge else { return }
                    let value = MonthlyInsight(month: month, summary: summary, keywords: keywords)
                    do {
                        guard !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CocoaError(.coderInvalidValue) }
                        try JSONEncoder().encode(Record(attempted: true, result: value)).write(to: url, options: .atomic)
                        if activeMonth == month { result = value; error = nil }
                    } catch { if activeMonth == month { self.error = String(localized: "无法保存月度洞察，请重试") } }
                    pending[month] = nil
                    if activeMonth == month { loading = false }
                }
            }, onError: { [self] message in
                MainActor.assumeIsolated {
                    guard pending[month] === bridge else { return }
                    pending[month] = nil
                    guard activeMonth == month else { return }
                    let failure = LifiErrorTexts.describe(code: message)
                    error = failure
                    loading = false
                    // Core 不说明失败的原因，再问一次服务；期间换了月份或已经重试时不再替换。
                    _Concurrency.Task {
                        guard let reason = await MonthlyInsightSettings.failureReason(url: config.baseUrl, model: config.model, key: config.apiKey),
                              activeMonth == month, error == failure, !loading else { return }
                        error = reason
                    }
                }
            })
        } catch { self.error = String(localized: "复盘存储读写失败，请重试"); loading = false }
    }
}

@MainActor
enum MonthlyInsightSettings {
    static let keychain = KeychainPasswordStore(service: AppDelegate.isRunningTests
        ? "com.deadliner.macos.testhost.monthly-ai" : "com.deadliner.macos.monthly-ai")
    static func configuration() -> AIConfig? {
        let defaults = UserDefaults.standard
        let url = defaults.string(forKey: "overview.ai.url") ?? ""
        let model = defaults.string(forKey: "overview.ai.model") ?? ""
        guard defaults.bool(forKey: "overview.ai.enabled"),
              let address = AIServiceForm.address(url),
              !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let key = keychain.password(url: url, username: "api"), AIServiceForm.usable(key) else { return nil }
        return AIConfig(apiKey: key, baseUrl: address, model: model, platform: "macos", timezone: TimeZone.current.identifier,
                        temperature: temperature(for: model).map { KotlinDouble(double: $0) }, nativeToolCalling: false,
                        preferredLanguage: "zh-CN")
    }

    /// Lifi 没有设置温度时固定发送 0.1；OpenAI 的推理模型（o1 / o3 / o4、gpt-5 及之后）只接受默认值 1，
    /// 其他取值会被拒绝（HTTP 400）。这些模型改为发送 1，其他模型保持 Lifi 的默认。
    nonisolated static func temperature(for model: String) -> Double? {
        let name = model.trimmingCharacters(in: .whitespaces).lowercased()
        return name.range(of: #"^(o[1-9]|gpt-([5-9]|[1-9][0-9]))"#, options: .regularExpression) != nil ? 1 : nil
    }

    /// 用与月度洞察相同的地址、模型和温度发一条最短的请求，返回服务的实际回应（成功或具体错误）。
    /// 只发给用户填写的服务地址。
    nonisolated static func probe(url: String, model: String, key: String, session: URLSession = DAVSession.shared) async -> String {
        guard AIServiceForm.address(url) != nil, AIServiceForm.usable(key),
              !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return String(localized: "请填写 HTTPS 服务地址、模型和 API Key")
        }
        guard let request = probeRequest(url: url, model: model, key: key) else { return String(localized: "服务地址无效（需要 https）") }
        do {
            let (data, response) = try await session.data(for: request, delegate: DAVSession.direct)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) { return String(localized: "连接正常（HTTP \(status)）") }
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let message = (json?["error"] as? [String: Any])?["message"] as? String
                ?? String(data: data.prefix(300), encoding: .utf8) ?? ""
            // Some providers echo all or part of the authorization header in error responses.
            let safe = message.replacingOccurrences(of: key, with: "•••")
            return "HTTP \(status) · \(safe.prefix(300))"
        } catch {
            return String(localized: "请求失败：\(error.localizedDescription)")
        }
    }

    /// 月度洞察失败的原因：发一条与「测试连接」相同的请求（不含任务内容），看服务怎么回应。服务正常时为 nil。
    nonisolated static func failureReason(url: String, model: String, key: String, session: URLSession = DAVSession.shared) async -> String? {
        guard let request = probeRequest(url: url, model: model, key: key) else { return nil }
        do {
            let (_, response) = try await session.data(for: request, delegate: DAVSession.direct)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return (200..<300).contains(status) ? nil : LifiErrorTexts.describe(status: status)
        } catch {
            return LifiErrorTexts.describe(error)
        }
    }

    nonisolated private static func probeRequest(url: String, model: String, key: String) -> URLRequest? {
        guard var address = AIServiceForm.address(url) else { return nil }
        if !address.hasSuffix("/chat/completions") { address += "/chat/completions" }
        guard let endpoint = URL(string: address), endpoint.scheme == "https" else { return nil }
        let body: [String: Any] = ["model": model.trimmingCharacters(in: .whitespaces), "temperature": temperature(for: model) ?? 0.1,
                                   "messages": [["role": "user", "content": "请只回复 OK"]]]
        var request = URLRequest(url: endpoint, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }
}
