import Foundation

/// 启用同步前，把云端同步文件原样下载一份保存在本机，便于出问题时恢复。
/// 只读取，不修改云端。云端还没有同步文件（HTTP 404）时视为无需备份。
struct RemoteBackup {
    enum Result: Equatable {
        case saved(URL)
        case nothingToBackUp
    }

    let settings: SyncSettings
    let password: String
    var session: URLSession = DAVSession.shared
    var directory: URL

    static let remotePath = "Deadliner/kmp-changelog-v1.json"

    static func defaultDirectory() throws -> URL {
        let directory = try AppPaths.applicationSupportDirectory().appendingPathComponent("cloud-backups", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Check only the envelope here. Core owns the schema, including the V3–V5 migration paths.
    /// A successful HTTP status alone can also represent an HTML sign-in page or a quota error.
    static func hasSyncEnvelope(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["error"] == nil else { return false }
        if let version = root["formatVersion"] {
            guard let number = version as? Int, (3...6).contains(number) else { return false }
        }
        if let snapshot = root["snapshot"], !(snapshot is NSNull) {
            guard let object = snapshot as? [String: Any] else { return false }
            if let value = object["format_version"] {
                guard let number = value as? Int, (3...6).contains(number) else { return false }
            }
        }
        if let changes = root["changes"], !(changes is [[String: Any]]) { return false }
        return root["formatVersion"] != nil || root["changes"] != nil || root["snapshot"] is [String: Any]
    }

    func run() async throws -> Result {
        guard settings.validationError == nil, !password.isEmpty,
              let url = URL(string: settings.normalizedURL + Self.remotePath) else { throw SyncError.invalid(String(localized: "服务器地址格式不正确")) }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Basic \(Data("\(settings.username):\(password)".utf8).base64EncodedString())", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request, delegate: DAVSession.direct)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw SyncError.invalid(String(localized: "备份云端数据失败：服务器没有响应")) }
        switch http.statusCode {
        case 200:
            guard Self.hasSyncEnvelope(data) else {
                throw SyncError.invalid(String(localized: "云端返回的内容不是可识别的同步文件。请检查服务地址和登录状态。"))
            }
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let file = try BackupFile.saveNew(data, in: directory, name: "kmp-changelog-v1-\(stamp).json")
            return .saved(file)
        case 404:
            return .nothingToBackUp
        case 401, 403:
            throw SyncError.invalid(String(localized: "备份云端数据失败：用户名或应用密码不正确"))
        default:
            throw SyncError.invalid(String(localized: "备份云端数据失败：HTTP \(http.statusCode)"))
        }
    }
}

/// 带凭据的探测和启用前下载限定在用户指定的地址，不跟随重定向到其他资源，
/// 不复用系统的 Cookie、磁盘缓存或其他账号的凭据。
final class DAVSession: NSObject, URLSessionTaskDelegate {
    static let direct = DAVSession()
    static let shared: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
