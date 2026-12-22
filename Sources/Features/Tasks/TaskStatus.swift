import Foundation

/// 卡片的状态、进度与剩余时间文字（对齐安卓 DeadlineStatusResolver 与主界面卡片）。
///
/// 进度：手机的「主界面正向进度条」关闭，所以显示剩余时间比例——
/// 未开始为满格，越接近截止越短，逾期为空。
enum TaskStatus {
    /// 剩余不足 24 小时视为即将到期。
    static let nearThreshold: TimeInterval = 24 * 3600

    static func indicator(_ task: TaskItem, now: Date) -> IndicatorStatus {
        if task.isAbandoned { return .abandoned }
        if task.isCompleted { return CompletionTiming.of(task)?.status.completedVariant ?? .completed }
        if let start = task.startAt, now < start { return .notStarted }
        guard let due = task.dueAt else { return .undergo }
        if now > due { return .passed }
        if due.timeIntervalSince(now) <= nearThreshold { return .near }
        return .undergo
    }

    /// 剩余时间比例，范围 0...1。
    static func remainingProgress(_ task: TaskItem, now: Date) -> Double {
        if task.isAbandoned || task.isCompleted { return 0 }
        guard let due = task.dueAt, now < due else { return 0 }
        if let start = task.startAt, now < start { return 1 }
        guard let begin = task.startAt ?? task.createdAt, due > begin else { return 1 }
        return min(1, max(0, due.timeIntervalSince(now) / due.timeIntervalSince(begin)))
    }

    /// 卡片进度条：默认显示剩余比例（随时间缩短）；正向时显示已过去的比例（随时间增长）。
    static func displayedProgress(_ task: TaskItem, now: Date, forward: Bool) -> Double {
        let remaining = remainingProgress(task, now: now)
        guard forward, task.state == .active, task.dueAt != nil else { return remaining }
        return 1 - remaining
    }

    /// 卡片右上角的文字。`detailed` 为 false 时只保留最大的单位（「2天」而不是「2天 3小时」）。
    static func remainingText(_ task: TaskItem, now: Date, detailed: Bool = true) -> String {
        if task.isAbandoned { return String(localized: "已放弃") }
        if task.isCompleted { return completedText(task) }
        if let start = task.startAt, now < start { return String(localized: "\(span(start.timeIntervalSince(now), detailed: detailed))后开始") }
        guard let due = task.dueAt else { return "" }
        if now > due { return String(localized: "已逾期 \(span(now.timeIntervalSince(due), detailed: detailed))") }
        return span(due.timeIntervalSince(now), detailed: detailed)
    }

    /// 窄卡片（三列、窗口接近最小）里的短写法：只写天数或最大的单位。
    static func shortRemainingText(_ task: TaskItem, now: Date) -> String {
        if task.isCompleted, CompletionTiming.of(task) == .early, let days = CompletionTiming.daysBeforeDue(task) { return String(localized: "提前 \(days) 天") }
        if !task.isCompleted, !task.isAbandoned, let due = task.dueAt, now > due, task.startAt.map({ now >= $0 }) ?? true {
            return String(localized: "逾期 \(span(now.timeIntervalSince(due), detailed: false))")
        }
        return remainingText(task, now: now, detailed: false)
    }

    /// 已完成任务右上角：超前完成 / 提前 N 天完成 / 逾期完成 / 已完成。
    static func completedText(_ task: TaskItem) -> String {
        switch CompletionTiming.of(task) {
        case .ahead: String(localized: "超前完成")
        case .early: CompletionTiming.daysBeforeDue(task).map { String(localized: "提前 \($0) 天完成") } ?? String(localized: "提前完成")
        case .late: String(localized: "逾期完成")
        case .onTime, nil: String(localized: "已完成")
        }
    }

    static func span(_ interval: TimeInterval, detailed: Bool = true) -> String {
        let minutes = max(1, Int(interval / 60))
        let days = minutes / 1440
        let hours = (minutes % 1440) / 60
        if days > 0 { return detailed && hours > 0 ? String(localized: "\(days)天 \(hours)小时") : String(localized: "\(days)天") }
        if hours > 0 { return String(localized: "\(hours)小时") }
        return String(localized: "\(minutes)分钟")
    }
}

/// 任务卡片的显示设置（与手机的「主界面正向进度条」「剩余时间详细显示」对应）。
enum TaskDisplaySettings {
    static let forwardProgressKey = "cards.forwardProgress"
    static let detailedRemainingKey = "cards.detailedRemaining"
    /// 任务页不显示已完成和已放弃的任务（只影响 Mac 的任务页，不改数据）。
    static let hideFinishedKey = "tasks.hideFinished"
    /// 点按卡片打开详情（与手机相同，默认）还是直接打开编辑窗口。
    static let tapOpensDetailKey = "tasks.tapOpensDetail"

    /// 延期选项：Core 允许 1～168 小时或 1～7 天。
    static let postponeOptions: [(title: String, amount: Int, hours: Bool)] = [
        (String(localized: "1 小时"), 1, true), (String(localized: "3 小时"), 3, true), (String(localized: "1 天"), 1, false), (String(localized: "2 天"), 2, false), (String(localized: "3 天"), 3, false), (String(localized: "1 周"), 7, false),
    ]
}
