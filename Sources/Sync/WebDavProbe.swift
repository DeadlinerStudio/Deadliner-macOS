import Foundation

/// 「检测服务器」：逐项确认 WebDAV 服务器满足 Core 同步需要的能力。
///
/// 只读写一个临时探测文件 `Deadliner/.mac-probe-<随机>.txt`，结束时删除；
/// 对同步文件 `Deadliner/kmp-changelog-v1.json` 只做一次 HEAD 确认是否存在，不读取内容、不改动。
struct WebDavProbe {
    struct Check: Identifiable, Equatable {
        enum State: Equatable { case ok, warning, failed }
        let id: String
        let title: String
        let state: State
        let detail: String
    }

    let settings: SyncSettings
    let password: String
    var session: URLSession = DAVSession.shared

    func run() async -> [Check] {
        var checks: [Check] = []
        let base = settings.normalizedURL
        guard settings.validationError == nil, !password.isEmpty, let baseURL = URL(string: base) else {
            return [Check(id: "url", title: String(localized: "服务器地址"), state: .failed, detail: String(localized: "地址格式不正确"))]
        }
        checks.append(settings.usesHTTPS
            ? Check(id: "https", title: String(localized: "加密连接"), state: .ok, detail: String(localized: "使用 HTTPS"))
            : Check(id: "https", title: String(localized: "加密连接"), state: .warning, detail: String(localized: "没有使用 HTTPS，密码和数据会以明文传输")))

        // 1. 连接与登录
        guard let root = await send("PROPFIND", baseURL, headers: ["Depth": "0"]) else {
            checks.append(Check(id: "auth", title: String(localized: "连接与登录"), state: .failed, detail: String(localized: "无法连接服务器")))
            return checks
        }
        if root.status == 401 || root.status == 403 {
            checks.append(Check(id: "auth", title: String(localized: "连接与登录"), state: .failed, detail: String(localized: "用户名或应用密码不正确（HTTP \(root.status)）")))
            return checks
        }
        guard (200..<300).contains(root.status) else {
            checks.append(Check(id: "auth", title: String(localized: "连接与登录"), state: .failed, detail: String(localized: "服务器返回 HTTP \(root.status)")))
            return checks
        }
        checks.append(Check(id: "auth", title: String(localized: "连接与登录"), state: .ok, detail: String(localized: "已登录")))

        // 2. 同步目录
        let directory = baseURL.appendingPathComponent("Deadliner", isDirectory: true)
        var dirStatus = await send("PROPFIND", directory, headers: ["Depth": "0"])?.status ?? 0
        if dirStatus == 404 {
            dirStatus = await send("MKCOL", directory)?.status ?? 0
            checks.append((200..<300).contains(dirStatus)
                ? Check(id: "dir", title: String(localized: "同步目录"), state: .ok, detail: String(localized: "已创建 Deadliner 目录"))
                : Check(id: "dir", title: String(localized: "同步目录"), state: .failed, detail: String(localized: "无法创建 Deadliner 目录（HTTP \(dirStatus)）")))
        } else {
            checks.append((200..<300).contains(dirStatus)
                ? Check(id: "dir", title: String(localized: "同步目录"), state: .ok, detail: String(localized: "Deadliner 目录已存在"))
                : Check(id: "dir", title: String(localized: "同步目录"), state: .failed, detail: String(localized: "无法访问 Deadliner 目录（HTTP \(dirStatus)）")))
        }
        guard checks.last?.state == .ok else { return checks }

        // 3. 同步文件是否已存在（只读）。不存在多半说明地址与手机不一致。
        let syncFile = directory.appendingPathComponent("kmp-changelog-v1.json")
        let syncStatus = await send("HEAD", syncFile)?.status ?? 0
        if (200..<300).contains(syncStatus) {
            checks.append(Check(id: "syncFile", title: String(localized: "同步文件"), state: .ok, detail: String(localized: "已找到 kmp-changelog-v1.json")))
        } else if syncStatus == 404 {
            checks.append(Check(id: "syncFile", title: String(localized: "同步文件"), state: .warning,
                                detail: String(localized: "这里还没有同步文件。如果手机已经在同步，请检查地址是否与手机一致")))
        } else {
            checks.append(Check(id: "syncFile", title: String(localized: "同步文件"), state: .warning, detail: String(localized: "无法确认（HTTP \(syncStatus)）")))
        }

        // 4. 写入与条件写入
        let probe = directory.appendingPathComponent(".mac-probe-\(UUID().uuidString).txt")
        let created = await send("PUT", probe, body: Data("probe-1".utf8), headers: ["If-None-Match": "*"])?.status ?? 0
        guard (200..<300).contains(created) else {
            checks.append(Check(id: "write", title: String(localized: "写入文件"), state: .failed, detail: String(localized: "无法写入（HTTP \(created)）")))
            return checks
        }
        checks.append(Check(id: "write", title: String(localized: "写入文件"), state: .ok, detail: String(localized: "可以写入")))

        checks += await checkVersions(at: probe)
        // 只有确认创建成功后才有清理权限。上层取消也不能中断清理，且返回前须等待结果。
        let cleanup = await Task { await send("DELETE", probe)?.status ?? 0 }.value
        if cleanup != 404 && !(200..<300).contains(cleanup) {
            checks.append(Check(id: "cleanup", title: String(localized: "清理临时文件"), state: .warning,
                                detail: String(localized: "未能删除检测文件（HTTP \(cleanup)）")))
        }
        return checks
    }

    private func checkVersions(at probe: URL) async -> [Check] {
        var checks: [Check] = []
        let duplicate = await send("PUT", probe, body: Data("probe-2".utf8), headers: ["If-None-Match": "*"])?.status ?? 0
        checks.append(duplicate == 412
            ? Check(id: "createOnly", title: String(localized: "仅新建（If-None-Match）"), state: .ok, detail: String(localized: "已存在的文件不会被覆盖"))
            : Check(id: "createOnly", title: String(localized: "仅新建（If-None-Match）"), state: .warning,
                    detail: String(localized: "服务器忽略了 If-None-Match（HTTP \(duplicate)）。坚果云就是这样；只影响两台设备同时首次上传的极端情况")))

        // 5. 版本号（ETag）。部分服务器只在 GET 时返回 ETag。
        let head = await send("HEAD", probe)
        let get = await send("GET", probe)
        guard let etag = get?.etag ?? head?.etag else {
            checks.append(Check(id: "etag", title: String(localized: "版本号（ETag）"), state: .failed, detail: String(localized: "服务器没有返回 ETag，无法安全地合并修改")))
            return checks
        }
        checks.append(Check(id: "etag", title: String(localized: "版本号（ETag）"), state: .ok, detail: head?.etag == nil ? String(localized: "仅 GET 返回 ETag") : String(localized: "支持")))

        // 6. 按版本号写入（If-Match）
        let stale = await send("PUT", probe, body: Data("probe-3".utf8), headers: ["If-Match": "\"deadliner-stale-version\""])?.status ?? 0
        checks.append(stale == 412
            ? Check(id: "ifMatch", title: String(localized: "冲突检测（If-Match）"), state: .ok, detail: String(localized: "过期版本的写入会被拒绝"))
            : Check(id: "ifMatch", title: String(localized: "冲突检测（If-Match）"), state: .failed,
                    detail: String(localized: "过期版本的写入没有被拒绝（HTTP \(stale)），多台设备同时修改时可能丢数据")))
        let matched = await send("PUT", probe, body: Data("probe-4".utf8), headers: ["If-Match": etag])?.status ?? 0
        checks.append((200..<300).contains(matched)
            ? Check(id: "matchWrite", title: String(localized: "按版本号写入"), state: .ok, detail: String(localized: "当前版本可以写入"))
            : Check(id: "matchWrite", title: String(localized: "按版本号写入"), state: .failed, detail: String(localized: "当前版本的写入被拒绝（HTTP \(matched)）")))
        return checks
    }

    // MARK: - HTTP

    private struct Response {
        let status: Int
        let etag: String?
    }

    private func send(_ method: String, _ url: URL, body: Data? = nil, headers: [String: String] = [:]) async -> Response? {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = method
        request.httpBody = body
        let token = Data("\(settings.username):\(password)".utf8).base64EncodedString()
        request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        guard let (_, response) = try? await session.data(for: request, delegate: DAVSession.direct), let http = response as? HTTPURLResponse else { return nil }
        let tag = http.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Response(status: http.statusCode, etag: (200..<300).contains(http.statusCode) && tag?.isEmpty == false ? tag : nil)
    }
}
