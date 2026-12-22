import SwiftUI

/// 设置左侧的分类（参照「系统设置」）。选中的分类记在 `storageKey`。
enum SettingsCategory: String, CaseIterable, Identifiable {
    case general, sync, notifications, lifi, backup, today, menuBar, taskCard, appearance, about

    static let storageKey = "settings.category"
    /// 一次性的「打开这个分类」请求：设置页（卡片布局）读到后进入该分类并清空。
    static let openRequestKey = "settings.openRequest"
    var id: String { rawValue }

    /// 让设置页（以及 ⌘, 设置窗口）下次显示这个分类。
    static func requestOpen(_ item: SettingsCategory) {
        UserDefaults.standard.set(item.rawValue, forKey: storageKey)
        UserDefaults.standard.set(item.rawValue, forKey: openRequestKey)
    }

    var title: String {
        switch self {
        case .general: String(localized: "通用")
        case .sync: String(localized: "同步")
        case .notifications: String(localized: "通知")
        case .lifi: "Lifi AI"
        case .backup: String(localized: "备份")
        case .today: String(localized: "今天")
        case .menuBar: String(localized: "菜单栏")
        case .taskCard: String(localized: "任务卡片")
        case .appearance: String(localized: "外观")
        case .about: String(localized: "关于")
        }
    }

    /// 分类标题下的一句说明。
    var subtitle: String {
        switch self {
        case .general: String(localized: "登录这台 Mac 时是否自动打开。")
        case .sync: String(localized: "通过 WebDAV 与手机同步任务、习惯和专注记录。")
        case .notifications: String(localized: "任务到期与习惯打卡的系统通知。")
        case .lifi: String(localized: "AI 助手、快速添加的 AI 识别与记忆。")
        case .backup: String(localized: "导出或导入与手机端格式一致的完整备份。")
        case .today: String(localized: "「今天」页显示哪些内容。")
        case .menuBar: String(localized: "菜单栏图标与下拉面板的内容。")
        case .taskCard: String(localized: "任务卡片的进度条、剩余时间与状态颜色。")
        case .appearance: String(localized: "深浅色、顶部浮光、字体与主题色。")
        case .about: String(localized: "版本信息与新手引导。")
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape.fill"
        case .sync: "arrow.triangle.2.circlepath"
        case .notifications: "bell.badge.fill"
        case .lifi: "sparkles"
        case .backup: "externaldrive.fill"
        case .today: "sun.max.fill"
        case .menuBar: "menubar.rectangle"
        case .taskCard: "rectangle.stack.fill"
        case .appearance: "paintpalette.fill"
        case .about: "info"
        }
    }

    var tint: Color {
        switch self {
        case .general: .gray
        case .sync: .blue
        case .notifications: .red
        case .lifi: .purple
        case .backup: .teal
        case .today: .yellow
        case .menuBar: .indigo
        case .taskCard: .orange
        case .appearance: .pink
        case .about: .gray
        }
    }
}

/// 主窗口「设置」页的分类卡片：与任务、习惯卡片相同的大圆角、主题色底，彩色图标、标题、说明与当前状态。
struct SettingsCardGrid: View {
    struct Status {
        var text: String
        var color: Color?
    }

    let categories: [SettingsCategory]
    var status: (SettingsCategory) -> Status?
    var open: (SettingsCategory) -> Void

    var body: some View {
        ScrollView(.vertical) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: MiuixCard.gap)], spacing: MiuixCard.gap) {
                ForEach(categories) { item in
                    SettingsCategoryCard(item: item, status: status(item)) { open(item) }
                }
            }
            .readableWidth(960)
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

private struct SettingsCategoryCard: View {
    let item: SettingsCategory
    let status: SettingsCardGrid.Status?
    var action: () -> Void
    @Environment(\.palette) private var t

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                IconTile(systemImage: item.systemImage, color: item.tint, size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(t.onSurface)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let status {
                            Text(status.text)
                                .font(.system(size: 12, weight: status.color == nil ? .regular : .semibold))
                                .foregroundStyle(status.color ?? t.onSurface.opacity(0.85))
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                    Text(item.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(t.onSurfaceVariant)
                        .lineLimit(2, reservesSpace: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(t.onSurfaceVariant.opacity(0.7))
            }
            .padding(.horizontal, MiuixCard.padX)
            .padding(.vertical, 14)
            .miuixCardBackground(IndicatorStatus.undergo.solid(t), palette: t)
        }
        .buttonStyle(.plain)
        .cardHoverLift()
        .accessibilityElement(children: .combine)
        .accessibilityHint(item.subtitle)
    }
}

/// 状态颜色与主题色的实时预览：每种状态一张示例任务卡片（只读）。
struct TaskStatusPreview: View {
    var statuses: [IndicatorStatus] = IndicatorStatus.allCases
    @Environment(\.palette) private var t

    var body: some View {
        let now = Date()
        VStack(alignment: .leading, spacing: 8) {
            Text("预览").font(.caption.weight(.semibold)).foregroundStyle(t.onSurfaceVariant)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(statuses) { TaskCard(task: Self.sample($0, now: now), category: nil, now: now) }
            }
        }
        .padding(.vertical, 4)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("任务卡片预览")
    }

    /// 处于指定状态的示例任务（占位内容）。
    static func sample(_ status: IndicatorStatus, now: Date) -> TaskItem {
        let day: TimeInterval = 86400
        let (title, start, due, state, starred): (String, TimeInterval?, TimeInterval, TaskItem.State, Bool) = switch status {
        case .notStarted: (String(localized: "准备演讲"), day * 2, day * 6, .active, false)
        case .undergo: (String(localized: "阅读论文"), nil, day * 4, .active, true)
        case .near: (String(localized: "提交作业"), nil, 3600 * 5, .active, false)
        case .passed: (String(localized: "整理笔记"), nil, -day, .active, false)
        case .completed: (String(localized: "购买咖啡豆"), nil, 60, .completed, false)
        case .completedAhead: (String(localized: "预习下周课程"), day * 2, day * 5, .completed, false)
        case .completedEarly: (String(localized: "交实验报告"), nil, day * 3, .completed, false)
        case .abandoned: (String(localized: "旧的计划"), nil, day, .abandoned, false)
        }
        // 已完成的示例都在「现在」完成：「已完成」示例在截止前一分钟完成（按时完成）。
        return TaskItem(id: "preview-\(status.rawValue)", title: title, note: status.title,
                        startAt: start.map { now.addingTimeInterval($0) }, dueAt: now.addingTimeInterval(due),
                        state: state, isStarred: starred, categoryId: nil, subtaskDone: 0, subtaskTotal: 0,
                        createdAt: now.addingTimeInterval(-day * 3), updatedAt: nil,
                        completedAt: state == .completed ? now : nil)
    }
}
