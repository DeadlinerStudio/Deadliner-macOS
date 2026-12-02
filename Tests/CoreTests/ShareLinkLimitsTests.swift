import XCTest
@testable import DeadlinerTestHost

/// 分享链接来自他人：超长链接、过高的密钥计算次数、解压后过大的内容都直接拒绝；解析在后台进行。
@MainActor
final class ShareLinkLimitsTests: XCTestCase {
    private func link(iterations: Int) throws -> String {
        var draft = TaskDraft()
        draft.title = "示例：分享任务"
        let valid = try TaskShareLink.encode(draft)
        var components = try XCTUnwrap(URLComponents(string: valid))
        components.queryItems = components.queryItems?.map { $0.name == "i" ? URLQueryItem(name: "i", value: "\(iterations)") : $0 }
        return try XCTUnwrap(components.string)
    }

    func testRejectsOversizedAndExpensiveLinks() throws {
        var draft = TaskDraft()
        draft.title = "示例：分享任务"
        let valid = try TaskShareLink.encode(draft)
        XCTAssertEqual(try TaskShareLink.decode(valid).title, "示例：分享任务")

        let long = valid + "&pad=" + String(repeating: "a", count: TaskShareLink.maxLinkLength)
        XCTAssertThrowsError(try TaskShareLink.decode(long)) { XCTAssertEqual($0 as? TaskShareLink.LinkError, .corrupted) }

        let start = Date()
        XCTAssertThrowsError(try TaskShareLink.decode(try link(iterations: 5_000_000))) {
            XCTAssertEqual($0 as? TaskShareLink.LinkError, .corrupted)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "超出上限时不应先做密钥计算")
    }

    func testInflateLimit() throws {
        let original = Data(repeating: 0x41, count: 4096)
        let compressed = try (original as NSData).compressed(using: .zlib) as Data
        XCTAssertEqual(try TaskShareLink.inflate(compressed, limit: 4096), original)
        XCTAssertThrowsError(try TaskShareLink.inflate(compressed, limit: 1024))
        XCTAssertThrowsError(try TaskShareLink.inflate(Data(), limit: 1024))
    }

    func testReceiveDecodesInBackgroundThenAsks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = MacCoreContainer(databaseURL: directory.appendingPathComponent(MacCoreContainer.databaseFileName), deviceId: "share")
        defer { container.close() }
        let model = AppModel(container: container)
        var draft = TaskDraft()
        draft.title = "示例：后台解析"
        model.receiveShareLink(try TaskShareLink.encode(draft))
        for _ in 0..<100 where model.pendingShare == nil { try await _Concurrency.Task.sleep(nanoseconds: 50_000_000) }
        guard case .success(let decoded)? = model.pendingShare?.result else { return XCTFail("应在后台解析完成后弹出确认") }
        XCTAssertEqual(decoded.title, "示例：后台解析")
    }
}
