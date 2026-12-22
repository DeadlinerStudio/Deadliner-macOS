import Foundation
import Shared
import XCTest
@testable import DeadlinerTestHost

/// All requests are intercepted in process, including failure and cancellation paths.
private final class AuditDAV: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var payload = Data()
    nonisolated(unsafe) private static var calls: [String] = []
    nonisolated(unsafe) private static var getStatus = 404
    nonisolated(unsafe) private static var putStatus = 201
    nonisolated(unsafe) private static var etag: String?
    nonisolated(unsafe) private static var deletionStatus = 204

    static func reset(get: Int = 404, put: Int = 201, tag: String? = nil, delete: Int = 204, body: String = #"{"formatVersion":6}"#) {
        lock.withLock {
            calls = []
            payload = Data(body.utf8)
            getStatus = get
            putStatus = put
            etag = tag
            deletionStatus = delete
        }
    }

    static var requests: [String] { lock.withLock { calls } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let method = request.httpMethod ?? "GET"
        let (status, tag) = Self.lock.withLock { () -> (Int, String?) in
            Self.calls.append("\(method) \(url.path)")
            switch method {
            case "PROPFIND": return (207, nil)
            case "PUT": return (Self.putStatus, nil)
            case "DELETE": return (Self.deletionStatus, nil)
            default: return (Self.getStatus, Self.etag)
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: tag.map { ["ETag": $0] })!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if method == "GET", status == 200 { client?.urlProtocol(self, didLoad: Self.lock.withLock { Self.payload }) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class SyncSafetyTests: XCTestCase {
    private var directory: URL!
    private var container: MacCoreContainer!
    private var settings = SyncSettings(serverURL: "https://dav.example.test/dav/", username: "test", enabled: true)
    private var session: URLSession!
    private var defaults: UserDefaults!
    private let suite = "deadliner-sync-audit-\(UUID().uuidString)"
    private let passwords = KeychainPasswordStore(service: "com.deadliner.macos.tests.\(UUID().uuidString)")
    private var controller: SyncController!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        container = MacCoreContainer(databaseURL: directory.appendingPathComponent("qa.db"), deviceId: "test")
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuditDAV.self]
        session = URLSession(configuration: config)
        AuditDAV.reset()
        controller = makeController()
    }

    private func makeController() -> SyncController {
        let path = directory.appendingPathComponent("backups")
        return SyncController(database: container.database, keychain: passwords, defaults: defaults,
                              backupSession: session, backupDirectory: { path }) {}
    }

    override func tearDown() async throws {
        controller?.stop()
        session?.invalidateAndCancel()
        passwords.deletePassword(url: settings.normalizedURL, username: settings.username)
        container?.close()
        defaults?.removePersistentDomain(forName: suite)
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    private func settle(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(4)
        while !condition() && Date() < deadline {
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "Timed out, last sync state \(controller.status)")
    }

    func testURLCannotChangeResourceOrPersistEmbeddedSecrets() async throws {
        for url in ["https://name:secret@dav.test/data", "https://name@dav.test", "https:///data",
                    "https://dav.test/data?token=sample", "https://dav.test/a#b", "https://dav.test:65536/",
                    "https://dav.test:0/", "https://dav.test/a\nb"] {
            var form = SyncSettings(serverURL: url, username: "synthetic", enabled: true)
            XCTAssertNotNil(form.validationError)
            let checks = await WebDavProbe(settings: form, password: "example", session: session).run()
            XCTAssertEqual(checks.first?.state, .failed)
            form.enabled = false
            XCTAssertThrowsError(try controller.save(form, password: nil))
            XCTAssertEqual(SyncSettings.load(from: defaults).serverURL, "")
        }
        XCTAssertTrue(AuditDAV.requests.isEmpty)
    }

    func testNormalizeSchemeBeforePassingItToCaseSensitiveCore() {
        var form = settings
        form.serverURL = "  HTTPS://dav.example.test/Folder%20One  "
        XCTAssertNil(form.validationError)
        XCTAssertEqual(form.normalizedURL, "https://dav.example.test/Folder%20One/")
        form.serverURL = "http://[::1]:8080/path"
        XCTAssertNil(form.validationError)
        form.username = "\n"
        XCTAssertNotNil(form.validationError)
    }

    func testProbeDoesNotDeleteIfCreateWasRejected() async throws {
        AuditDAV.reset(put: 412)
        let checks = await WebDavProbe(settings: settings, password: "example", session: session).run()
        XCTAssertEqual(checks.last?.id, "write")
        XCTAssertEqual(checks.last?.state, .failed)
        try await _Concurrency.Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(AuditDAV.requests.contains { $0.hasPrefix("DELETE ") })
    }

    func testProbeFinishesCleanupEvenIfETagIsMissing() async {
        AuditDAV.reset(get: 200)
        let checks = await WebDavProbe(settings: settings, password: "example", session: session).run()
        XCTAssertEqual(checks.last?.id, "etag")
        XCTAssertEqual(checks.last?.state, .failed)
        let deletions = AuditDAV.requests.filter { $0.hasPrefix("DELETE /dav/Deadliner/.mac-probe-") }
        XCTAssertEqual(deletions.count, 1)
        XCTAssertEqual(AuditDAV.requests.last, deletions.first)
    }

    func testProbeRejectsETagFromErrorAndReportsIncompleteCleanup() async {
        AuditDAV.reset(get: 500, tag: "\"error-page\"", delete: 403)
        let checks = await WebDavProbe(settings: settings, password: "example", session: session).run()
        XCTAssertEqual(checks.first { $0.id == "etag" }?.state, .failed)
        XCTAssertEqual(checks.last?.id, "cleanup")
        XCTAssertEqual(checks.last?.state, .warning)
        XCTAssertFalse(checks.contains { $0.id == "matchWrite" })
    }

    func testHTTP200LoginPageCannotApproveCloudSync() async throws {
        AuditDAV.reset(get: 200, body: "<html>Sign in</html>")
        try controller.save(settings, password: "example")
        try await settle { self.controller.status.isFailure }
        XCTAssertNil(controller.lastBackup)
        XCTAssertTrue(defaults.bool(forKey: SyncSettings.preflightKey))
        AuditDAV.reset(get: 404)
        controller.syncNow()
        try await settle { self.controller.status == .awaitingConfirmation || self.controller.status.isFailure }
        XCTAssertEqual(controller.status, .awaitingConfirmation)
    }

    func testMalformedRemoteContentFailsBeforeAnyWriteAndV5RemainsSupported() async throws {
        let backup = RemoteBackup(settings: settings, password: "example", session: session, directory: directory)
        for response in ["", "[]", #"{"error":"quota"}"#, #"{"formatVersion":99}"#,
                         #"{"formatVersion":6,"changes":"broken"}"#, #"{"snapshot":[]}"#, #"{"formatVersion":6"#] {
            AuditDAV.reset(get: 200, body: response)
            do { _ = try await backup.run(); XCTFail("Accepted invalid 200 body \(response)") }
            catch { XCTAssertTrue(error is SyncError) }
            XCTAssertEqual(AuditDAV.requests.map { $0.split(separator: " ").first }, ["GET"])
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(files.filter { $0.hasSuffix(".json") }.isEmpty)
        for response in [#"{"changes":[]}"#, #"{"formatVersion":5,"changes":[]}"#, #"{"formatVersion":6,"changes":[]}"#] {
            AuditDAV.reset(get: 200, body: response)
            guard case .saved(let file) = try await backup.run() else { return XCTFail("Missing backup") }
            XCTAssertEqual(try Data(contentsOf: file), Data(response.utf8))
        }
    }

    func testPreflightAcceptsRealCoreAndMigratableSnapshotEnvelopes() throws {
        try TaskCommands(database: container.database, writes: container.writes) {}.save(TaskDraft(title: "remote QA"))
        let merged = container.database.sync.mergeRemotePayload(remotePayload: nil)
        let raw = try XCTUnwrap(merged.payload)
        XCTAssertTrue(RemoteBackup.hasSyncEnvelope(Data(raw.utf8)))
        for version in 3...6 {
            XCTAssertTrue(RemoteBackup.hasSyncEnvelope(Data(#"{"formatVersion":\#(version),"snapshot":{"format_version":\#(version)}} "#.utf8)))
        }
        for raw in [#"{"formatVersion":6,"error":"denied"}"#, #"{"snapshot":{"format_version":9}}"#,
                    #"{"changes":[42]}"#, #"{"formatVersion":"invalid"}"#] {
            XCTAssertFalse(RemoteBackup.hasSyncEnvelope(Data(raw.utf8)))
        }
    }

    func testCloudBackupsAreDistinctAndRecoverable() async throws {
        AuditDAV.reset(get: 200)
        let backup = RemoteBackup(settings: settings, password: "example", session: session, directory: directory)
        var files: Set<URL> = []
        for _ in 0..<4 {
            guard case .saved(let file) = try await backup.run() else { return XCTFail("Missing backup") }
            XCTAssertEqual(try Data(contentsOf: file), Data(#"{"formatVersion":6}"#.utf8))
            files.insert(file)
        }
        XCTAssertEqual(files.count, 4)
    }

    func testRepeatingOrFailedRestoreDoesNotOverwritePriorSafetyCopy() throws {
        let commands = TaskCommands(database: container.database) {}
        let backup = LocalBackup(database: container.database)
        try commands.save(TaskDraft(title: "original"))
        let old = container.database.backups.export()
        try commands.save(TaskDraft(title: "second"))
        let first = try backup.restore(old, safetyDirectory: directory)
        let before = try Data(contentsOf: first)
        XCTAssertThrowsError(try backup.restore(#"{"formatVersion":99,"snapshot":{}}"#, safetyDirectory: directory))
        let second = try backup.restore(old, safetyDirectory: directory)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try Data(contentsOf: first), before)
        try backup.restore(LocalBackup.check(Data(contentsOf: first)), safetyDirectory: directory)
        XCTAssertEqual(Set(container.database.tasks.list().filter { !$0.isDeleted }.map(\.title)), ["original", "second"])
    }

    func testDisablingBeforeBackupCallbackKeepsSyncDisabled() async throws {
        AuditDAV.reset(get: 200)
        try controller.save(settings, password: "example")
        var disabled = settings
        disabled.enabled = false
        try controller.save(disabled, password: nil)
        try await _Concurrency.Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(controller.status, .disabled)
        XCTAssertNil(controller.lastBackup)
        XCTAssertFalse(SyncSettings.load(from: defaults).enabled)
    }

    func testRestartMustRepeatMissingFileCheckUntilApproved() async throws {
        try controller.save(settings, password: "example")
        try await settle { self.controller.status == .awaitingConfirmation }
        controller.setBackgroundInterval(30)
        controller.stop()
        controller = makeController()
        controller.start()
        try await settle { self.controller.status == .awaitingConfirmation || self.controller.status.isFailure }
        XCTAssertEqual(controller.status, .awaitingConfirmation)
        XCTAssertEqual(AuditDAV.requests.filter { $0.hasPrefix("GET ") }.count, 2)
        XCTAssertTrue(controller.cancelPendingSync(try XCTUnwrap(controller.pendingCreation)))
        XCTAssertFalse(SyncSettings.load(from: defaults).enabled)
        XCTAssertEqual(SyncSettings.load(from: defaults).backgroundInterval, 30)
    }

    func testOldDialogCannotApproveNewAccountOrCancelNewCheck() async throws {
        try controller.save(settings, password: "example")
        try await settle { self.controller.status == .awaitingConfirmation }
        let first = try XCTUnwrap(controller.pendingCreation)
        let approve = { self.controller.confirmCreatingRemoteFile(first) }
        var other = settings
        other.username = "other"
        defer { passwords.deletePassword(url: other.normalizedURL, username: other.username) }
        try controller.save(other, password: "synthetic-only")
        try await settle { self.controller.status == .awaitingConfirmation }
        approve()
        XCTAssertEqual(controller.status, .awaitingConfirmation)
        XCTAssertTrue(defaults.bool(forKey: SyncSettings.preflightKey))
        let second = try XCTUnwrap(controller.pendingCreation)
        let cancel = { self.controller.cancelPendingSync(second) }
        try controller.save(other, password: "synthetic-only")
        try await settle { self.controller.status == .awaitingConfirmation }
        XCTAssertFalse(cancel())
        XCTAssertEqual(controller.status, .awaitingConfirmation)
        XCTAssertTrue(controller.settings.enabled)
        XCTAssertTrue(defaults.bool(forKey: SyncSettings.preflightKey))
        XCTAssertEqual(AuditDAV.requests.map { $0.split(separator: " ").first }, ["GET", "GET", "GET"])
        let latest = try XCTUnwrap(controller.pendingCreation)
        XCTAssertNotEqual(second.id, latest.id)
        XCTAssertEqual(latest.remoteFileURL, controller.remoteFileURL)
        controller.confirmCreatingRemoteFile(latest)
        XCTAssertNil(controller.pendingCreation)
        XCTAssertFalse(controller.cancelPendingSync(latest))
        // TestHost blocks live transport after consuming the valid, one-shot approval.
        try await settle { self.controller.status.isFailure }
        XCTAssertFalse(defaults.bool(forKey: SyncSettings.preflightKey))
    }

    func testManualRetryAfterFailedPreflightStillAsksBeforeCreation() async throws {
        AuditDAV.reset(get: 503)
        try controller.save(settings, password: "example")
        try await settle { self.controller.status.isFailure }
        AuditDAV.reset(get: 404)
        controller.syncNow()
        try await settle { self.controller.status == .awaitingConfirmation }
        XCTAssertEqual(AuditDAV.requests.map { $0.split(separator: " ").first }, ["GET"])
        XCTAssertNil(controller.lastBackup)
    }

    func testStaleFormCannotUndoLiveIntervalOrOverflowOnLoad() throws {
        defaults.set(Int.max, forKey: "sync.backgroundInterval")
        XCTAssertEqual(SyncSettings.load(from: defaults).backgroundInterval, 15)
        var stale = settings
        stale.enabled = false
        controller.setBackgroundInterval(60)
        try controller.save(stale, password: nil)
        XCTAssertEqual(controller.settings.backgroundInterval, 60)
        XCTAssertEqual(SyncSettings.load(from: defaults).backgroundInterval, 60)
    }

    func testOneTransportOutcomeIsOnlyRecordedOnce() async throws {
        controller.configureForTesting(transport: InMemoryBlobTransport())
        try await settle { !self.controller.log.isEmpty }
        let before = controller.log.count
        controller.syncNow()
        try await settle { self.controller.log.count > before }
        try await _Concurrency.Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(controller.log.count, before + 1)
    }
}

private extension SyncController.Status {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}
