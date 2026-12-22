import XCTest
import Shared
@testable import DeadlinerTestHost

private final class FakeService: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let status = Int(request.url!.host!.prefix(3)) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("secret-key".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class LifiErrorTextsTests: XCTestCase {
    private func thrown(_ message: String) -> NSError {
        NSError(domain: "KotlinException", code: 0, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private var isEnglish: Bool { localizedExpectation(false, true) }

    /// Core 会给出的每个代码都要换成当前语言的说明，不把代码原样给用户。
    func testEveryRunErrorIsExplainedInTheAppLanguage() {
        let codes = ["LIFI_UNAVAILABLE", "HTTP_400", "HTTP_401", "HTTP_402", "HTTP_403", "HTTP_404", "HTTP_422", "HTTP_429", "HTTP_500", "HTTP_503",
                     "AI_REQUEST_TIMEOUT", "RUN_TIMEOUT", "AI_REQUEST_FAILED", "RUN_CANCELLED", "RUN_INTERRUPTED", "RUN_EXPIRED", "APPROVAL_EXPIRED",
                     "RUN_BUSY", "TOOL_FAILURE_LIMIT", "MODEL_CALL_LIMIT", "TOOL_CALL_LIMIT", "TOKEN_BUDGET_EXCEEDED", "NO_PROGRESS",
                     "INVALID_DECISION", "INVALID_ARGUMENTS", "UNSUPPORTED_TOOL", "EMPTY_RESPONSE"]
        for code in codes {
            let text = LifiErrorTexts.describe(code: code)
            XCTAssertFalse(text.contains("_"), "\(code): \(text)")
            XCTAssertEqual(text.range(of: "\\p{Han}", options: .regularExpression) == nil, isEnglish, "\(code): \(text)")
        }
        XCTAssertTrue(LifiErrorTexts.describe(code: "HTTP_418").contains("418"))
        XCTAssertTrue(LifiErrorTexts.describe(code: "SOMETHING_NEW").contains("SOMETHING_NEW"), "不认识的代码要留着，方便反馈")
        XCTAssertEqual(LifiErrorTexts.describe(code: "月度分析失败，请检查配置或稍后重试"),
                       localizedExpectation("月度分析失败，请检查配置或稍后重试", "The monthly analysis failed. Check your settings or try again later"))
    }

    /// AI 识别抛出的是网络库的英文信息，后面还带着服务返回的原文（可能有密钥）。
    func testRecognitionErrorsKeepOnlyTheReason() {
        func text(_ message: String) -> String { LifiErrorTexts.describe(thrown(message)) }
        let rejected = text(#"Client request(POST https://api.example.test/v1/chat/completions) invalid: 401 Unauthorized. Text: "bad key sk-secret: 500 ""#)
        XCTAssertEqual(rejected, LifiErrorTexts.describe(code: "HTTP_401"))
        XCTAssertEqual(text(#"Client request(POST https://api.example.test:8443/v1) invalid: 429 Too Many Requests. Text: """#), LifiErrorTexts.describe(status: 429))
        XCTAssertEqual(text(#"Server error(POST https://api.example.test/v1: 503 Service Unavailable. Text: """#), LifiErrorTexts.describe(status: 503))
        for single in [429, 503] {
            XCTAssertNotEqual(LifiErrorTexts.describe(status: single), LifiErrorTexts.describe(code: "HTTP_\(single)"), "只发了一次，不能说自动重试过")
        }
        let offline = LifiErrorTexts.describe(code: "AI_REQUEST_FAILED")
        XCTAssertEqual(text(#"Exception in http request: Error Domain=NSURLErrorDomain Code=-1009 "offline" UserInfo={}"#), offline)
        XCTAssertEqual(LifiErrorTexts.describe(URLError(.cannotConnectToHost)), offline)
        let timeout = LifiErrorTexts.describe(code: "AI_REQUEST_TIMEOUT")
        XCTAssertEqual(text(#"Exception in http request: Error Domain=NSURLErrorDomain Code=-1001 "timed out" UserInfo={}"#), timeout)
        XCTAssertEqual(text("Request timeout has expired [url=https://api.example.test, request_timeout=60000 ms]"), timeout)
        XCTAssertEqual(LifiErrorTexts.describe(URLError(.timedOut)), timeout)
        XCTAssertEqual(text("AI 数据解析失败"), LifiErrorTexts.describe(code: "EMPTY_RESPONSE"))
        XCTAssertFalse(text("sk-secret was rejected").contains("sk-secret"))
        XCTAssertEqual(LifiErrorTexts.describe(LifiAssistantStore.LifiError(message: "own words")), "own words")
    }

    func testMonthlyFailureAsksTheServiceForTheReason() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeService.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        func reason(_ host: String) async -> String? {
            await MonthlyInsightSettings.failureReason(url: "https://\(host).example.test/v1", model: "model", key: "secret-key", session: session)
        }
        let rejected = await reason("401"), busy = await reason("503"), fine = await reason("200"), offline = await reason("offline")
        XCTAssertEqual(rejected, LifiErrorTexts.describe(code: "HTTP_401"))
        XCTAssertEqual(busy, LifiErrorTexts.describe(status: 503))
        XCTAssertNil(fine, "服务正常时说不出原因，保留原来的提示")
        XCTAssertEqual(offline, LifiErrorTexts.describe(code: "AI_REQUEST_FAILED"))
        let insecure = await MonthlyInsightSettings.failureReason(url: "http://401.example.test/v1", model: "model", key: "secret-key", session: session)
        XCTAssertNil(insecure)
    }
}
