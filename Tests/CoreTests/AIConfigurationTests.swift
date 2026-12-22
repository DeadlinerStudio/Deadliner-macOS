import XCTest
@testable import DeadlinerTestHost

private final class FakeAIProbe: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var addresses: [String] = []
    static func clear() { lock.withLock { addresses = [] } }
    static var requests: [String] { lock.withLock { addresses } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        Self.lock.withLock { Self.addresses.append(url.absoluteString) }
        let status = url.host == "success.example.test" ? 200 : 401
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let echo = request.value(forHTTPHeaderField: "Authorization") ?? ""
        client?.urlProtocol(self, didLoad: Data(#"{"error":{"message":"Denied \#(echo)"}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class AIConfigurationTests: XCTestCase {
    private let suite = "deadliner-ai-qa-\(UUID().uuidString)"
    private let originalURL = "https://one.example.test/v1"
    private var defaults: UserDefaults!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)!
        defaults.set(originalURL, forKey: LifiSettings.urlKey)
        defaults.set("model", forKey: LifiSettings.modelKey)
    }

    override func tearDown() async throws { defaults?.removePersistentDomain(forName: suite) }

    func testSwitchingEndpointCannotSendOrSaveTheLastProvidersSecret() {
        let form = AIServiceForm(defaults: defaults)
        form.open { url in XCTAssertEqual(url, originalURL); return "example" }
        XCTAssertTrue(form.canProbe)
        form.url = originalURL + "/"
        XCTAssertTrue(form.canProbe)
        form.url = "https://two.example.test/v1"
        XCTAssertEqual(form.key, "")
        XCTAssertFalse(form.canProbe)
        XCTAssertFalse(form.save { _, _ in XCTFail("wrong provider"); return false })
        XCTAssertEqual(defaults.string(forKey: LifiSettings.urlKey), originalURL)
        form.key = "replacement"
        XCTAssertTrue(form.save { url, value in url == "https://two.example.test/v1" && value == "replacement" })
        XCTAssertEqual(defaults.string(forKey: LifiSettings.urlKey), form.url)
        XCTAssertFalse(defaults.dictionaryRepresentation().values.contains { $0 as? String == "replacement" })
    }

    func testProviderValidationAndCredentialWriteFailureAreAtomic() {
        let form = AIServiceForm(defaults: defaults)
        for url in ["http://invalid.test", "https:///v1", "https://a:b@invalid.test", "https://invalid.test/?token=abc",
                    "https://invalid.test/#x", "https://invalid.test:0", "https://invalid.test:65536", "https://test\\@other.test"] {
            form.url = url
            form.key = "example"
            XCTAssertFalse(form.canProbe)
            XCTAssertFalse(form.save { _, _ in XCTFail("unexpected write"); return true })
            XCTAssertEqual(defaults.string(forKey: LifiSettings.urlKey), originalURL)
        }
        form.url = "https://two.example.test/V1"
        form.key = "synthetic\ncredential"
        XCTAssertFalse(form.canProbe)
        form.key = "valid"
        XCTAssertFalse(form.save(monthlyEnabled: true) { _, _ in false })
        XCTAssertEqual(defaults.string(forKey: LifiSettings.urlKey), originalURL)
        XCTAssertFalse(defaults.bool(forKey: "overview.ai.enabled"))
        form.url = "https://two.example.test/?token=never-store"
        XCTAssertTrue(form.save(monthlyEnabled: false) { _, _ in XCTFail("should not write"); return true })
        XCTAssertEqual(defaults.string(forKey: LifiSettings.urlKey), originalURL)
    }

    func testNewProviderDoesNotInheritBackgroundPermissionsOrStaleForms() {
        let first = AIServiceForm(defaults: defaults)
        let stale = AIServiceForm(defaults: defaults)
        first.open { _ in "previous" }
        stale.open { _ in "previous" }
        for key in ["overview.ai.enabled", LifiSettings.silentAddKey, LifiSettings.autoApproveReadKey] {
            defaults.set(true, forKey: key)
        }
        first.url = "https://two.example.test/v2"
        first.model = "other"
        first.key = "replacement"
        XCTAssertTrue(first.save { _, _ in true })
        for key in ["overview.ai.enabled", LifiSettings.silentAddKey, LifiSettings.autoApproveReadKey] {
            XCTAssertFalse(defaults.bool(forKey: key), key)
        }
        XCTAssertFalse(stale.save { _, _ in XCTFail("An older window must not change the service"); return false })
        XCTAssertEqual(defaults.string(forKey: LifiSettings.urlKey), first.url)
    }

    func testTurningOffMonthlyReportsNeverChangesChatProvider() {
        let form = AIServiceForm(defaults: defaults)
        defaults.set(true, forKey: "overview.ai.enabled")
        form.url = "https://two.example.test/v2"
        form.model = "not-approved"
        form.key = "unrelated"
        XCTAssertTrue(form.save(monthlyEnabled: false) { _, _ in XCTFail("Unexpected key write"); return false })
        XCTAssertFalse(defaults.bool(forKey: "overview.ai.enabled"))
        XCTAssertEqual(defaults.string(forKey: LifiSettings.urlKey), originalURL)
        XCTAssertEqual(defaults.string(forKey: LifiSettings.modelKey), "model")
    }

    func testProbeUsesOnlyExplicitHTTPSServiceAndRedactsProviderEcho() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeAIProbe.self]
        let client = URLSession(configuration: config)
        defer { client.invalidateAndCancel() }
        FakeAIProbe.clear()
        _ = await MonthlyInsightSettings.probe(url: "https://one.example.test/v1?query=hidden", model: "model", key: "secret", session: client)
        XCTAssertEqual(FakeAIProbe.requests.count, 0)
        let rejected = await MonthlyInsightSettings.probe(url: originalURL, model: "model", key: "secret", session: client)
        XCTAssertTrue(rejected.contains("401"))
        XCTAssertFalse(rejected.contains("secret"))
        let ok = await MonthlyInsightSettings.probe(url: "https://success.example.test/v1/chat/completions/", model: "model", key: "secret", session: client)
        XCTAssertTrue(ok.contains("200"))
        XCTAssertEqual(FakeAIProbe.requests, [originalURL + "/chat/completions", "https://success.example.test/v1/chat/completions"])
    }

    func testStaleProbeDoesNotReportForEditedCredentials() async throws {
        let form = AIServiceForm(defaults: defaults)
        form.key = "synthetic"
        var pending: CheckedContinuation<String, Never>?
        form.probe { _, _, _ in await withCheckedContinuation { pending = $0 } }
        for _ in 0..<20 where pending == nil { await Task.yield() }
        XCTAssertTrue(form.probing)
        let old = try XCTUnwrap(pending)
        form.model = "other"
        XCTAssertFalse(form.probing)
        form.probe { _, _, _ in "new result" }
        for _ in 0..<20 where form.probing { await Task.yield() }
        old.resume(returning: "old result")
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(form.message, "new result")
    }

    func testQuickAddRejectsLateResponsesAfterEditTypeChangeOrClose() async throws {
        for action in 0...2 {
            let state = QuickAddState()
            state.text = "QA old"
            var pending: CheckedContinuation<String, Never>?
            state.recognize { _, _ in await withCheckedContinuation { pending = $0 } }
            for _ in 0..<20 where pending == nil { await Task.yield() }
            XCTAssertTrue(state.recognizing)
            XCTAssertFalse(state.canAdd)
            let old = try XCTUnwrap(pending)
            switch action {
            case 0: state.text = "QA new"
            case 1: state.kind = "HABIT"
            default: state.cancel()
            }
            let expected = state.proposal
            old.resume(returning: #"{"title":"wrong","source":"AI","ready":true}"#)
            for _ in 0..<4 { await Task.yield() }
            XCTAssertEqual(state.proposal, expected)
            XCTAssertFalse(state.recognizing)
        }
    }

    func testUnparseableQuickAddDateRequiresVisibleWarning() async throws {
        let state = QuickAddState()
        state.text = "QA"
        state.recognize { _, _ in #"{"title":"manual","source":"AI","dueAt":"2027-02-30 09:00","ready":true}"# }
        for _ in 0..<30 where state.recognizing { await Task.yield() }
        XCTAssertTrue(state.invalidDeadline)
        XCTAssertTrue(state.canAdd)
        state.text = ""
        XCTAssertFalse(state.invalidDeadline)
        XCTAssertFalse(state.canAdd)
    }
}
