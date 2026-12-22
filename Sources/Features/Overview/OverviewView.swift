import Charts
import SwiftUI

/// 桌面概览入口；复用下方统计卡片，导航与区间查询由工作台组织。
struct OverviewView: View {
    let store: OverviewStore
    var body: some View { OverviewWorkbench(store: store) }
}

/// 总览的范围：`all`、`custom`（自定义日期范围）或某个月的第一天（`yyyy-MM-01`）。
enum OverviewRange {
    static let all = "all"
    static let custom = "custom"

    /// 相邻的月份；`offset` 为 -1 / 1。超过本月时返回 nil。
    static func month(_ monthStart: String, offset: Int, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let date = OverviewDates.date(monthStart),
              let moved = calendar.date(byAdding: .month, value: offset, to: date) else { return nil }
        let current = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
        guard moved <= current else { return nil }
        return DateRange.isoString(moved)
    }
}

/// 一行卡片：多列时并排且等高，单列时纵向排列。
struct OverviewRow<Content: View>: View {
    let columns: Int
    @ViewBuilder var content: Content

    var body: some View {
        if columns > 1 {
            HStack(alignment: .top, spacing: MiuixCard.gap) { content }
                .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(spacing: MiuixCard.gap) { content }
        }
    }
}

// MARK: - 颜色与日期

/// 概览中各状态的颜色：已完成为绿色，未完成为主色，逾期为错误色，放弃为灰色。
struct OverviewColors {
    let t: DeadlinerPalette
    var completed: Color { Color(hex: 0x10B981) }
    var pending: Color { t.primary }
    var overdue: Color { t.error }
    var abandoned: Color { t.abandoned }
    /// 专注统一用青绿色，与菜单栏和专注页一致。
    var focus: Color { Color(hex: 0x14B8A6) }
}

enum OverviewDates {
    private static let iso: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func date(_ raw: String) -> Date? {
        iso.timeZone = .current
        return iso.date(from: raw)
    }

    /// 悬停提示：日期、当日完成任务数，换行后当日专注时长。
    static func dayTooltip(_ day: OverviewStore.DayCount, focusSeconds: Int) -> String {
        String(localized: "\(label(day.date, String(localized: "M月d日 EEE")))\n完成 \(day.completed) 项任务\n专注 \(focusSeconds > 0 ? FocusTexts.duration(focusSeconds) : String(localized: "0 分钟"))")
    }

    static func label(_ raw: String, _ format: String) -> String {
        guard let date = date(raw) else { return raw }
        let f = DateFormatter()
        f.locale = AppLanguage.locale
        f.calendar = OverviewPeriod.calendar
        f.dateFormat = format
        return f.string(from: date)
    }
}

// MARK: - 卡片容器

struct OverviewCard<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content
    @Environment(\.palette) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(t.onSurfaceVariant)
                }
            }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(OverviewCardBackground())
    }
}

/// 鼠标悬停时浮在图表上方的数值气泡（专注时长、热力图、每日完成、每月趋势共用）。
struct OverviewHoverBubble: View {
    let title: String
    let lines: [String]
    @Environment(\.palette) private var t

    var body: some View {
        VStack(spacing: 1) {
            Text(verbatim: title).font(.caption2).foregroundStyle(t.onSurfaceVariant)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line).font(.caption.weight(.semibold)).monospacedDigit()
            }
        }
        .fixedSize()
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(t.groupBg, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(t.onSurface.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
        .allowsHitTesting(false)
    }
}

/// 概览卡片的底色与描边。深色模式下系统的卡片底色与页面底色几乎相同，
/// 加一层很淡的提亮和细描边，卡片的边界（以及同一行卡片等高）才看得清。
struct OverviewCardBackground: ViewModifier {
    @Environment(\.palette) private var t
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: MiuixRadius.card, style: .continuous)
        content
            .background(t.groupBg, in: shape)
            .background(t.onSurface.opacity(t.isDark ? 0.035 : 0), in: shape)
            .overlay(shape.strokeBorder(t.onSurface.opacity(t.isDark ? 0.10 : 0.07), lineWidth: 1))
    }
}

struct OverviewEmptyChart: View {
    var text = String(localized: "暂无数据")
    @Environment(\.palette) private var t

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(t.onSurfaceVariant)
            .frame(maxWidth: .infinity, minHeight: 120)
    }
}

struct OverviewBigNumber: View {
    let title: String
    let value: String
    let tint: Color
    @Environment(\.palette) private var t

    var body: some View {
        VStack(spacing: 4) {
            Text(title).foregroundStyle(t.onSurfaceVariant)
                .modifier(ShrinkToLine(scale: 0.8, alignment: .center)).font(.caption)
            Text(value).foregroundStyle(tint).contentTransition(.numericText())
                .modifier(ShrinkToLine(scale: 0.6, alignment: .center)).font(.system(size: 28, weight: .bold, design: .rounded))
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 总览
