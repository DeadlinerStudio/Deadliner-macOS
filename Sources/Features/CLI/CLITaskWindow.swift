import SwiftUI

struct CLISession: Equatable {
    let endpoint: URL
    private let token: String

    init?(code: String) {
        let parts = code.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...5).contains(parts[0].utf8.count),
              parts[0].utf8.allSatisfy({ (48...57).contains($0) }), let port = UInt16(parts[0]), port > 0,
              parts[1].utf8.count == 64, parts[1].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let url = URL(string: "http://127.0.0.1:\(port)/v1/tasks") else { return nil }
        endpoint = url
        token = String(parts[1])
    }

    func request(revision: String?) -> URLRequest {
        var request = URLRequest(url: endpoint, timeoutInterval: 5)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue(revision, forHTTPHeaderField: "If-None-Match")
        return request
    }
}

private final class LocalOnlyDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct CLITaskSnapshot: Decodable {
    struct Row: Identifiable, Decodable {
        let uid, title, note, state: String
        let startAt, dueAt: String?
        var id: String { uid }
        var status: String {
            switch state {
            case "active": String(localized: "进行中")
            case "completed": String(localized: "已完成")
            case "archived": String(localized: "已归档")
            case "abandoned": String(localized: "已放弃")
            case "abandonedArchived": String(localized: "放弃后归档")
            default: state
            }
        }
    }
    let version: Int
    let items: [Row]
}

/// A reconnect with the same code is still a new session. Rows, search and ETag belong to one connection only.
struct CLIReadState {
    private(set) var id = UUID()
    private(set) var session: CLISession?
    private(set) var rows: [CLITaskSnapshot.Row] = []
    private(set) var revision: String?
    var search = ""
    var status = ""

    mutating func connect(_ session: CLISession) {
        self = CLIReadState()
        self.session = session
        status = String(localized: "正在连接…")
    }

    mutating func clear(_ message: String = "") {
        self = CLIReadState()
        status = message
    }

    /// False stops this polling loop. A transient failure may only retain this session's last good snapshot.
    mutating func accept(_ data: Data, statusCode: Int, etag: String?, for request: UUID) throws -> Bool {
        guard id == request, session != nil else { return false }
        switch statusCode {
        case 200:
            let snapshot = try JSONDecoder().decode(CLITaskSnapshot.self, from: data)
            guard snapshot.version == 1 else {
                clear(String(localized: "服务协议不兼容，请断开后更新客户端。"))
                return false
            }
            var ids = Set<String>()
            guard snapshot.items.allSatisfy({
                !$0.uid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && ids.insert($0.uid).inserted
            }) else { throw URLError(.cannotParseResponse) }
            rows = snapshot.items
            revision = etag.flatMap { $0.isEmpty ? nil : $0 }
        case 304 where revision != nil: break
        case 401, 403:
            clear(String(localized: "连接码已失效，请断开并使用终端的新连接码。"))
            return false
        default: throw URLError(.badServerResponse)
        }
        status = String(localized: "已连接 · \(rows.count) 项任务 · 只读")
        return true
    }
}

struct CLITaskWindow: View {
    @State private var launcher = CLIAutoLauncher()
    @State private var code = ""
    @State private var state = CLIReadState()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if state.session == nil {
                Text("在终端运行 deadliner serve，粘贴连接码以查看 CLI 任务。")
                SecureField("连接码", text: $code)
                    .onSubmit { connect() }
                HStack {
                    Button("连接", action: connect).keyboardShortcut(.defaultAction)
                    Button("尝试自动启动", action: autoConnect)
                }
            } else {
                HStack {
                    TextField("搜索标题或备注", text: $state.search)
                    Button("断开") { disconnect() }
                }
                List(state.rows.filter { state.search.isEmpty || $0.title.localizedCaseInsensitiveContains(state.search) || $0.note.localizedCaseInsensitiveContains(state.search) }) { row in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(row.title).font(.headline)
                            Spacer()
                            Text(row.status).foregroundStyle(.secondary)
                        }
                        if !row.note.isEmpty { Text(row.note).textSelection(.enabled) }
                        if let due = row.dueAt { Text("截止  \(due)").font(.caption).foregroundStyle(.secondary) }
                    }.padding(.vertical, 3)
                }
            }
            if !state.status.isEmpty { Text(state.status).font(.caption).foregroundStyle(.secondary) }
        }
        .padding()
        .frame(minWidth: 460, minHeight: 260, alignment: .topLeading)
        .task(id: state.id) {
            if let session = state.session { await observe(session, id: state.id) }
        }
        .onAppear { autoConnect() }
        .onDisappear { disconnect() }
    }

    private func autoConnect() {
        state.clear(String(localized: "正在尝试启动本机 CLI…"))
        launcher.start { selected in
            code = ""
            state.connect(selected)
        } failed: { message in
            state.clear(message)
        }
    }

    private func connect() {
        guard let selected = CLISession(code: code) else {
            state.status = String(localized: "连接码格式有误，请完整复制终端显示的连接码。")
            return
        }
        launcher.stop()
        code = ""
        state.connect(selected)
    }

    private func disconnect() {
        launcher.stop()
        state.clear()
        code = ""
    }

    @MainActor
    private func observe(_ selected: CLISession, id: UUID) async {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let client = URLSession(configuration: config, delegate: LocalOnlyDelegate(), delegateQueue: nil)
        defer { client.invalidateAndCancel() }
        while !Task.isCancelled, state.id == id {
            do {
                let (data, response) = try await client.data(for: selected.request(revision: state.revision))
                guard !Task.isCancelled, state.id == id else { return }
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if try !state.accept(data, statusCode: http.statusCode, etag: http.value(forHTTPHeaderField: "ETag"), for: id) {
                    launcher.stop()
                    return
                }
            } catch {
                guard !Task.isCancelled, state.id == id else { return }
                state.status = String(localized: "服务暂不可用，正在重试。列表保留上次读取的内容。")
            }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }
}
