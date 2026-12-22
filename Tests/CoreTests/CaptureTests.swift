import SwiftUI
import XCTest
import Shared
@testable import DeadlinerTestHost

/// 灵感：经过 Core 的 CaptureRepository 读写；合并规则与 Core CaptureViewModel 相同。
@MainActor
final class CaptureTests: XCTestCase {
    private var directory: URL!
    private var container: MacCoreContainer!
    private var store: CaptureStore!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deadliner-capture-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        container = MacCoreContainer(databaseURL: directory.appendingPathComponent(MacCoreContainer.databaseFileName),
                                     deviceId: "macos-test-device")
        store = CaptureStore(database: container.database, writes: container.writes)
    }

    override func tearDown() async throws {
        container?.close()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func testCreateEditMergeConsumeAndDelete() async throws {
        XCTAssertNil(store.create("   "))
        let first = try XCTUnwrap(store.create("  示例灵感一  "))
        try await _Concurrency.Task.sleep(nanoseconds: 5_000_000)
        let second = try XCTUnwrap(store.create("示例灵感二"))
        XCTAssertEqual(store.items.map(\.id), [second, first])  // 新的在前
        XCTAssertEqual(store.items.last?.text, "示例灵感一")

        store.update(first, text: "示例灵感一（改）")
        XCTAssertEqual(store.items.first { $0.id == first }?.text, "示例灵感一（改）")

        let merged = try XCTUnwrap(store.merge([first, second]))
        XCTAssertEqual(merged.text, "示例灵感一（改）\n\n---\n\n示例灵感二")  // 按创建时间，与 Core 相同的分隔符
        XCTAssertEqual(store.items.map(\.id), [merged.id])
        XCTAssertNil(container.database.captures.listUnconsumed().first { $0.uid == first && !$0.isDeleted })

        store.markConsumed(merged.id)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(container.database.captures.find(uid: merged.id)?.isConsumed, true)

        let third = try XCTUnwrap(store.create("示例灵感三"))
        store.searchText = "三"
        XCTAssertEqual(store.visibleItems.map(\.id), [third])
        store.delete([third])
        XCTAssertTrue(store.items.isEmpty)
    }

    func testOrganizeAsTaskPersistsBeforeConsumingAndNeedsNoAnimationCallback() throws {
        for count in [1, 2] {
            let ids = try (1...count).map { try XCTUnwrap(store.create("capture \($0)\nnotes")) }
            let ideas = store.latest(Set(ids))
            let fields = CaptureStore.titleAndNote(CaptureStore.mergedText(ideas))
            let draft = TaskDraft(title: fields.title, note: fields.note)
            let db = container.database
            let before = db.tasks.list().count
            var saved = 0
            let editor = TaskEditorSheet(commands: TaskCommands(database: db, writes: container.writes) {}, categoryCommands: CategoryCommands(database: db) {},
                                         draft: draft, onSaved: {
                saved += 1
                XCTAssertEqual(db.tasks.list().count, before + 1)
                self.store.markConsumed(ideas)
            }) {}
            try editor.saveDraft(draft)
            XCTAssertEqual(saved, 1)
            XCTAssertEqual(db.tasks.list().count, before + 1)
            XCTAssertTrue(db.tasks.list().contains { $0.title == fields.title && $0.note == fields.note })
            XCTAssertTrue(store.items.isEmpty)
        }
    }

    func testFailedSaveDoesNotConsumeCapture() throws {
        let id = try XCTUnwrap(store.create("keep me"))
        let db = container.database
        let draft = TaskDraft(title: " ")
        let editor = TaskEditorSheet(commands: TaskCommands(database: db, writes: container.writes) {}, categoryCommands: CategoryCommands(database: db) {},
                                     draft: draft, onSaved: { self.store.markConsumed(id) }) {}
        XCTAssertThrowsError(try editor.saveDraft(draft))
        XCTAssertTrue(db.tasks.list().isEmpty)
        XCTAssertEqual(store.items.map(\.id), [id])
    }

    func testMainEditorNotifiesOnceWithThePersistedID() throws {
        let db = container.database
        let draft = TaskDraft(title: "main")
        var notifications: [String] = []
        let editor = TaskEditorSheet(commands: TaskCommands(database: db, writes: container.writes) {}, categoryCommands: CategoryCommands(database: db) {},
                                     draft: draft, onSaved: { notifications.append("done") },
                                     onSavedTask: { notifications.append($0) }) {}
        try editor.saveDraft(draft)
        XCTAssertEqual(db.tasks.list().count, 1)
        XCTAssertEqual(notifications, [try XCTUnwrap(db.tasks.list().first?.uid), "done"])
    }

    func testNewerTextSurvivesOlderEditConsumeAndDelete() throws {
        let id = try XCTUnwrap(store.create("first"))
        let other = CaptureStore(database: container.database, writes: container.writes)
        XCTAssertTrue(other.update(id, text: "newer"))
        XCTAssertTrue(store.update(id, text: "first", expectedText: "first"))
        XCTAssertEqual(store.items.first?.text, "newer")
        XCTAssertFalse(store.update(id, text: "conflicting", expectedText: "first"))
        XCTAssertFalse(store.markConsumed(id, expectedText: "first"))
        XCTAssertFalse(store.delete([id], expected: [id: "first"]))
        XCTAssertEqual(store.items.map(\.text), ["newer"])
        XCTAssertTrue(store.markConsumed(id, expectedText: "newer"))
        XCTAssertFalse(store.update(id, text: "conflicting", expectedText: "first"))
        XCTAssertEqual(container.database.captures.find(uid: id)?.text, "newer")
        XCTAssertTrue(store.items.isEmpty)
    }

    func testBatchDeleteOnlyAppliesToUnchangedItems() throws {
        let id = try XCTUnwrap(store.create("first"))
        let other = try XCTUnwrap(store.create("second"))
        let snapshots = [id:"first", other:"second"]
        XCTAssertTrue(store.update(id, text: "edited"))
        XCTAssertFalse(store.delete([id,other], expected: snapshots))
        XCTAssertEqual(store.items.map(\.id), [id])
        XCTAssertEqual(store.items.first?.text, "edited")
    }

    func testRecoverOrganizedIdeaIsExplicitAndSurvivesReopening() throws {
        let id = try XCTUnwrap(store.create("keep this\nsource"))
        let other = try XCTUnwrap(store.create("other"))
        let database = container.database
        let saved = try TaskCommands(database: database, writes: container.writes) {}.save(TaskDraft(title: "unrelated task"))
        let original = try XCTUnwrap(database.captures.find(uid: id))
        XCTAssertTrue(store.markConsumed(id))
        XCTAssertTrue(store.markConsumed(other))
        XCTAssertTrue(store.items.isEmpty)
        let idea = try XCTUnwrap(store.organizedIdeas().first { $0.id == id })
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(store.restore(idea))
        XCTAssertFalse(store.restore(idea))
        XCTAssertEqual(store.items.map(\.id), [id])
        let url = container.databaseURL
        container.close()
        container = MacCoreContainer(databaseURL: url, deviceId: "macos-test-device")
        store = CaptureStore(database: container.database, writes: container.writes)
        store.refresh()
        XCTAssertEqual(store.items.map(\.id), [id])
        XCTAssertEqual(store.organizedIdeas().map(\.id), [other])
        let restored = try XCTUnwrap(container.database.captures.find(uid: id))
        XCTAssertEqual(restored.createdAt, original.createdAt)
        XCTAssertEqual(restored.text, original.text)
        XCTAssertEqual(restored.source, original.source)
        XCTAssertFalse(restored.isConsumed)
        XCTAssertFalse(restored.isDeleted)
        XCTAssertEqual(container.database.tasks.list().map(\.uid), [saved])
    }

    func testRecoveryRefusesDeletedOrStaleIdea() throws {
        let id = try XCTUnwrap(store.create("first"))
        XCTAssertTrue(store.markConsumed(id))
        let idea = try XCTUnwrap(store.organizedIdeas().first)
        let row = try XCTUnwrap(container.database.captures.find(uid: id))
        container.database.captures.update(item: row.doCopy(uid: id, text: "newer", source: row.source,
            createdAt: row.createdAt, updatedAt: CoreClock.now(), isConsumed: true, isDeleted: false))
        XCTAssertFalse(store.restore(idea))
        let current = try XCTUnwrap(store.organizedIdeas().first)
        XCTAssertEqual(current.text, "newer")
        container.database.captures.delete(uid: id, updatedAt: CoreClock.now())
        XCTAssertFalse(store.restore(current))
        XCTAssertTrue(store.organizedIdeas().isEmpty)
        XCTAssertTrue(store.items.isEmpty)
    }

    /// 系统让输入框获得焦点时会全选文字，这时一打字就把草稿整段替换了。
    func testQuickCapturePanelOpensWithTheCursorAfterTheDraft() throws {
        store.draft = "写了一半的草稿"
        let others = Set(NSApp.windows.map(ObjectIdentifier.init))
        let quick = QuickCapturePanel()
        quick.show(store: store)
        let panel = try XCTUnwrap(NSApp.windows.first { $0 is NSPanel && !others.contains(ObjectIdentifier($0)) })
        defer { panel.close() }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }
        settle()
        let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 7, length: 0))
        editor.insertText("，", replacementRange: editor.selectedRange())
        XCTAssertEqual(store.draft, "写了一半的草稿，")

        // 已经开着时再按一次快捷键，光标留在原处。
        editor.setSelectedRange(NSRange(location: 3, length: 0))
        quick.show(store: store)
        settle()
        XCTAssertEqual((panel.firstResponder as? NSTextView)?.selectedRange(), NSRange(location: 3, length: 0))

        // 关掉以后在别处改了草稿，再打开时也不全选。
        panel.close()
        store.draft = "在灵感页接着写完了这一条"
        settle()
        quick.show(store: store)
        settle()
        let reopened = try XCTUnwrap(panel.firstResponder as? NSTextView)
        XCTAssertEqual(reopened.string, store.draft)
        XCTAssertEqual(reopened.selectedRange().length, 0)
    }

    func testRenderOrganizedIdeas() throws {
        let id = try XCTUnwrap(store.create("QA Idea 1219\nMeeting notes · 整理书单"))
        XCTAssertTrue(store.markConsumed(id))
        try render(OrganizedIdeasSheet(store: store), size: NSSize(width: 520, height: 480), name: "capture-recovery")
    }

    func testTitleAndNote() {
        XCTAssertEqual(CaptureStore.titleAndNote("开始每周复盘\n周日晚上 20:00\n准备模板").title, "开始每周复盘")
        XCTAssertEqual(CaptureStore.titleAndNote("开始每周复盘\n周日晚上 20:00\n准备模板").note, "周日晚上 20:00\n准备模板")
        XCTAssertEqual(CaptureStore.titleAndNote("\n\n只有一行").title, "只有一行")
        let long = String(repeating: "长", count: 70)
        XCTAssertEqual(CaptureStore.titleAndNote(long).title.count, 60)
        XCTAssertEqual(CaptureStore.titleAndNote(long).note.count, 10)
    }

    func testRenderCapturePage() throws {
        struct Host: View {
            let items: [CaptureStore.Idea]
            @State private var draft = ""
            @FocusState private var focused: Bool
            var body: some View {
                CaptureContent(items: items, draft: $draft, composerFocused: $focused, layout: .double)
            }
        }
        let now = Date()
        let items = [
            CaptureStore.Idea(id: "1", text: "示例灵感：也许可以开始每周复盘", createdAt: now.addingTimeInterval(-600)),
            CaptureStore.Idea(id: "2", text: "示例灵感：整理书单\n先列出想读的五本", createdAt: now.addingTimeInterval(-7200)),
            CaptureStore.Idea(id: "3", text: "示例灵感：周末去看展", createdAt: now.addingTimeInterval(-86400 * 2)),
        ]
        try render(Host(items: items), size: NSSize(width: 1000, height: 560), name: "capture")
    }

    private func render<V: View>(_ view: V, size: NSSize, name: String) throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let hosting = NSHostingView(rootView: view.deadlinerTheme().background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme))
            hosting.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.animationBehavior = .none
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.backgroundColor = .windowBackgroundColor
            window.contentView = hosting
            window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
            window.orderBack(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            hosting.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            window.orderOut(nil)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: output.appendingPathComponent("\(name)-\(scheme == .dark ? "dark" : "light").png"))
        }
    }
}
