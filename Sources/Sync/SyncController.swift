import AppKit
import Foundation
import Network
import Observation
import Shared

/// 同步的宿主层。同步协议、合并、调度（改动后防抖、回到前台、前台每分钟、失败重试）全部由 Core 的
/// `RepositorySyncCoordinator` 负责；这里只提供配置、生命周期与网络状态，并记录结果。
@MainActor
@Observable
final class SyncController {
    enum Status: Equatable {
        case disabled
        case backingUp
        /// 云端没有同步文件，等待用户确认是否新建（多半是服务器地址不对）。
        case awaitingConfirmation
        case idle
        case syncing
        case succeeded(Date)
        case failed(String)
    }

    struct LogEntry: Identifiable, Equatable {
        let id = UUID()
        let date: Date
        let succeeded: Bool
        let applied: Int
        let message: String?
    }

    /// 同步结果（已从 Kotlin 对象转换，可以安全地跨线程传递）。
    struct Outcome: Sendable {
        let succeeded: Bool
        let applied: Int
        let failure: String?

        init(_ core: WebDavChangeLogSyncOutcome) {
            succeeded = core.succeeded
            applied = Int(core.remoteApplied)
            failure = core.failureMessage
        }
    }

    /// The main settings page and the separate settings window can be open at once.
    /// A URL alone cannot distinguish two 404s for the same account.
    struct CreationConfirmation: Equatable, Identifiable {
        let id = UUID()
        let remoteFileURL: String
    }

    private(set) var pendingCreation: CreationConfirmation?
    private(set) var status: Status = .disabled
    private(set) var log: [LogEntry] = []
    private(set) var settings: SyncSettings
    /// 最近一次启用同步前保存的云端备份。
    private(set) var lastBackup: URL?

    @ObservationIgnored private let database: DeadlinerDatabase
    @ObservationIgnored private let prepareForSync: @MainActor () -> Void
    @ObservationIgnored private let keychain: KeychainPasswordStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let didApplyRemoteChanges: () -> Void
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var configured = false
    @ObservationIgnored private var appActive = true
    @ObservationIgnored private var backgroundTimer: Timer?
    @ObservationIgnored private let backupSession: URLSession
    @ObservationIgnored private let backupDirectory: () throws -> URL
    @ObservationIgnored private var sleepObservers: [NSObjectProtocol] = []
    /// 唤醒后的等待期：此时网络常常还没准备好（例如 VPN 的域名解析），先不同步。
    @ObservationIgnored private var wakeGraceUntil: Date?
    @ObservationIgnored private var wakeTask: DispatchWorkItem?
    @ObservationIgnored private var retryTask: DispatchWorkItem?
    /// 连续的临时网络错误次数。第一次只记录、不显示为失败。
    @ObservationIgnored private var transientFailures = 0
    /// 每次开始或停止配置时 +1；后台读完钥匙串回来时，只有仍是最新一次才继续。
    @ObservationIgnored private var configurationGeneration = 0

    @ObservationIgnored private var started = false
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var preflightTask: _Concurrency.Task<Void, Never>?
    @ObservationIgnored private var deferredPreflight = false
    @ObservationIgnored private var manualAfterBackup = false
    @ObservationIgnored private var logAccount: SyncSettings?
    @ObservationIgnored private var delivered = DeliveredOutcomes()

    /// 唤醒后等多久再同步。
    static let wakeGraceSeconds: TimeInterval = 30
    /// 后台遇到临时错误后多久重试一次（前台由 Core 负责重试）。
    static let transientRetrySeconds: TimeInterval = 60

    init(database: DeadlinerDatabase, keychain: KeychainPasswordStore = .init(), defaults: UserDefaults = .standard,
         backupSession: URLSession = DAVSession.shared, backupDirectory: @escaping () throws -> URL = RemoteBackup.defaultDirectory,
         prepareForSync: @escaping @MainActor () -> Void = {},
         didApplyRemoteChanges: @escaping () -> Void) {
        self.prepareForSync = prepareForSync
        self.database = database
        self.keychain = keychain
        self.defaults = defaults
        self.backupSession = backupSession
        self.backupDirectory = backupDirectory
        self.didApplyRemoteChanges = didApplyRemoteChanges
        settings = SyncSettings.load(from: defaults)
        logAccount = settings
    }

    /// 表单会在用户编辑服务器或账号时重新读取。测试宿主不能读取正式钥匙串。
    func storedPassword(for form: SyncSettings) async -> String? {
        guard form.validationError == nil, !stopped else { return nil }
        let store = keychain
        return await _Concurrency.Task.detached(priority: .userInitiated) { store.password(for: form) }.value
    }

    /// 窗口重开会再次调用 start。不能因此绕过备份或 404 确认。
    func start() {
        guard !started, !stopped else { return }
        started = true
        startNetworkMonitor()
        observeSleep()
        restartBackgroundTimer()
        if settings.enabled, status == .disabled { loadSavedAccount() }
    }

    /// 保存账号的同时标记待预检，成功备份或用户明确批准新建后才能清除标记。
    /// 保留既有的“缺密码时保存表单，但不切换运行中的账号”语义。
    func save(_ newSettings: SyncSettings, password: String?) throws {
        guard !stopped else { throw SyncError.invalid(String(localized: "已停止")) }
        var form = newSettings
        form.backgroundInterval = settings.backgroundInterval
        let hasAddress = !form.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasAddress, let error = form.addressError { throw SyncError.invalid(error) }
        if form.enabled || password?.isEmpty == false, let error = form.validationError { throw SyncError.invalid(error) }
        if let password, !password.isEmpty {
            guard keychain.setPassword(password, url: form.normalizedURL, username: form.username) else {
                throw SyncError.invalid(String(localized: "无法把密码保存到钥匙串"))
            }
        }
        if form.enabled { defaults.set(true, forKey: SyncSettings.preflightKey) }
        settings = form
        form.save(to: defaults)
        if !form.enabled {
            defaults.removeObject(forKey: SyncSettings.preflightKey)
            disable()
            selectAccount(form)
            return
        }
        guard let stored = password.flatMap({ $0.isEmpty ? nil : $0 }) ?? keychain.password(for: form), !stored.isEmpty else {
            // 一个旧账号的 404 对话框或备份不能授权新账号的写入。
            if !configured { disable() }
            throw SyncError.invalid(String(localized: "请填写应用密码"))
        }
        disable()
        selectAccount(form)
        beginBackup(for: form, password: stored)
    }

    private func selectAccount(_ form: SyncSettings) {
        if logAccount?.sameAccount(as: form) != true {
            lastBackup = nil
            log = []
        }
        logAccount = form
    }

    private func isCurrent(_ form: SyncSettings, _ generation: Int) -> Bool {
        !stopped && settings.enabled && settings.sameAccount(as: form) && configurationGeneration == generation
    }

    /// 重启后、手动重试和确认新建都要按当前账号重新取密码，避免在等待期间保存明文。
    private func loadSavedAccount(approved: Bool = false) {
        guard !stopped, settings.enabled else { return }
        guard settings.validationError == nil else {
            status = .failed(String(localized: "同步设置不完整"))
            return
        }
        configurationGeneration += 1
        let generation = configurationGeneration
        let account = settings
        let needsBackup = !approved && defaults.bool(forKey: SyncSettings.preflightKey)
        status = needsBackup ? .backingUp : .idle
        preflightTask?.cancel()
        preflightTask = _Concurrency.Task { [weak self] in
            guard let self else { return }
            let secret = await storedPassword(for: account)
            guard !_Concurrency.Task.isCancelled, isCurrent(account, generation) else { return }
            guard let secret, !secret.isEmpty else {
                status = .failed(String(localized: "同步设置不完整"))
                return
            }
            if needsBackup {
                beginBackup(for: account, password: secret)
            } else {
                configureApproved(account, password: secret)
            }
        }
    }

    private func beginBackup(for account: SyncSettings, password: String) {
        guard !sleeping, !inWakeGrace else {
            deferredPreflight = true
            status = .idle
            return
        }
        guard !AppDelegate.isRunningTests || backupSession !== DAVSession.shared else {
            status = .failed(String(localized: "测试运行中，不连接 WebDAV"))
            return
        }
        let generation = configurationGeneration
        status = .backingUp
        let backup: RemoteBackup
        do {
            backup = RemoteBackup(settings: account, password: password, session: backupSession, directory: try backupDirectory())
        } catch {
            status = .failed(error.localizedDescription)
            return
        }
        preflightTask = _Concurrency.Task { [weak self] in
            do {
                let result = try await backup.run()
                guard let self, !_Concurrency.Task.isCancelled, self.isCurrent(account, generation) else { return }
                switch result {
                case .saved(let file):
                    self.lastBackup = file
                    self.configureApproved(account, password: password)
                case .nothingToBackUp:
                    self.pendingCreation = CreationConfirmation(remoteFileURL: self.remoteFileURL)
                    self.status = .awaitingConfirmation
                }
            } catch {
                guard let self, !_Concurrency.Task.isCancelled, self.isCurrent(account, generation) else { return }
                self.status = .failed(error.localizedDescription)
            }
        }
    }

    func confirmCreatingRemoteFile(_ confirmation: CreationConfirmation) {
        guard !stopped, status == .awaitingConfirmation, pendingCreation == confirmation else { return }
        pendingCreation = nil
        loadSavedAccount(approved: true)
    }

    @discardableResult
    func cancelPendingSync(_ confirmation: CreationConfirmation) -> Bool {
        guard !stopped, status == .awaitingConfirmation, pendingCreation == confirmation else { return false }
        settings.enabled = false
        settings.save(to: defaults)
        defaults.removeObject(forKey: SyncSettings.preflightKey)
        disable()
        return true
    }

    var remoteFileURL: String { settings.normalizedURL + RemoteBackup.remotePath }

    func syncNow() {
        guard !stopped else { return }
        if configured {
            status = .syncing
            _ = database.startSync(trigger: SyncTrigger.manual, onComplete: completionHandler())
        } else if settings.enabled, case .failed = status {
            manualAfterBackup = true
            loadSavedAccount()
        }
    }

    func setForeground(_ active: Bool) {
        appActive = active
        guard configured else { return }
        database.setSyncForeground(active: active)
    }

    /// 应用不在前台时的同步间隔（分钟，0 为关闭）。前台时由 Core 负责（改动后、每分钟）。
    func setBackgroundInterval(_ minutes: Int) {
        guard !stopped else { return }
        settings.backgroundInterval = SyncSettings.validatedInterval(minutes)
        settings.save(to: defaults)
        restartBackgroundTimer()
    }

    private func restartBackgroundTimer() {
        backgroundTimer?.invalidate()
        backgroundTimer = nil
        let minutes = settings.backgroundInterval
        guard minutes > 0 else { return }
        backgroundTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes) * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.configured, !self.appActive, !self.sleeping, !self.inWakeGrace else { return }
                self.startBackgroundSync()
            }
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        disable()
        sleepObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        sleepObservers = []
        wakeTask?.cancel()
        wakeTask = nil
        backgroundTimer?.invalidate()
        backgroundTimer = nil
        monitor?.cancel()
        monitor = nil
    }

    /// 测试使用：用内存实现代替 WebDAV。
    func configureForTesting(transport: any SyncBlobTransport) {
        guard !stopped else { return }
        disable()
        prepareForSync()
        database.setSyncForeground(active: appActive)
        database.setSyncNetworkAvailable(available: !sleeping && !inWakeGrace)
        database.configureAutomaticTransportSync(transport: transport, onComplete: completionHandler())
        configured = true
        status = .idle
    }

    // MARK: - Private

    private func configureApproved(_ account: SyncSettings, password: String) {
        guard !stopped, settings.enabled, settings.sameAccount(as: account), account.validationError == nil else { return }
        defaults.removeObject(forKey: SyncSettings.preflightKey)
        // 独立的测试宿主只允许注入的 URLProtocol 和内存传输，不创建真实 Core 网络连接。
        guard !AppDelegate.isRunningTests else {
            status = .failed(String(localized: "测试运行中，不连接 WebDAV"))
            return
        }
        let configuration = WebDavTransportConfiguration(
            baseUrl: account.normalizedURL,
            credentials: WebDavCredentials(username: account.username, password: password),
            requestTimeoutMillis: 15_000
        )
        prepareForSync()
        database.setSyncForeground(active: appActive)
        database.setSyncNetworkAvailable(available: !sleeping && !inWakeGrace && monitor?.currentPath.status != .unsatisfied)
        database.configureAutomaticWebDavSync(configuration: configuration, onComplete: completionHandler())
        configured = true
        status = .idle
        if manualAfterBackup && !appActive { syncNow() }
        manualAfterBackup = false
    }

    private func disable() {
        pendingCreation = nil
        configurationGeneration += 1
        preflightTask?.cancel()
        preflightTask = nil
        deferredPreflight = false
        manualAfterBackup = false
        retryTask?.cancel()
        retryTask = nil
        transientFailures = 0
        delivered = DeliveredOutcomes()
        if configured { database.disableAutomaticSync() }
        configured = false
        status = .disabled
    }

    /// Core 先通知全局监听器，再把同一个结果交给所有等待者。
    /// 仅按实例去重（不同轮次的相同内容仍须保留）。锁保护短队列，不保留任务内容。
    private final class DeliveredOutcomes: @unchecked Sendable {
        private let lock = NSLock()
        private var recent: [WebDavChangeLogSyncOutcome] = []

        func insert(_ outcome: WebDavChangeLogSyncOutcome) -> Bool {
            lock.withLock {
                if recent.contains(where: { $0 === outcome }) { return false }
                recent.append(outcome)
                if recent.count > 16 { recent.removeFirst() }
                return true
            }
        }
    }

    private func completionHandler() -> (WebDavChangeLogSyncOutcome) -> Void {
        let generation = configurationGeneration
        let delivered = delivered
        return { @Sendable [weak self] outcome in
            guard delivered.insert(outcome) else { return }
            let converted = Outcome(outcome)
            DispatchQueue.main.async {
                guard let self, self.configured, !self.stopped, self.configurationGeneration == generation else { return }
                self.record(converted)
            }
        }
    }

    private func record(_ outcome: Outcome) {
        let transient = !outcome.succeeded && Self.isTransient(outcome.failure ?? "")
        transientFailures = transient ? transientFailures + 1 : 0
        // 第一次临时错误（刚唤醒、网络切换）不当作失败显示，稍后自动重试。
        let quiet = transient && transientFailures == 1
        let message = quiet ? Self.transientMessage : outcome.failure.map(Self.friendly)
        let entry = LogEntry(date: Date(), succeeded: outcome.succeeded, applied: outcome.applied, message: message)
        log.insert(entry, at: 0)
        if log.count > 50 { log.removeLast(log.count - 50) }
        if outcome.succeeded {
            status = .succeeded(entry.date)
            Diagnostics.sync.info("sync succeeded applied=\(outcome.applied, privacy: .public)")
        } else if quiet {
            if case .syncing = status { status = .idle }
            Diagnostics.sync.notice("sync transient failure, retrying: \(outcome.failure ?? "", privacy: .private)")
            if !appActive { scheduleTransientRetry() }
        } else {
            status = .failed(entry.message ?? String(localized: "同步失败"))
            Diagnostics.sync.error("sync failed transient=\(transient, privacy: .public): \(outcome.failure ?? "", privacy: .private)")
        }
        if outcome.applied > 0 { didApplyRemoteChanges() }
    }

    private var inWakeGrace: Bool { wakeGraceUntil.map { Date() < $0 } ?? false }

    private func startBackgroundSync() {
        _ = database.startSync(trigger: SyncTrigger.periodic, onComplete: completionHandler())
    }

    private func scheduleTransientRetry() {
        retryTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.configured, !self.appActive, !self.sleeping, !self.inWakeGrace else { return }
            self.startBackgroundSync()
        }
        retryTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.transientRetrySeconds, execute: task)
    }

    /// 睡眠前把网络标为不可用；唤醒后等一会儿再恢复，避免在网络就绪前同步失败。
    private func observeSleep() {
        guard sleepObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.willSleep() }
        })
        sleepObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didWake() }
        })
    }

    func willSleep() {
        guard !stopped else { return }
        sleeping = true
        wakeTask?.cancel()
        if status == .backingUp {
            configurationGeneration += 1
            preflightTask?.cancel()
            deferredPreflight = true
            status = .idle
        }
        retryTask?.cancel()
        if configured { database.setSyncNetworkAvailable(available: false) }
    }

    func didWake(grace: TimeInterval = SyncController.wakeGraceSeconds) {
        guard !stopped else { return }
        sleeping = false
        wakeGraceUntil = Date().addingTimeInterval(grace)
        wakeTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self, !self.stopped, !self.sleeping else { return }
            self.wakeGraceUntil = nil
            if self.deferredPreflight {
                self.deferredPreflight = false
                self.loadSavedAccount()
                return
            }
            guard self.configured else { return }
            // 恢复网络状态：前台时 Core 会立即同步一次；后台时补上等待期内跳过的那次。
            self.database.setSyncNetworkAvailable(available: self.monitor?.currentPath.status != .unsatisfied)
            if !self.appActive { self.startBackgroundSync() }
        }
        wakeTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + grace, execute: task)
    }

    static let transientMessage = String(localized: "暂时连不上服务器（可能刚唤醒或网络切换），稍后自动重试")

    /// 找不到服务器、超时、断网、连接中断等临时错误（NSURLError -1001/-1003/-1004/-1005/-1009 等）。
    static func isTransient(_ message: String) -> Bool {
        let codes = ["-1001", "-1003", "-1004", "-1005", "-1009", "-1020"]
        if codes.contains(where: { message.contains("Code=\($0)") || message.contains("code: \($0)") || message.contains("(\($0))") }) { return true }
        let phrases = ["timed out", "timeout", "could not be found", "unresolvedaddress", "nodename nor servname",
                       "network connection was lost", "appears to be offline", "network is unavailable", "no such record"]
        let lower = message.lowercased()
        return phrases.contains { lower.contains($0) }
    }

    private func startNetworkMonitor() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.configured, !self.sleeping, !self.inWakeGrace else { return }
                    self.database.setSyncNetworkAvailable(available: available)
                }
            }
        }
        monitor.start(queue: .global(qos: .utility))
        self.monitor = monitor
    }

    /// 把常见的传输错误转成中文说明；不包含密码。
    static func friendly(_ message: String) -> String {
        if message.contains("HTTP 401") || message.contains("HTTP 403") { return String(localized: "用户名或应用密码不正确（\(message)）") }
        if message.contains("HTTP 404") { return String(localized: "服务器上找不到同步目录（\(message)）") }
        if message.contains("conditional write") { return String(localized: "云端数据刚被其他设备更新，稍后会自动重试") }
        if message.localizedCaseInsensitiveContains("timeout") || message.localizedCaseInsensitiveContains("timed out") { return String(localized: "连接超时，请检查网络") }
        if isTransient(message) { return String(localized: "连不上服务器，请检查网络或 VPN（\(message)）") }
        return message
    }
}

enum SyncError: LocalizedError, Equatable {
    case invalid(String)
    var errorDescription: String? {
        switch self { case .invalid(let message): message }
    }
}
