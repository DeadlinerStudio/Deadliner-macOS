import AppKit
import Shared

/// 点开提醒后去哪里：单条任务打开它的详情，合并的任务提醒打开任务页，习惯提醒打开习惯页并切到那一天，每日摘要打开概览。
/// 主窗口关着、应用刚启动，或主窗口上开着别的弹窗时先记下来，等能显示了再打开；期间又点了别的提醒，以最后一次为准。
@MainActor
final class NotificationRouter {
    private let model: AppModel
    private let mainWindow: () -> NSWindow?
    private let showMainWindow: () -> Void
    private(set) var pending: ReminderInfo?
    private var observer: NSObjectProtocol?

    init(model: AppModel, mainWindow: @escaping () -> NSWindow?, showMainWindow: @escaping () -> Void) {
        self.model = model
        self.mainWindow = mainWindow
        self.showMainWindow = showMainWindow
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didEndSheetNotification, object: nil, queue: .main) { [weak self] _ in
            // 等关闭动画结束。从详情点「编辑」时，编辑窗口也会在这段时间里接着打开。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self?.flush() }
        }
    }

    func open(_ info: ReminderInfo) {
        pending = info
        showMainWindow()
        flush()
    }

    /// 主窗口内容出现、弹窗关闭时也会调用。
    func flush() {
        guard let info = pending, model.isRunning, let window = mainWindow() else { return }
        let isTask = info.kind.hasPrefix("TASK")
        if let sheet = window.attachedSheet {
            // 编辑窗口等可能有没保存的内容，切换页面会丢掉它们，所以等用户关掉。
            // 任务详情消失时会保存正在输入的子任务，可以直接换掉；它上面还开着延期、专注记录等弹窗时也要等。
            guard let shown = model.taskList.detail?.id else { return }
            if isTask, shown == info.ownerUid { pending = nil } else if sheet.attachedSheet == nil { model.taskList.detail = nil }
            return
        }
        pending = nil
        if info.kind.hasPrefix("HABIT") {
            model.page = .habits
            // 先跟到新的一天，再切到提醒的日期，否则跨天处理会把它换回今天。
            model.habitList.rollOverIfNeeded()
            if let day = info.day { model.habitList.show(info.ownerUid, on: day) }
        } else if isTask {
            model.page = .tasks
            // 已经删除或归档的任务不在列表里，只打开任务页。
            if let task = model.container.database.tasks.find(uid: info.ownerUid), !task.isDeleted,
               TaskStateMachine.shared.isVisibleInMainList(state: task.state) {
                model.taskList.detail = .init(id: info.ownerUid)
            }
        } else {
            model.page = .overview
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        pending = nil
    }
}
