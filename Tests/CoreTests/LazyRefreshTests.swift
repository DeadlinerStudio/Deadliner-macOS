import XCTest
@testable import DeadlinerTestHost

/// 写入后只刷新正在显示的页面；归档和专注记录在切换过去时再读取。
@MainActor
final class LazyRefreshTests: XCTestCase {
    func testArchiveIsReadWhenItsPageIsShown() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lazy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = MacCoreContainer(databaseURL: directory.appendingPathComponent(MacCoreContainer.databaseFileName), deviceId: "lazy")
        defer { container.close() }
        let model = AppModel(container: container)
        model.start()
        model.page = .tasks

        var draft = TaskDraft()
        draft.title = "示例：归档测试"
        let uid = try model.taskCommands.save(draft)
        try model.taskCommands.toggleComplete(uid)
        try model.taskCommands.archive(uid)

        XCTAssertFalse(model.archive.tasks.contains { $0.id == uid }, "在任务页时不读取归档")
        model.page = .archive
        XCTAssertTrue(model.archive.tasks.contains { $0.id == uid }, "切到归档页时读取最新的归档")

        // 在归档页时直接刷新。
        try model.taskCommands.unarchive(uid)
        XCTAssertFalse(model.archive.tasks.contains { $0.id == uid })
    }

    func testTaskSearchRefreshesStaleArchive() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lazy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = MacCoreContainer(databaseURL: directory.appendingPathComponent(MacCoreContainer.databaseFileName), deviceId: "lazy")
        defer { container.close() }
        let model = AppModel(container: container)
        model.start()
        var draft = TaskDraft()
        draft.title = "示例：搜索归档"
        let uid = try model.taskCommands.save(draft)
        try model.taskCommands.toggleComplete(uid)
        try model.taskCommands.archive(uid)
        XCTAssertEqual(model.archive.taskMatchCount("搜索归档"), 0)
        model.refreshIfStale(.archive)
        XCTAssertEqual(model.archive.taskMatchCount("搜索归档"), 1)
    }
}
