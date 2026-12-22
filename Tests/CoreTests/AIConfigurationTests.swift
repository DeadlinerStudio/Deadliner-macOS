import XCTest
import class Shared.AiTaskProposal
import class Shared.QuickAddAiResult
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

    /// 规则会把「明晚8点」当成今天 8:00。没有把握的句子保留原文、不带猜出来的时间，也不能直接添加。
    func testQuickAddDoesNotSaveGuessesDirectly() {
        for text in ["明晚8点吃饭", "今晚8点开会", "取消明天下午3点的会", "月底交房租", "每隔两天跑步",
                     // 规则没有取走的时段会留在标题里
                     "明天晚8点吃饭", "周五晚8点聚餐", "后晚8点看电影", "明天夜里11点打电话", "明天晚上12点交报告", "每天晚10点睡觉", "每周五晚8点练琴",
                     // 不是时间的「点」、修饰名词的日期、规则不认识的说法
                     "整理一点东西", "早一点睡", "买一点水果", "明天3点开会", "昨天下午3点的会议纪要", "上周五的报告", "一周三次跑步",
                     // 节日、「零五」分和时间段的后一半没有取走
                     "元旦下午3点聚会", "国庆节上午10点出发", "明天下午三点零五开会", "明天 15:00-16:00 开会", "明天15:00到16:30开会", "明天9-11点开会",
                     "每天 9 点到 10 点背单词", "每周一三五 7-8点 跑步", "明天下午两点到四点开会", "明天3点半到下午5点开会", "明天十点零五分开会",
                     // 规则不认识的日子，时间会填成今天
                     "国庆后 23:58 开会", "元旦前 23:58 交报告", "圣诞前夜 23:58 聚餐", "春节期间 23:58 开会", "大年初一 23:58 拜年", "母亲节 23:58 打电话",
                     "生日当天 23:58 聚餐", "周末 23:58 看电影", "这个周末 23:58 看电影", "月初 23:58 对账",
                     "Friday 23:58 meeting", "On Fri 23:58 meeting", "Meeting 23:58 Sat", "Weekend 23:58 party", "Dec 25 23:58 dinner", "Dinner 25 Dec 23:58",
                     "不用明天交报告", "礼拜五开会", "天天背单词", "明天之后交", "今天0点0分交报告",
                     "Submit report tomorrow at 3pm", "Submit report 3pm tomorrow", "Dinner tonight at 8", "Dinner tomorrow at 8",
                     "Dinner tomorrow night 8:30", "Meeting 3:30 p.m. tomorrow", "Pay rent by Friday", "Submit report by tomorrow"] {
            let state = QuickAddState()
            state.text = text
            XCTAssertTrue(state.needsReview, text)
            XCTAssertFalse(state.canAdd, text)
            XCTAssertNotNil(state.message, text)
            XCTAssertEqual(state.proposal?.title, text)
            XCTAssertNil(state.proposal?.dueAt, text)
            XCTAssertNil(state.proposal?.taskDraft.dueAt, text)
        }
        for text in ["买牛奶", "明天下午3点交报告", "明天晚上8点吃饭", "明天下午两点半开会", "明天8点开会", "明天凌晨2点看球", "周五交作业",
                     "每天读书", "每周三次跑步", "每周一三五跑步 7:30", "每周一三五晚上8点不喝酒", "每天不熬夜",
                     // 普通词语里的「晚」「别」「不」「前」、书名和数字都不影响
                     "明天准备晚饭", "明天早上8点整理晚会节目", "明天下午3点和朋友告别", "明天买不锈钢锅", "明天前往机场", "取消订阅",
                     "明天下午3点准备元旦晚会", "明天元旦", "明天圣诞节晚上8点聚餐", "明天上午10点零基础课程", "明天下午3点打印 A-3 表格",
                     "明天下午3点复习《三体》", "明天复习 Chapter 3", "昨天的会议纪要",
                     // 横线和「到」两边不是几点
                     "作业3 - 第二部分", "版本 2.0 - 发布说明", "会议室 5 - 明天下午3点周会", "冲刺 12 - 计划会 明天10:00", "每天跑 3 - 5 公里", "看 90 ~ 100 页",
                     "每天背 20 到 30 个单词", "零三年的照片整理", "明天下午3点到3号楼开会", "周五 - 下午3点评审",
                     // 写明了「今天」
                     "今天国庆 23:58 看晚会", "今天 23:58 买 圣诞 礼物", "Pack for Friday trip today 23:58",
                     "Phase 2 - design review tomorrow 15:00", "Invoice 1042 - send tomorrow", "Buy sun cream 23:58", "Prepare Friday slides tomorrow 15:00",
                     "Buy milk", "Submit report tomorrow", "Read daily", "Buy 2 eggs today", "Submit report v2 tomorrow", "Run 5km daily",
                     "Work on essay", "Buy bread or rolls", "Hand in the report tomorrow 15:00", "Read every day"] {
            let state = QuickAddState()
            state.text = text
            XCTAssertFalse(state.needsReview, text)
            XCTAssertTrue(state.canAdd, text)
            XCTAssertNil(state.message, text)
        }
        let state = QuickAddState()
        state.text = "Submit report tomorrow"
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        XCTAssertEqual(state.proposal?.title, "Submit report")
        XCTAssertEqual(state.proposal?.taskDraft.dueAt.map { Calendar.current.isDate($0, inSameDayAs: tomorrow) }, true)
    }

    func testQuickAddExplainsWhyAIResultCannotBeAdded() async throws {
        func recognized(_ text: String, _ json: String) async -> QuickAddState {
            let state = QuickAddState()
            state.text = text
            XCTAssertTrue(state.canAdd)
            state.recognize { _, _ in json }
            for _ in 0..<30 where state.recognizing { await Task.yield() }
            XCTAssertFalse(state.recognizing)
            return state
        }
        // 一句话里有好几件事：说明要拆开，而且不能把整句话当成一件事直接添加。
        let several = await recognized("明天下午3点开会和交报告",
                                       QuickAddAiResult.shared.tasks(proposals: [
                                           AiTaskProposal(title: "开会", dueAt: nil, note: nil), AiTaskProposal(title: "交报告", dueAt: nil, note: nil)
                                       ]).toJson())
        XCTAssertEqual(several.message, localizedExpectation("识别到多个任务，请展开后拆分添加", "Found several tasks. Expand to the full form and add them one at a time"))
        XCTAssertTrue(several.needsReview)
        XCTAssertFalse(several.canAdd)
        XCTAssertNil(several.proposal?.dueAt)

        // AI 什么都没找到时只说明原因，本机识别好的结果仍可直接添加。
        let none = await recognized("明天下午3点交报告", QuickAddAiResult.shared.tasks(proposals: []).toJson())
        XCTAssertEqual(none.message, localizedExpectation("未识别出任务，请展开补充", "No task found. Expand to the full form to fill it in"))
        XCTAssertTrue(none.canAdd)
        XCTAssertNotNil(none.proposal?.taskDraft.dueAt)

        // 快速添加放不下单位和一次性日程，先核对再保存。
        let habit = await recognized("阅读", #"{"kind":"HABIT","title":"阅读","targetCount":20,"source":"AI","ready":false,"message":"提案包含高级日程或计量单位，请展开确认"}"#)
        XCTAssertTrue(habit.needsReview)
        XCTAssertEqual(habit.message, localizedExpectation("提案包含高级日程或计量单位，请展开确认", "This suggestion has an advanced schedule or a unit. Expand to the full form to check it"))

        // Core 只认带时间的格式；只有日期时 Mac 按当天 23:59 读取，可以直接添加。
        let dateOnly = await recognized("交作业", #"{"title":"交作业","dueAt":"2027-01-08","source":"AI","ready":false,"message":"截止时间无效，请展开修正"}"#)
        XCTAssertTrue(dateOnly.canAdd)
        XCTAssertNil(dateOnly.message)

        let empty = await recognized("QA", "{}")
        XCTAssertEqual(empty.message, localizedExpectation("AI 没有识别出内容，请修改后重试或展开补充", "AI didn't recognize anything. Edit and try again, or expand to fill in the details"))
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
