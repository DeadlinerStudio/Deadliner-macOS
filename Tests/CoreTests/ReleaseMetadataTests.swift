import Foundation
import XCTest
@testable import DeadlinerTestHost

private final class SimulatedRelease: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var payload = Data()
    nonisolated(unsafe) private static var code = 200
    static func send(_ body: String, status: Int = 200) {
        lock.withLock {
            payload = Data(body.utf8)
            code = status
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let (body, status) = Self.lock.withLock { (Self.payload, Self.code) }
        guard request.url == UpdateChecker.latestReleaseURL, request.httpMethod == "GET",
              request.value(forHTTPHeaderField: "Authorization") == nil,
              let response = HTTPURLResponse(url: UpdateChecker.latestReleaseURL, statusCode: status,
                                             httpVersion: "HTTP/1.1", headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class ReleaseMetadataTests: XCTestCase {
    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SimulatedRelease.self]
        return URLSession(configuration: config)
    }

    func testInvalidReleaseIsNotReportedAsUpToDate() async {
        let client = session()
        defer { client.invalidateAndCancel() }
        for (body, status) in [("{}", 200), ("not JSON", 200), (#"{"tag_name":"v9.0.0"}"#, 503),
                              (#"{"tag_name":""}"#, 200), (#"{"tag_name":"unknown"}"#, 200),
                              (#"{"tag_name":"0.2.not-a-version"}"#, 200)] {
            SimulatedRelease.send(body, status: status)
            do {
                _ = try await UpdateChecker.check(session: client, current: "0.1.0")
                XCTFail("Accepted invalid release metadata: \(status) \(body)")
            } catch {}
        }
    }

    func testReleaseDestinationStaysInProjectAndCanRetry() async throws {
        let client = session()
        defer { client.invalidateAndCancel() }
        let trusted = UpdateChecker.releasesPage.appendingPathComponent("tag/v0.3.0")
        for page in ["file:///tmp/qa.txt", "https://example.test/other", "https://github.com/elsewhere/releases",
                     "http://github.com/DeadlinerStudio/Deadliner-macOS/releases", trusted.absoluteString] {
            SimulatedRelease.send(#"{"tag_name":"v0.3.0","html_url":"\#(page)"}"#)
            let result = try await UpdateChecker.check(session: client, current: "0.2.0")
            XCTAssertEqual(result, .available(version: "0.3.0", page: page == trusted.absoluteString ? trusted : UpdateChecker.releasesPage))
        }
        SimulatedRelease.send(#"{"tag_name":"v1.0.0"}"#)
        let result = try await UpdateChecker.check(session: client, current: "1.0")
        XCTAssertEqual(result, .upToDate(current: "1.0"))
    }

    func testBuildMetadataAndPrereleasesNeverUpgradeTheSameStableVersion() async throws {
        let client = session()
        defer { client.invalidateAndCancel() }
        for tag in ["0.1.0+build.2", "0.1.0-rc.1", "0.1.0-20261219", "v0.1.0-rc.2+37"] {
            SimulatedRelease.send(#"{"tag_name":"\#(tag)"}"#)
            let result = try await UpdateChecker.check(session: client, current: "0.1.0")
            XCTAssertEqual(result, .upToDate(current: "0.1.0"), tag)
        }
        let ordered = ["1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2",
                       "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0", "1.0.0.1", "1.0.1"]
        for (lower, higher) in zip(ordered, ordered.dropFirst()) {
            XCTAssertEqual(UpdateChecker.compare(lower, higher), .orderedAscending, lower)
            XCTAssertEqual(UpdateChecker.compare(higher, lower), .orderedDescending, higher)
        }
        XCTAssertEqual(UpdateChecker.compare("v1.0+build.1", "1.0.0+rev.9"), .orderedSame)
        XCTAssertEqual(UpdateChecker.compare("1.0-alpha.123456789012345678901", "1.0-alpha.99"), .orderedDescending)
        for tag in ["0.1.0-rc..1", "0.1.1+build+", "0.2.0-rc.", "0.2.0+foo+bar", "0.2.0-."] {
            SimulatedRelease.send(#"{"tag_name":"\#(tag)"}"#)
            do {
                _ = try await UpdateChecker.check(session: client, current: "0.1")
                XCTFail("Accepted invalid tag: \(tag)")
            } catch {}
        }
    }

    func testCategoryAndImportCountersReadNaturallyWithOneRecord() {
        let n = 1
        let label = String(localized: "\(n) 个进行中 · \(n) 个任务 · \(n) 个习惯")
        XCTAssertEqual(label, localizedExpectation("1 个进行中 · 1 个任务 · 1 个习惯", "1 in progress · Tasks 1 · Habits 1"))
        let imported = String(localized: "已从日历导入 \(n) 个任务")
        XCTAssertEqual(imported, localizedExpectation("已从日历导入 1 个任务", "Tasks imported from Calendar · 1"))
    }

    func testCalendarPermissionDisclosesAutomaticAgendaRead() throws {
        let bundle = Bundle.main
        for key in ["NSCalendarsUsageDescription", "NSCalendarsFullAccessUsageDescription"] {
            let text = bundle.localizedString(forKey: key, value: nil, table: "InfoPlist")
            XCTAssertTrue(text.contains(localizedExpectation("今天", "Today")), text)
            XCTAssertTrue(text.contains(localizedExpectation("日程", "agenda")), text)
        }
    }
}
