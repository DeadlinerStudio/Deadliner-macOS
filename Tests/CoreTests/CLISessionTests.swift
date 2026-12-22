import XCTest
@testable import DeadlinerTestHost

final class CLISessionTests: XCTestCase {
    private let good = Data(#"{"version":1,"items":[{"uid":"1","title":"A","note":"private","state":"active"}]}"#.utf8)
    private func connected() throws -> CLIReadState {
        var state = CLIReadState()
        let session = try XCTUnwrap(CLISession(code: "4567." + String(repeating: "a", count: 64)))
        state.connect(session)
        return state
    }

    func testFreshConnectionRejects304AndInvalidRowsWithoutReplacingLastGoodSnapshot() throws {
        var state = try connected()
        let id = state.id
        XCTAssertThrowsError(try state.accept(Data(), statusCode: 304, etag: "unseen", for: id))
        XCTAssertTrue(try state.accept(good, statusCode: 200, etag: "1", for: id))
        XCTAssertTrue(try state.accept(Data(), statusCode: 304, etag: nil, for: id))
        for uids in [["1","1"], [" "], [""]] {
            let items = uids.map { ["uid":$0, "title":"bad", "note":"", "state":"active"] }
            let data = try JSONSerialization.data(withJSONObject: ["items":items, "version":1])
            XCTAssertThrowsError(try state.accept(data, statusCode: 200, etag: "2", for: id))
        }
        XCTAssertThrowsError(try state.accept(good, statusCode: 503, etag: "3", for: id))
        XCTAssertEqual(state.revision, "1")
        XCTAssertEqual(state.rows.map(\.title), ["A"])
    }

    func testSessionEndAndReconnectRejectPreviousResponseEvenWithTheSameCode() throws {
        var state = try connected()
        let old = state.id
        let session = try XCTUnwrap(state.session)
        XCTAssertTrue(try state.accept(good, statusCode: 200, etag: "1", for: old))
        state.search = "private"
        state.clear("exited")
        XCTAssertEqual(state.status, "exited")
        XCTAssertNil(state.session)
        XCTAssertTrue(state.rows.isEmpty)
        XCTAssertTrue(state.search.isEmpty)
        XCTAssertNil(state.revision)
        state.connect(session)
        XCTAssertFalse(try state.accept(good, statusCode: 200, etag: "1", for: old))
        XCTAssertFalse(try state.accept(Data(), statusCode: 401, etag: nil, for: old))
        XCTAssertEqual(state.session, session)
        XCTAssertTrue(state.rows.isEmpty)
        XCTAssertNil(state.revision)
    }

    func testRejectedAndIncompatibleConnectionsClearRowsAndSensitiveSearch() throws {
        for code in [401, 403, 200] {
            var state = try connected()
            let id = state.id
            XCTAssertTrue(try state.accept(good, statusCode: 200, etag: "A", for: id))
            state.search = "secret"
            let data = Data(#"{"version":2,"items":[]}"#.utf8)
            XCTAssertFalse(try state.accept(data, statusCode: code, etag: "B", for: id))
            XCTAssertNil(state.session)
            XCTAssertNil(state.revision)
            XCTAssertNotEqual(state.id, id)
            XCTAssertTrue(state.rows.isEmpty)
            XCTAssertTrue(state.search.isEmpty)
            XCTAssertFalse(state.status.isEmpty)
        }
    }

    func testRequestsStayOnLoopbackAndNeverPutTheCodeInTheURL() throws {
        let session = try XCTUnwrap(try connected().session)
        let request = session.request(revision: nil)
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:4567/v1/tasks")
        XCTAssertEqual(request.timeoutInterval, 5)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + String(repeating: "a", count: 64))
        XCTAssertNil(request.value(forHTTPHeaderField: "If-None-Match"))
        for tail in ["", String(repeating:"0",count:63), String(repeating:"a",count:65),
                     String(repeating:"A",count:64), String(repeating:"g",count:64)] {
            XCTAssertNil(CLISession(code:"1234." + tail))
        }
    }
}
